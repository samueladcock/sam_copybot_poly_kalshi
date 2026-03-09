# PolymarketClobClient - Ruby implementation of py-clob-client
#
# Matches Python's OrderBuilder pattern:
# - maker = funder_address (Polymarket proxy wallet where USDC lives)
# - signer = address derived from private key (authorizes orders)
# - Private key (encrypted, stored) signs orders via EIP-712
# - API credentials (stored) authenticate requests via L2 HMAC
# - Validates order parameters (price 0.01-0.99, size > 0, notional >= $1)
#
# Architecture (matches py-clob-client):
# - funder_address = Polymarket proxy wallet (self.funder in Python)
# - Private key = stored encrypted, derives signer address (self.signer.address() in Python)
# - API credentials = derived from private key, authenticate API requests
# - maker ≠ signer (proxy wallet vs. private key's address)
#
# Order flow:
# 1. build_order() - creates order struct with maker=funder_address, signer=key.address
# 2. sign_order_eip712() - signs order with private key (EIP-712)
# 3. submit_order() - POSTs to /order with L2 auth headers (HMAC signed with API secret)
#
class PolymarketClobClient
  include HTTParty

  CLOB_URL = 'https://clob.polymarket.com'.freeze
  # base_uri CLOB_URL
  CHAIN_ID = 137 # Polygon mainnet

  # Standard exchange contract
  EXCHANGE_CONTRACT = '0x4bFb41d5B3570DeFd03C39a9A4D8dE6Bd8B8982E'.freeze

  # NegRisk exchange contract (used for negRisk markets)
  NEG_RISK_EXCHANGE_CONTRACT = '0xC5d563A36AE78145C45a50134d48A1215220f80a'.freeze

  # CTF (Conditional Token Framework) contract for redemption
  CTF_CONTRACT = '0x4d97dcd97ec945f40cf65f87097ace5ea0476045'.freeze

  # USDCe token address (collateral for redemptions)
  USDC_E_TOKEN = '0x2791Bca1f2de4661ED88A30C99A7a9449Aa84174'.freeze

  # Polygon RPC endpoint
  POLYGON_RPC = 'https://polygon-mainnet.g.alchemy.com/v2/WmL2QdgHyYncDfo6_gyrh'.freeze

  attr_reader :last_order_payload, :last_error_response

  def initialize(account:)
    @account = account
    raise 'Account not ready to trade' unless account.ready_to_trade?
    @api_creds = nil  # Will be lazily loaded
    @last_order_payload = nil
    @last_error_response = nil
    @fee_rates = {}   # Cache fee rates per token_id
  end

  # Test connection using /health endpoint (no auth required)
  def test_connection
    response = authenticated_get('/data/orders')
    response.success?
  rescue => e
    Rails.logger.error("PolymarketClobClient test_connection failed: #{e.message}")
    false
  end

  # Check account access status
  def check_access_status
    response = authenticated_get('/auth/access-status')
    if response.success?
      JSON.parse(response.body)
    else
      { error: "Failed to check access status: #{response.code} - #{response.body}" }
    end
  rescue => e
    { error: e.message }
  end

  # Get account balances (from on-chain, not CLOB API)
  # Checks the proxy wallet balance (where USDC is held)
  def get_balances
    Rails.logger.info("=== Fetching On-Chain Balance ===")
    Rails.logger.info("Checking proxy wallet: #{@account.funder_address}")

    balance = get_onchain_usdc_balance

    if balance
      { 'USDC' => balance.to_s }
    else
      nil
    end
  end

  # Get on-chain USDC balance (checks both USDC tokens)
  def get_onchain_usdc_balance
    # Try both USDC tokens - Polymarket may use either
    usdc_native = check_token_balance('0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359') # Native USDC
    usdc_bridged = check_token_balance('0x2791Bca1f2de4661ED88A30C99A7a9449Aa84174') # USDC.e

    # Use whichever has a balance (or combine both)
    total_balance = usdc_native + usdc_bridged

    Rails.logger.info("✅ USDC Balances:")
    Rails.logger.info("  Native USDC: $#{usdc_native.round(2)}")
    Rails.logger.info("  USDC.e: $#{usdc_bridged.round(2)}")
    Rails.logger.info("  Total: $#{total_balance.round(2)}")

    total_balance.round(2)
  end

  private

  def check_token_balance(token_address)
    polygon_rpc = 'https://polygon-mainnet.g.alchemy.com/v2/WmL2QdgHyYncDfo6_gyrh'

    function_selector = '0x70a08231'
    padded_address = @account.funder_address.gsub(/^0x/, '').downcase.rjust(64, '0')
    data = function_selector + padded_address

    response = HTTParty.post(
      polygon_rpc,
      headers: { 'Content-Type' => 'application/json' },
      body: {
        jsonrpc: '2.0',
        method: 'eth_call',
        params: [
          { to: token_address, data: data },
          'latest'
        ],
        id: 1
      }.to_json
    )

    if response.success? && response['result']
      balance_raw = response['result'].to_i(16)
      balance_raw / 1_000_000.0
    else
      0.0
    end
  rescue => e
    Rails.logger.error("Error checking token #{token_address}: #{e.message}")
    0.0
  end

  public

  # Fetch the fee rate (in bps) for a given token_id from the CLOB API.
  # Caches per token_id for the lifetime of this client instance.
  # Endpoint: GET /fee-rate?token_id={token_id} (public, no auth required)
  def get_fee_rate_bps(token_id)
    token_id_str = token_id.to_s
    return @fee_rates[token_id_str] if @fee_rates.key?(token_id_str)

    response = self.class.get("#{CLOB_URL}/fee-rate?token_id=#{token_id_str}")
    if response.success?
      parsed = JSON.parse(response.body) rescue {}
      fee_rate = parsed['base_fee'].to_i
      Rails.logger.info("Fee rate for token #{token_id_str}: #{fee_rate} bps")
    else
      Rails.logger.warn("Failed to fetch fee rate for token #{token_id_str} (HTTP #{response.code}), defaulting to 0")
      fee_rate = 0
    end

    @fee_rates[token_id_str] = fee_rate
    fee_rate
  rescue => e
    Rails.logger.warn("Error fetching fee rate for token #{token_id_str}: #{e.message}, defaulting to 0")
    @fee_rates[token_id_str] = 0
    0
  end

  # Get orders (active orders for the account)
  # Docs: https://docs.polymarket.com/developers/CLOB/orders/get-active-order
  # Endpoint: GET /data/orders
  def get_orders(market: nil, asset_id: nil)
    query = {}
    query[:market] = market if market
    query[:asset_id] = asset_id if asset_id

    path = '/data/orders'
    path += "?#{URI.encode_www_form(query)}" if query.any?

    response = authenticated_get(path)
    parse_response(response)
  end

  # Get specific order by order_id
  # Docs: https://docs.polymarket.com/developers/CLOB/orders/get-order
  # Endpoint: GET /data/order/<order_hash>
  def get_order(order_id)
    response = authenticated_get("/data/order/#{order_id}")
    parse_response(response)
  end

  # Get trades for the authenticated user
  # Docs: https://docs.polymarket.com/developers/CLOB/trades/trades
  # Endpoint: GET /data/trades
  def get_trades(market: nil, asset_id: nil, after: nil, before: nil)
    query = {}
    query[:market] = market if market
    query[:asset_id] = asset_id if asset_id
    query[:after] = after if after
    query[:before] = before if before

    path = '/data/trades'
    path += "?#{URI.encode_www_form(query)}" if query.any?

    response = authenticated_get(path)
    parse_response(response)
  end

  # Generic bet placement (matches Python's place_live_limit_order)
  def place_bet(token_id:, side:, price:, size:, neg_risk: false, trade: nil, expiration_epoch: nil)
    # Validate inputs (like Python's validators)
    raise ArgumentError, "side must be BUY or SELL" unless ['BUY', 'SELL'].include?(side.to_s.upcase)
    raise ArgumentError, "price must be between 0.01 and 0.99" unless (0.01..0.99).cover?(price.to_f)
    raise ArgumentError, "size must be > 0" unless size.to_f > 0

    unless check_allowances(neg_risk: neg_risk)
      raise "Funder has not approved Exchange contract to spend USDC. User must approve first."
    end

    # Normalize amounts to exchange precision before validating notional
    normalized_price = price.to_f.round(2)
    size_tokens, usdc_notional = normalize_for_precision(side: side, price: normalized_price, size: size.to_f)

    # Validate minimum notional ($1) - matches Python's guard (after precision rounding)
    notional = (side.upcase == 'BUY' ? normalized_price : (1.0 - normalized_price)) * size_tokens
    if notional < 1.0
      min_size = (1.0 / (side.upcase == 'BUY' ? normalized_price : (1.0 - normalized_price))).ceil
      raise ArgumentError, "Order notional $#{notional.round(2)} is below $1 minimum. Need at least #{min_size} shares at this price."
    end

    Rails.logger.info("=== Placing Bet ===")
    Rails.logger.info("Notional value: $#{notional.round(2)}")
    Rails.logger.info("NegRisk market: #{neg_risk}")
    Rails.logger.info("Precision-adjusted: size_tokens=#{size_tokens}, usdc_notional=#{usdc_notional}")

    # Double-check notional after precision rounding matches expected
    actual_notional = if side.upcase == 'BUY'
      usdc_notional  # For BUY, maker amount is the USDC we're paying
    else
      # For SELL, actual USDC notional is what we receive (calculated in normalize_for_precision)
      usdc_notional
    end

    if actual_notional < 1.0
      min_size_for_notional = if side.upcase == 'BUY'
        (1.0 / normalized_price).ceil
      else
        (1.0 / (1.0 - normalized_price)).ceil
      end
      raise ArgumentError, "Actual notional $#{actual_notional.round(4)} is below $1 minimum after precision rounding. Need at least #{min_size_for_notional} shares at this price."
    end

    fee_rate = get_fee_rate_bps(token_id)

    order = build_order(
      token_id: token_id,
      side: side,
      price: normalized_price,
      size: size_tokens,
      expiration_epoch: expiration_epoch,
      fee_rate_bps: fee_rate
    )

    signed_order = sign_order_eip712(order, neg_risk: neg_risk)
    submit_order(signed_order, trade: trade, order_price: normalized_price, order_size: size_tokens, expiration_epoch: expiration_epoch)
  end

  # Simplified place_bet that doesn't create PolymarketOrder records
  # Returns the API response directly for SimpleTrade to handle
  def place_bet_simple(token_id:, side:, price:, size:, neg_risk: false, expiration_epoch: nil, order_type: nil)
    # Validate inputs (like Python's validators)
    raise ArgumentError, "side must be BUY or SELL" unless ['BUY', 'SELL'].include?(side.to_s.upcase)
    raise ArgumentError, "price must be between 0.01 and 0.99" unless (0.01..0.99).cover?(price.to_f)
    raise ArgumentError, "size must be > 0" unless size.to_f > 0

    unless check_allowances(neg_risk: neg_risk)
      raise "Funder has not approved Exchange contract to spend USDC. User must approve first."
    end

    # Normalize amounts to exchange precision before validating notional
    normalized_price = price.to_f.round(2)
    size_tokens, usdc_notional = normalize_for_precision(side: side, price: normalized_price, size: size.to_f, order_type: order_type)

    # Validate minimum notional ($1) - matches Python's guard (after precision rounding)
    notional = (side.upcase == 'BUY' ? normalized_price : (1.0 - normalized_price)) * size_tokens
    if notional < 1.0
      min_size = (1.0 / (side.upcase == 'BUY' ? normalized_price : (1.0 - normalized_price))).ceil
      raise ArgumentError, "Order notional $#{notional.round(2)} is below $1 minimum. Need at least #{min_size} shares at this price."
    end

    Rails.logger.info("=== Placing Bet (Simple) ===")
    Rails.logger.info("Order type: #{order_type || 'GTC (limit)'}")
    Rails.logger.info("Notional value: $#{notional.round(2)}")
    Rails.logger.info("NegRisk market: #{neg_risk}")

    # Double-check notional after precision rounding
    actual_notional = if side.upcase == 'BUY'
      usdc_notional
    else
      usdc_notional
    end

    if actual_notional < 1.0
      min_size_for_notional = if side.upcase == 'BUY'
        (1.0 / normalized_price).ceil
      else
        (1.0 / (1.0 - normalized_price)).ceil
      end
      raise ArgumentError, "Actual notional $#{actual_notional.round(4)} is below $1 minimum after precision rounding. Need at least #{min_size_for_notional} shares at this price."
    end

    fee_rate = get_fee_rate_bps(token_id)

    order = build_order(
      token_id: token_id,
      side: side,
      price: normalized_price,
      size: size_tokens,
      expiration_epoch: expiration_epoch,
      order_type: order_type,
      fee_rate_bps: fee_rate
    )

    # Store order payload for debugging (accessible via last_order_payload)
    @last_order_payload = {
      'maker' => order[:maker],
      'tokenId' => order[:tokenId].to_s,
      'makerAmount' => order[:makerAmount],
      'takerAmount' => order[:takerAmount],
      'side' => order[:side] == 0 ? 'BUY' : 'SELL',
      'expiration' => order[:expiration],
      'signatureType' => order[:signatureType],
      'feeRateBps' => fee_rate,
      'neg_risk' => neg_risk,
      'order_type' => order_type,
      'price' => normalized_price,
      'size_tokens' => size_tokens,
      'usdc_notional' => usdc_notional
    }

    signed_order = sign_order_eip712(order, neg_risk: neg_risk)
    submit_order_simple(signed_order, expiration_epoch: expiration_epoch, order_type: order_type)
  end


  # Copy existing PolymarketTrade
  def copy_trade(polymarket_trade)
    # Auto-detect negRisk from trade's raw_json market data
    neg_risk = polymarket_trade.raw_json&.dig('market', 'negRisk') || false

    place_bet(
      token_id: polymarket_trade.token_id,
      side: polymarket_trade.side,
      price: polymarket_trade.price.to_f,
      size: polymarket_trade.size.to_f,
      neg_risk: neg_risk
    )
  end

  # Redeem winning positions from resolved markets
  # Uses CTF contract's redeemPositions function
  # Executes through the proxy wallet so positions are redeemed for the correct address
  def redeem_position(condition_id)
    Rails.logger.info("=== Redeeming Position ===")
    Rails.logger.info("Condition ID: #{condition_id}")

    begin
      # Build the redeemPositions calldata for CTF contract
      redeem_calldata = build_redeem_calldata(condition_id)

      # Get the funder key for signing
      funder_key = @account.funder_key
      signer_address = checksum_address(funder_key.address.to_s)
      proxy_address = checksum_address(@account.funder_address)

      Rails.logger.info("Signer: #{signer_address}")
      Rails.logger.info("Proxy (funder): #{proxy_address}")

      # Check if signer and proxy are the same (non-Magic wallet setup)
      if signer_address.downcase == proxy_address.downcase
        # Direct call - signer is the token holder
        Rails.logger.info("Direct redemption (signer == funder)")
        final_calldata = redeem_calldata
        target_contract = CTF_CONTRACT
      else
        # Proxy wallet - need to identify wallet type and execute accordingly
        Rails.logger.info("Proxy wallet redemption (signer != funder)")
        Rails.logger.info("Proxy address: #{proxy_address}")

        # Detect wallet type
        wallet_type = detect_wallet_type(proxy_address)
        Rails.logger.info("Detected wallet type: #{wallet_type}")

        case wallet_type
        when :gnosis_safe
          final_calldata = build_safe_exec_transaction(
            funder_key, proxy_address, CTF_CONTRACT, 0, redeem_calldata
          )
        when :polymarket_proxy
          # First, check who owns the proxy and if redeemPositions would work
          diagnose_proxy_issue(signer_address, proxy_address, CTF_CONTRACT, redeem_calldata)

          # Polymarket uses a custom proxy with specific function
          final_calldata = build_polymarket_proxy_calldata(
            funder_key, signer_address, proxy_address, CTF_CONTRACT, 0, redeem_calldata
          )
        else
          raise "Unknown wallet type for #{proxy_address}. Cannot determine how to execute transactions through this proxy."
        end

        target_contract = proxy_address
      end

      # Get nonce for the signer address
      nonce = get_nonce(signer_address)
      Rails.logger.info("Nonce: #{nonce}")

      # Get current gas price
      gas_price = get_gas_price
      Rails.logger.info("Gas price: #{gas_price}")

      # Build transaction params for gas estimation
      tx_params = {
        from: signer_address,
        to: target_contract,
        data: final_calldata,
        value: '0x0'
      }

      # Estimate gas with buffer
      gas_estimate = estimate_gas(tx_params)
      gas_limit = (gas_estimate * 1.3).to_i # 30% buffer
      Rails.logger.info("Gas estimate: #{gas_estimate}, Gas limit: #{gas_limit}")

      # Build and sign transaction
      signed_tx_hex = build_and_sign_legacy_tx(
        funder_key,
        nonce: nonce,
        gas_price: gas_price,
        gas_limit: gas_limit,
        to: target_contract,
        value: 0,
        data: final_calldata,
        chain_id: CHAIN_ID
      )

      # Send the transaction
      tx_hash = send_raw_transaction(signed_tx_hex)
      Rails.logger.info("✅ Redemption transaction sent: #{tx_hash}")

      { success: true, tx_hash: tx_hash }
    rescue => e
      Rails.logger.error("Redemption failed: #{e.message}")
      Rails.logger.error(e.backtrace.first(5).join("\n"))
      { success: false, error: e.message }
    end
  end

  # Helper: Get market info by slug (to find token IDs)
  def get_market_info(slug)
    client = PolymarketClient.new
    markets = client.market_by_slug(slug)

    return nil unless markets&.any?

    # market_by_slug returns an array, get the first one
    market = markets.first

    # Extract outcomes, prices, and token IDs
    # These fields come as JSON strings, need to parse them
    outcomes = JSON.parse(market['outcomes'] || '[]')
    prices = JSON.parse(market['outcomePrices'] || '[]')
    token_ids = JSON.parse(market['clobTokenIds'] || '[]')

    {
      title: market['question'],
      slug: slug,
      condition_id: market['conditionId'],
      active: market['active'],
      accepting_orders: market['acceptingOrders'],
      tokens: outcomes.each_with_index.map do |outcome, i|
        {
          outcome: outcome,
          token_id: token_ids[i],
          price: prices[i]&.to_f
        }
      end
    }
  end

  private

  def authenticated_get(path)
    uri = URI("#{CLOB_URL}#{path}")
    headers = create_l2_headers('GET', path, '')
    self.class.get(uri.to_s, headers: headers)
  end

  def authenticated_post(path, body_json)
    # Use JSON string for HMAC signature calculation
    headers = create_l2_headers('POST', path, body_json)

    # Critical: Match Python client headers EXACTLY (from py_clob_client/http_helpers/helpers.py)
    headers['Content-Type'] = 'application/json'
    headers['Accept'] = '*/*'
    headers['Connection'] = 'keep-alive'
    headers['User-Agent'] = 'ruby_clob_client'

    # Use absolute URL to avoid any base_uri/proxy resolution issues
    response = self.class.post("#{CLOB_URL}#{path}", headers: headers, body: body_json)
    response
  end

  def checksum_address(address)
    Eth::Address.new(address).checksummed
  end

  def check_allowances(neg_risk: false)
    # Check if funder has approved the Exchange contract
    usdc_contract = '0x2791Bca1f2de4661ED88A30C99A7a9449Aa84174' # USDC.e

    # Use correct exchange contract based on market type
    exchange_address = neg_risk ? NEG_RISK_EXCHANGE_CONTRACT : EXCHANGE_CONTRACT

    # Call allowance(owner, spender) on USDC contract
    function_selector = '0xdd62ed3e' # allowance(address,address)
    owner = @account.funder_address.gsub(/^0x/, '').rjust(64, '0')
    spender = exchange_address.gsub(/^0x/, '').rjust(64, '0')
    data = function_selector + owner + spender

    response = HTTParty.post(
      'https://polygon-mainnet.g.alchemy.com/v2/WmL2QdgHyYncDfo6_gyrh',
      headers: { 'Content-Type' => 'application/json' },
      body: {
        jsonrpc: '2.0',
        method: 'eth_call',
        params: [
          { to: usdc_contract, data: data },
          'latest'
        ],
        id: 1
      }.to_json
    )

    if response.success? && response['result']
      allowance = response['result'].to_i(16)
      Rails.logger.info("USDC Allowance: #{allowance / 1e6} USDC")
      allowance > 0
    else
      false
    end
  end

  def build_order(token_id:, side:, price:, size:, expiration_epoch: nil, order_type: nil, fee_rate_bps: 0)
    # Convert token_id to integer
    token_id_int = if token_id.to_s.start_with?('0x')
      token_id.to_s.gsub(/^0x/, '').to_i(16)
    else
      token_id.to_i
    end

    normalized_price = price.to_f.round(2)
    size_tokens, usdc_notional = normalize_for_precision(side: side, price: normalized_price, size: size.to_f, order_type: order_type)

    if side.upcase == 'BUY'
      if order_type == 'FAK'
        # Market BUY: maker=USDC (2 decimals), taker=tokens (4 decimals)
        # - 2 decimals = multiply by 10^2, round, then * 10000 to get to 10^6 units
        # - 4 decimals = multiply by 10^4, round, then * 100 to get to 10^6 units
        maker_amount = (usdc_notional * 10**2).round * 10000
        taker_amount = (size_tokens * 10**4).round * 100
      else
        # Limit BUY: maker=USDC (4 decimals), taker=tokens (2 decimals)
        # - 4 decimals = multiply by 10^4, round, then * 100 to get to 10^6 units
        # - 2 decimals = multiply by 10^2, round, then * 10000 to get to 10^6 units
        maker_amount = (usdc_notional * 10**4).round * 100
        taker_amount = (size_tokens * 10**2).round * 10000
      end
    else
      # SELL: maker=tokens (2 decimals), taker=USDC (4 decimals) — same for both limit and FAK
      maker_amount = (size_tokens * 10**2).round * 10000
      taker_amount = (usdc_notional * 10**4).round * 100
    end

    # maker = funder (proxy wallet where USDC is held)
    # signer = address derived from private key (authorizes the order)
    # This matches py-clob-client: maker=self.funder, signer=self.signer.address()
    # IMPORTANT: Use checksummed addresses for signing (EIP-712 normalizes them)
    maker_address = checksum_address(@account.funder_address)
    signer_address = checksum_address(@account.funder_key.address.to_s)

    # Use signature_type from account (1=Magic/email, 2=Browser wallet)
    sig_type = @account.signature_type || PolymarketAccount::SIGNATURE_TYPE_MAGIC

    # Calculate expiration: use provided epoch timestamp, or 0 (no expiration)
    expiration_timestamp = if expiration_epoch.is_a?(Integer) && expiration_epoch > 0
      expiration_epoch
    else
      0
    end

    # Minimal telemetry
    expiration_info = expiration_timestamp > 0 ? "exp=#{Time.at(expiration_timestamp)}" : "exp=none"
    Rails.logger.info("Building order: token=#{token_id_int}, side=#{side.upcase}, price=#{normalized_price}, size=#{size}, #{expiration_info}")

    {
      # Match Python client's salt size (smaller int) to avoid API rejection
      salt: SecureRandom.random_number(2**31 - 1),
      maker: maker_address,
      signer: signer_address,
      taker: '0x0000000000000000000000000000000000000000',  # Zero address (public order)
      tokenId: token_id_int,
      makerAmount: maker_amount,
      takerAmount: taker_amount,
      expiration: expiration_timestamp,
      nonce: 0,
      feeRateBps: fee_rate_bps,
      side: side.upcase == 'BUY' ? 0 : 1,
      signatureType: sig_type
    }
  end

  # Precision rules per CLOB error messages:
  # - For SELL: maker (tokens) max 2 decimals, taker (USDC) max 4 decimals
  # - For BUY:  maker (USDC)  max 4 decimals, taker (tokens) max 2 decimals
  # Returns [rounded_size_tokens, rounded_usdc_notional]
  def normalize_for_precision(side:, price:, size:, order_type: nil)
    s = side.to_s.upcase
    if order_type == 'FAK' && s == 'BUY'
      # Market BUY: maker=USDC (2 dp), taker=tokens (4 dp)
      usdc_notional = (size * price).round(2)
      size_tokens = (usdc_notional / price).round(4)
    else
      # Limit (or market SELL): maker precision unchanged
      size_tokens = size.round(2)
      usdc_notional = (size_tokens * price).round(4)
    end
    [size_tokens, usdc_notional]
  end

  def sign_order_eip712(order, neg_risk: false)
    # Use correct exchange contract based on market type
    exchange_address = neg_risk ? NEG_RISK_EXCHANGE_CONTRACT : EXCHANGE_CONTRACT

    domain = {
      name: 'Polymarket CTF Exchange',
      version: '1',
      chainId: CHAIN_ID,
      verifyingContract: exchange_address
    }

    types = {
      EIP712Domain: [
        { name: 'name', type: 'string' },
        { name: 'version', type: 'string' },
        { name: 'chainId', type: 'uint256' },
        { name: 'verifyingContract', type: 'address' }
      ],
      Order: [
        { name: 'salt', type: 'uint256' },
        { name: 'maker', type: 'address' },
        { name: 'signer', type: 'address' },
        { name: 'taker', type: 'address' },
        { name: 'tokenId', type: 'uint256' },
        { name: 'makerAmount', type: 'uint256' },
        { name: 'takerAmount', type: 'uint256' },
        { name: 'expiration', type: 'uint256' },
        { name: 'nonce', type: 'uint256' },
        { name: 'feeRateBps', type: 'uint256' },
        { name: 'side', type: 'uint8' },
        { name: 'signatureType', type: 'uint8' }
      ]
    }

    # Combine into full EIP-712 typed data structure
    typed_data = {
      types: types,
      primaryType: 'Order',
      domain: domain,
      message: order
    }

    funder_key = @account.funder_key
    signature = funder_key.sign_typed_data(typed_data)

    # Ensure signature has 0x prefix and is properly formatted
    signature = "0x#{signature}" unless signature.start_with?('0x')

    # Format order for API submission per CLOB API docs:
    # Per Python py-clob-client:
    # - salt: integer
    # - signatureType: integer
    # - side: "BUY" or "SELL" string (NOT "0" or "1")
    # - addresses: checksummed (already checksummed in build_order)
    # - amounts, nonce, expiration, feeRateBps: strings
    order_for_api = {
      salt: order[:salt],                                    # integer (keep as-is)
      maker: order[:maker].to_s,                             # already checksummed
      signer: order[:signer].to_s,                           # already checksummed
      taker: order[:taker].to_s,                             # already checksummed
      tokenId: order[:tokenId].to_s,                         # string
      makerAmount: order[:makerAmount].to_s,                 # string
      takerAmount: order[:takerAmount].to_s,                 # string
      expiration: order[:expiration].to_s,                   # string
      nonce: order[:nonce].to_s,                             # string
      feeRateBps: order[:feeRateBps].to_s,                   # string
      side: order[:side] == 0 ? 'BUY' : 'SELL',              # "BUY" or "SELL" string
      signatureType: order[:signatureType],                  # integer (keep as-is)
      signature: signature                                   # string
    }

    order_for_api
  end

  def submit_order(signed_order, trade: nil, order_price: nil, order_size: nil, expiration_epoch: nil)
    creds = get_or_refresh_api_creds
    path = '/order'

    # Determine order type: GTD (Good Till Date) if expiration is set, otherwise GTC (Good Till Cancel)
    order_type = if expiration_epoch.is_a?(Integer) && expiration_epoch > 0
      'GTD'
    else
      'GTC'
    end

    body_hash = {
      order: signed_order,
      owner: creds['apiKey'],
      orderType: order_type
    }

    # Convert to JSON for HMAC signature and sending
    body_json = body_hash.to_json
    Rails.logger.info("=== Submitting Order ===")
    Rails.logger.info("Order type: #{order_type}, expiration: #{expiration_epoch ? Time.at(expiration_epoch) : 'none'}")

    # Extract order details before submission (needed for failed order record)
    order_side = (signed_order[:side].to_s == '0' || signed_order[:side].to_s.upcase == 'BUY') ? 'BUY' : 'SELL'
    order_token_id = signed_order[:tokenId].to_s

    begin
      response = authenticated_post(path, body_json)
      unless response.success?
        error_data = JSON.parse(response.body) rescue {}

        # Extract meaningful error message, avoiding large response bodies
        error_msg = if error_data['errorMsg'].present?
          error_data['errorMsg'].to_s
        elsif error_data['error'].present?
          error_data['error'].to_s
        elsif response.body.present?
          # Truncate response body if it's too large (could be HTML or large JSON)
          body_str = response.body.to_s
          body_str.length > 500 ? body_str[0..500] + "..." : body_str
        else
          "HTTP #{response.code} error"
        end

        create_failed_order(order_side, order_token_id, body_hash, error_data, "Order placement failed: #{error_msg}", trade: trade, order_price: order_price, order_size: order_size)
        raise StandardError.new("Order placement failed: #{error_msg}")
      end
    rescue StandardError => e
      # Only create failed order if it's a real exception (not our own error that already created one)
      if e.message.start_with?("Order placement failed:")
        raise # Re-raise our own error without creating duplicate
      else
        error_response = { error: e.message, backtrace: e.backtrace.first(5) }
        create_failed_order(order_side, order_token_id, body_hash, error_response, "Order submission error: #{e.message}", trade: trade, order_price: order_price, order_size: order_size)
        raise
      end
    end

    parsed = JSON.parse(response.body)
    begin
      Rails.logger.info("Creating PolymarketOrder: #{parsed}")
      raw_status = (parsed['status'] || '').to_s.downcase
      status_map = {
        'live' => 'OPEN',
        'open' => 'OPEN',
        'partially_filled' => 'PARTIALLY_FILLED',
        'partial' => 'PARTIALLY_FILLED',
        'filled' => 'FILLED',
        'matched' => 'FILLED',
        'cancelled' => 'CANCELLED',
        'canceled' => 'CANCELLED',
        'expired' => 'EXPIRED'
      }
      normalized_status = status_map[raw_status] || 'OPEN'

      # Extract fill data if order was immediately matched/filled
      filled_size = if normalized_status == 'FILLED' && parsed['takingAmount']
        parsed['takingAmount'].to_f
      else
        nil
      end

      avg_fill_price = if normalized_status == 'FILLED' && parsed['makingAmount'] && parsed['takingAmount']
        parsed['makingAmount'].to_f / parsed['takingAmount'].to_f
      else
        nil
      end

      rec = PolymarketOrder.create!(
        polymarket_account: @account,
        polymarket_trade: trade,
        admin_user: @account.admin_user,
        order_id: parsed['orderID'] || parsed['orderId'],
        status: normalized_status,
        side: (signed_order[:side].to_s == '0' || signed_order[:side].to_s.upcase == 'BUY') ? 'BUY' : 'SELL',
        token_id: signed_order[:tokenId].to_s,
        price: order_price,
        size: order_size,
        filled_size: filled_size || 0,
        avg_fill_price: avg_fill_price,
        payload: body_hash,
        last_response: parsed,
        placed_at: Time.current,
        last_checked_at: Time.current
      )
      # Only poll if order is not already filled (matched orders are immediately filled)
      unless normalized_status == 'FILLED'
        begin
        PolymarketOrderPollJob.perform_later(rec.id)
        rescue => e
          # If enqueueing fails (e.g., delayed_jobs table doesn't exist), log but don't fail order creation
          Rails.logger.error("Failed to enqueue PolymarketOrderPollJob for order #{rec.id}: #{e.message}")
          Rails.logger.error("This usually means the delayed_jobs table doesn't exist. Run: rails db:migrate")
        end
      end
    rescue => e
      Rails.logger.error("Failed to persist PolymarketOrder: #{e.message}")
      Rails.logger.error("Backtrace: #{e.backtrace.first(5).join("\n")}")
      Rails.logger.error("Order data: account=#{@account.id}, trade=#{trade&.id}, order_id=#{parsed['orderID'] || parsed['orderId']}")
    end

    parsed
  end

  def create_l2_headers(method, path, body = '')
    timestamp = Time.now.to_i.to_s
    creds = get_or_refresh_api_creds

    message = timestamp + method + path
    message += body if body && !body.empty?

    begin
      decoded_secret = Base64.urlsafe_decode64(creds['secret'])
    rescue ArgumentError
      secret_with_padding = creds['secret']
      secret_with_padding += '=' * (4 - secret_with_padding.length % 4) if secret_with_padding.length % 4 != 0
      decoded_secret = Base64.urlsafe_decode64(secret_with_padding)
    end

    hmac_digest = OpenSSL::HMAC.digest('sha256', decoded_secret, message)
    signature = Base64.urlsafe_encode64(hmac_digest).chomp

    {
      'POLY_ADDRESS' => checksum_address(@account.funder_key.address.to_s),  # Signer address (checksummed)
      'POLY_SIGNATURE' => signature,
      'POLY_TIMESTAMP' => timestamp,
      'POLY_API_KEY' => creds['apiKey'],
      'POLY_PASSPHRASE' => creds['passphrase']
    }
  end


  # Get API credentials (stored in database)
  def get_or_refresh_api_creds
    return @api_creds if @api_creds

    @api_creds = {
      'apiKey' => @account.api_key,
      'secret' => @account.api_secret,
      'passphrase' => @account.api_passphrase
    }
    @api_creds
  rescue => e
    Rails.logger.error("Failed to load API credentials: #{e.message}")
    raise "Cannot authenticate with Polymarket CLOB: #{e.message}"
  end

  # Simplified submit_order that doesn't create PolymarketOrder records
  def submit_order_simple(signed_order, expiration_epoch: nil, order_type: nil)
    creds = get_or_refresh_api_creds
    path = '/order'

    # Resolve order type: explicit param takes precedence, then GTD/GTC fallback
    resolved_order_type = if order_type.present?
      order_type
    elsif expiration_epoch.is_a?(Integer) && expiration_epoch > 0
      'GTD'
    else
      'GTC'
    end

    body_hash = {
      order: signed_order,
      owner: creds['apiKey'],
      orderType: resolved_order_type
    }

    # Convert to JSON for HMAC signature and sending
    body_json = body_hash.to_json
    Rails.logger.info("=== Submitting Order (Simple) ===")
    Rails.logger.info("Order type: #{resolved_order_type}, expiration: #{expiration_epoch ? Time.at(expiration_epoch) : 'none'}")

    begin
      response = authenticated_post(path, body_json)
      unless response.success?
        error_data = JSON.parse(response.body) rescue {}

        # Extract meaningful error message
        error_msg = if error_data['errorMsg'].present?
          error_data['errorMsg'].to_s
        elsif error_data['error'].present?
          error_data['error'].to_s
        elsif response.body.present?
          body_str = response.body.to_s
          body_str.length > 500 ? body_str[0..500] + "..." : body_str
        else
          "HTTP #{response.code} error"
        end

        Rails.logger.error("Order placement failed: #{error_msg}")
        @last_error_response = error_data.merge('http_status' => response.code)
        raise StandardError.new("Order placement failed: #{error_msg}")
      end
    rescue StandardError => e
      Rails.logger.error("Order submission error: #{e.message}")
      raise
    end

    parsed = JSON.parse(response.body)
    Rails.logger.info("✓ Order submitted successfully: #{parsed['orderID'] || parsed['orderId']}")
    parsed
  end


  def create_failed_order(side, token_id, payload, error_response, error_message, trade: nil, order_price: nil, order_size: nil)
    PolymarketOrder.create!(
      polymarket_account: @account,
      polymarket_trade: trade,
      admin_user: @account.admin_user,
      order_id: "failed_#{SecureRandom.hex(8)}",
      status: 'FAILED',
      side: side,
      token_id: token_id,
      price: order_price,
      size: order_size,
      payload: payload,
      last_response: error_response,
      placed_at: Time.current,
      last_checked_at: Time.current,
      error: error_message
    )
    Rails.logger.error("Created FAILED order record: #{error_message}")
  rescue => e
    Rails.logger.error("Failed to create FAILED order record: #{e.message}")
  end

  def parse_response(response)
    return nil unless response.success?
    JSON.parse(response.body)
  rescue JSON::ParserError => e
    Rails.logger.error("Failed to parse response: #{e.message}")
    nil
  end

  # Diagnose why proxy calls might be failing
  def diagnose_proxy_issue(signer_address, proxy_address, target_contract, inner_calldata)
    Rails.logger.info("=== Diagnosing Proxy Issue ===")

    # Check 1: Who owns the proxy?
    owner_selectors = [
      { name: 'owner()', selector: '0x8da5cb5b' },
      { name: 'getOwner()', selector: '0x893d20e8' },
    ]

    owner_selectors.each do |check|
      response = HTTParty.post(
        POLYGON_RPC,
        headers: { 'Content-Type' => 'application/json' },
        body: {
          jsonrpc: '2.0',
          method: 'eth_call',
          params: [{ to: proxy_address, data: check[:selector] }, 'latest'],
          id: 1
        }.to_json
      )

      if response.success? && response['result'] && response['result'].length == 66
        owner = '0x' + response['result'][-40..-1]
        Rails.logger.info("Proxy #{check[:name]}: #{owner}")
        if owner.downcase == signer_address.downcase
          Rails.logger.info("✓ Signer IS the owner")
        else
          Rails.logger.info("✗ Signer is NOT the owner! Expected: #{signer_address}")
        end
      end
    end

    # Check 2: Would redeemPositions work if called FROM the proxy?
    Rails.logger.info("Testing if redeemPositions would work from proxy...")
    response = HTTParty.post(
      POLYGON_RPC,
      headers: { 'Content-Type' => 'application/json' },
      body: {
        jsonrpc: '2.0',
        method: 'eth_call',
        params: [
          { from: proxy_address, to: target_contract, data: inner_calldata },
          'latest'
        ],
        id: 1
      }.to_json
    )

    if response.success?
      if response['error']
        Rails.logger.info("✗ redeemPositions would FAIL: #{response['error']['message']}")
        if response['error']['data']
          Rails.logger.info("  Revert data: #{response['error']['data']}")
        end
      elsif response['result'] == '0x'
        Rails.logger.info("✓ redeemPositions would succeed (empty return)")
      else
        Rails.logger.info("✓ redeemPositions returned: #{response['result'].truncate(66)}")
      end
    else
      Rails.logger.info("✗ RPC call failed: #{response.body}")
    end

    # Check 3: Test a simple proxy call with eth_call to get revert reason
    Rails.logger.info("Testing proxy function with eth_call to get revert reason...")
    test_selector = Eth::Util.keccak256('proxy((address,bytes)[])')[0,4].unpack1('H*')
    test_calldata = encode_proxy_call_simple(test_selector, target_contract, inner_calldata.gsub(/^0x/, ''))

    response = HTTParty.post(
      POLYGON_RPC,
      headers: { 'Content-Type' => 'application/json' },
      body: {
        jsonrpc: '2.0',
        method: 'eth_call',
        params: [
          { from: signer_address, to: proxy_address, data: test_calldata },
          'latest'
        ],
        id: 1
      }.to_json
    )

    if response.success?
      if response['error']
        Rails.logger.info("✗ proxy() call failed: #{response['error']['message']}")
        if response['error']['data']
          revert_data = response['error']['data']
          Rails.logger.info("  Revert data: #{revert_data}")
          # Try to decode common revert reasons
          if revert_data.start_with?('0x08c379a0')
            # Error(string) - standard revert
            # Skip selector (4 bytes) + offset (32 bytes) + length (32 bytes) = 68 hex chars + 2 for 0x
            msg_start = 138
            msg_length = revert_data[74..137].to_i(16) * 2
            if msg_length > 0 && msg_start + msg_length <= revert_data.length
              error_msg = [revert_data[msg_start, msg_length]].pack('H*')
              Rails.logger.info("  Decoded error: #{error_msg}")
            end
          end
        end
      else
        Rails.logger.info("✓ proxy() call succeeded: #{response['result'].truncate(66)}")
      end
    end

    Rails.logger.info("=== End Diagnosis ===")
  end

  # Detect what type of wallet/proxy the address is
  def detect_wallet_type(address)
    # Try various function selectors to identify the wallet type

    checks = [
      # Gnosis Safe: nonce()
      { selector: '0xaffed0e0', type: :gnosis_safe, name: 'nonce()' },
      # Gnosis Safe: getOwners()
      { selector: '0xa0e67e2b', type: :gnosis_safe, name: 'getOwners()' },
      # Polymarket Proxy: operator()
      { selector: '0x570ca735', type: :polymarket_proxy, name: 'operator()' },
      # Polymarket Proxy: getImplementation()
      { selector: '0xaaf10f42', type: :polymarket_proxy, name: 'getImplementation()' },
      # ERC-1967 Proxy: implementation slot check
      { selector: '0x5c60da1b', type: :erc1967_proxy, name: 'implementation()' },
    ]

    checks.each do |check|
      begin
        response = HTTParty.post(
          POLYGON_RPC,
          headers: { 'Content-Type' => 'application/json' },
          body: {
            jsonrpc: '2.0',
            method: 'eth_call',
            params: [{ to: address, data: check[:selector] }, 'latest'],
            id: 1
          }.to_json
        )

        if response.success? && response['result'] && response['result'] != '0x' && !response['error']
          Rails.logger.info("✓ #{check[:name]} returned: #{response['result'].truncate(66)}")
          return check[:type]
        else
          Rails.logger.info("✗ #{check[:name]} failed or empty")
        end
      rescue => e
        Rails.logger.info("✗ #{check[:name]} error: #{e.message}")
      end
    end

    # If none matched, try to get contract code to see if it's a proxy
    code = get_contract_code(address)
    if code && code.length > 2
      Rails.logger.info("Contract has code (#{code.length} chars), assuming Polymarket proxy")
      return :polymarket_proxy
    end

    :unknown
  end

  # Get contract bytecode
  def get_contract_code(address)
    response = HTTParty.post(
      POLYGON_RPC,
      headers: { 'Content-Type' => 'application/json' },
      body: {
        jsonrpc: '2.0',
        method: 'eth_getCode',
        params: [address, 'latest'],
        id: 1
      }.to_json
    )

    response['result'] if response.success?
  end

  # Build calldata for Polymarket's proxy wallet
  # Tries multiple proxy function variants
  def build_polymarket_proxy_calldata(signer_key, signer_address, proxy_address, to_address, value, inner_data)
    inner_hex = inner_data.to_s.gsub(/^0x/, '')

    # Try different function selectors for Polymarket proxy
    # Compute correct function selectors
    variants = [
      # ProxyWallet.proxy - array of (address, bytes) tuples
      { name: 'proxy((address,bytes)[])', selector: Eth::Util.keccak256('proxy((address,bytes)[])')[0,4].unpack1('H*') },
      # Alternative with value
      { name: 'proxy((address,uint256,bytes)[])', selector: Eth::Util.keccak256('proxy((address,uint256,bytes)[])')[0,4].unpack1('H*') },
      # Simple execute patterns
      { name: 'execute(address,bytes)', selector: Eth::Util.keccak256('execute(address,bytes)')[0,4].unpack1('H*') },
      { name: 'execute(address,uint256,bytes)', selector: Eth::Util.keccak256('execute(address,uint256,bytes)')[0,4].unpack1('H*') },
      # Call patterns
      { name: 'call(address,bytes)', selector: Eth::Util.keccak256('call(address,bytes)')[0,4].unpack1('H*') },
      { name: 'proxyCall(address,bytes)', selector: Eth::Util.keccak256('proxyCall(address,bytes)')[0,4].unpack1('H*') },
    ]

    Rails.logger.info("Trying #{variants.length} proxy function variants...")

    variants.each do |variant|
      Rails.logger.info("Trying Polymarket proxy function: #{variant[:name]}")

      calldata = case variant[:name]
      when 'proxy((address,bytes)[])'
        encode_proxy_call_simple(variant[:selector], to_address, inner_hex)
      when 'proxy((address,uint256,bytes)[])'
        encode_proxy_call_with_value(variant[:selector], to_address, value, inner_hex)
      when 'execute(address,bytes)', 'call(address,bytes)', 'proxyCall(address,bytes)'
        encode_execute_simple(variant[:selector], to_address, inner_hex)
      when 'execute(address,uint256,bytes)'
        encode_execute_with_value(variant[:selector], to_address, value, inner_hex)
      end

      begin
        test_params = { from: signer_address, to: proxy_address, data: calldata, value: '0x0' }
        estimate_gas(test_params)
        Rails.logger.info("✓ #{variant[:name]} works!")
        return calldata
      rescue => e
        Rails.logger.info("✗ #{variant[:name]} failed: #{e.message.truncate(100)}")
      end
    end

    raise "No working proxy function found for Polymarket wallet #{proxy_address}. " \
          "Polymarket proxy wallets typically require Builder credentials to execute through their relayer. " \
          "Try using Polymarket's website to claim positions, or apply for Builder access at polymarket.com."
  end

  def encode_proxy_call_simple(selector, to_address, inner_hex)
    inner_bytes_length = inner_hex.length / 2
    padding_needed = (32 - (inner_bytes_length % 32)) % 32
    inner_hex_padded = inner_hex + ('00' * padding_needed)

    array_offset = '0000000000000000000000000000000000000000000000000000000000000020'
    array_length = '0000000000000000000000000000000000000000000000000000000000000001'
    tuple_offset = '0000000000000000000000000000000000000000000000000000000000000020'
    to_padded = to_address.gsub(/^0x/, '').downcase.rjust(64, '0')
    bytes_offset = '0000000000000000000000000000000000000000000000000000000000000040'
    bytes_length = inner_bytes_length.to_s(16).rjust(64, '0')

    '0x' + selector + array_offset + array_length + tuple_offset + to_padded + bytes_offset + bytes_length + inner_hex_padded
  end

  def encode_proxy_call_with_value(selector, to_address, value, inner_hex)
    inner_bytes_length = inner_hex.length / 2
    padding_needed = (32 - (inner_bytes_length % 32)) % 32
    inner_hex_padded = inner_hex + ('00' * padding_needed)

    array_offset = '0000000000000000000000000000000000000000000000000000000000000020'
    array_length = '0000000000000000000000000000000000000000000000000000000000000001'
    tuple_offset = '0000000000000000000000000000000000000000000000000000000000000020'
    to_padded = to_address.gsub(/^0x/, '').downcase.rjust(64, '0')
    value_padded = value.to_i.to_s(16).rjust(64, '0')
    bytes_offset = '0000000000000000000000000000000000000000000000000000000000000060'
    bytes_length = inner_bytes_length.to_s(16).rjust(64, '0')

    '0x' + selector + array_offset + array_length + tuple_offset + to_padded + value_padded + bytes_offset + bytes_length + inner_hex_padded
  end

  def encode_execute_simple(selector, to_address, inner_hex)
    inner_bytes_length = inner_hex.length / 2
    padding_needed = (32 - (inner_bytes_length % 32)) % 32
    inner_hex_padded = inner_hex + ('00' * padding_needed)

    to_padded = to_address.gsub(/^0x/, '').downcase.rjust(64, '0')
    bytes_offset = '0000000000000000000000000000000000000000000000000000000000000040'
    bytes_length = inner_bytes_length.to_s(16).rjust(64, '0')

    '0x' + selector + to_padded + bytes_offset + bytes_length + inner_hex_padded
  end

  def encode_execute_with_value(selector, to_address, value, inner_hex)
    inner_bytes_length = inner_hex.length / 2
    padding_needed = (32 - (inner_bytes_length % 32)) % 32
    inner_hex_padded = inner_hex + ('00' * padding_needed)

    to_padded = to_address.gsub(/^0x/, '').downcase.rjust(64, '0')
    value_padded = value.to_i.to_s(16).rjust(64, '0')
    bytes_offset = '0000000000000000000000000000000000000000000000000000000000000060'
    bytes_length = inner_bytes_length.to_s(16).rjust(64, '0')

    '0x' + selector + to_padded + value_padded + bytes_offset + bytes_length + inner_hex_padded
  end

  # Build execTransaction calldata for Gnosis Safe
  # Reference: https://docs.safe.global/advanced/smart-account-signatures
  def build_safe_exec_transaction(signer_key, safe_address, to_address, value, inner_data)
    # Get Safe nonce
    safe_nonce = get_safe_nonce(safe_address)
    Rails.logger.info("Safe nonce: #{safe_nonce}")

    # execTransaction parameters
    to = to_address
    tx_value = value.to_i
    data = inner_data.to_s.gsub(/^0x/, '')
    operation = 0  # 0 = Call, 1 = DelegateCall
    safe_tx_gas = 0
    base_gas = 0
    gas_price = 0
    gas_token = '0x0000000000000000000000000000000000000000'
    refund_receiver = '0x0000000000000000000000000000000000000000'

    # Build the Safe transaction hash for signing
    # This follows EIP-712 structured data hashing
    safe_tx_hash = build_safe_tx_hash(
      safe_address, to, tx_value, data, operation,
      safe_tx_gas, base_gas, gas_price, gas_token, refund_receiver, safe_nonce
    )

    Rails.logger.info("Safe TX hash: 0x#{safe_tx_hash.unpack1('H*')}")

    # Sign the hash with the owner's key
    signature = signer_key.sign(safe_tx_hash, CHAIN_ID)
    # Format: r (32 bytes) + s (32 bytes) + v (1 byte)
    sig_hex = signature.gsub(/^0x/, '')

    Rails.logger.info("Signature: 0x#{sig_hex}")

    # Build execTransaction calldata
    # Function: execTransaction(address,uint256,bytes,uint8,uint256,uint256,uint256,address,address,bytes)
    # Selector: 0x6a761202
    selector = '6a761202'

    # Encode parameters
    to_padded = to.gsub(/^0x/, '').downcase.rjust(64, '0')
    value_padded = tx_value.to_s(16).rjust(64, '0')

    # Data offset (10 params * 32 bytes = 320 = 0x140)
    data_offset = '0000000000000000000000000000000000000000000000000000000000000140'

    operation_padded = operation.to_s(16).rjust(64, '0')
    safe_tx_gas_padded = safe_tx_gas.to_s(16).rjust(64, '0')
    base_gas_padded = base_gas.to_s(16).rjust(64, '0')
    gas_price_padded = gas_price.to_s(16).rjust(64, '0')
    gas_token_padded = gas_token.gsub(/^0x/, '').rjust(64, '0')
    refund_receiver_padded = refund_receiver.gsub(/^0x/, '').rjust(64, '0')

    # Signatures offset (will be after data)
    data_bytes = [data].pack('H*')
    data_length = data_bytes.length
    data_length_padded = data_length.to_s(16).rjust(64, '0')
    data_padded = data + ('00' * ((32 - (data_length % 32)) % 32))

    # Calculate signatures offset: 0x140 (320) + 32 (data length) + data_padded.length/2
    sig_offset_value = 320 + 32 + (data_padded.length / 2)
    sig_offset = sig_offset_value.to_s(16).rjust(64, '0')

    # Signature data
    sig_length = sig_hex.length / 2
    sig_length_padded = sig_length.to_s(16).rjust(64, '0')
    sig_padded = sig_hex + ('00' * ((32 - (sig_length % 32)) % 32))

    # Construct full calldata
    calldata = '0x' + selector +
      to_padded +
      value_padded +
      data_offset +
      operation_padded +
      safe_tx_gas_padded +
      base_gas_padded +
      gas_price_padded +
      gas_token_padded +
      refund_receiver_padded +
      sig_offset +
      data_length_padded +
      data_padded +
      sig_length_padded +
      sig_padded

    calldata
  end

  # Get the nonce from a Gnosis Safe contract
  def get_safe_nonce(safe_address)
    # nonce() selector: 0xaffed0e0
    response = HTTParty.post(
      POLYGON_RPC,
      headers: { 'Content-Type' => 'application/json' },
      body: {
        jsonrpc: '2.0',
        method: 'eth_call',
        params: [
          { to: safe_address, data: '0xaffed0e0' },
          'latest'
        ],
        id: 1
      }.to_json
    )

    if response.success? && response['result']
      response['result'].to_i(16)
    else
      raise "Failed to get Safe nonce: #{response.body}"
    end
  end

  # Build the Safe transaction hash for signing (EIP-712)
  def build_safe_tx_hash(safe_address, to, value, data_hex, operation, safe_tx_gas, base_gas, gas_price, gas_token, refund_receiver, nonce)
    # Safe TX type hash
    safe_tx_typehash = Eth::Util.keccak256(
      "SafeTx(address to,uint256 value,bytes data,uint8 operation,uint256 safeTxGas,uint256 baseGas,uint256 gasPrice,address gasToken,address refundReceiver,uint256 nonce)"
    )

    # Hash the data
    data_bytes = [data_hex].pack('H*')
    data_hash = Eth::Util.keccak256(data_bytes)

    # Encode the struct
    encoded = safe_tx_typehash +
      [to.gsub(/^0x/, '')].pack('H64') +
      [value].pack('Q>').rjust(32, "\x00") +
      data_hash +
      [operation].pack('C').rjust(32, "\x00") +
      [safe_tx_gas].pack('Q>').rjust(32, "\x00") +
      [base_gas].pack('Q>').rjust(32, "\x00") +
      [gas_price].pack('Q>').rjust(32, "\x00") +
      [gas_token.gsub(/^0x/, '')].pack('H64') +
      [refund_receiver.gsub(/^0x/, '')].pack('H64') +
      [nonce].pack('Q>').rjust(32, "\x00")

    struct_hash = Eth::Util.keccak256(encoded)

    # Domain separator
    domain_separator = get_safe_domain_separator(safe_address)

    # Final hash: keccak256("\x19\x01" + domainSeparator + structHash)
    Eth::Util.keccak256("\x19\x01" + domain_separator + struct_hash)
  end

  # Get or compute the domain separator for a Safe
  def get_safe_domain_separator(safe_address)
    # Try to get from contract first
    # domainSeparator() selector: 0xf698da25
    response = HTTParty.post(
      POLYGON_RPC,
      headers: { 'Content-Type' => 'application/json' },
      body: {
        jsonrpc: '2.0',
        method: 'eth_call',
        params: [
          { to: safe_address, data: '0xf698da25' },
          'latest'
        ],
        id: 1
      }.to_json
    )

    if response.success? && response['result'] && response['result'] != '0x'
      [response['result'].gsub(/^0x/, '')].pack('H*')
    else
      # Compute it manually if not available
      domain_typehash = Eth::Util.keccak256("EIP712Domain(uint256 chainId,address verifyingContract)")
      chain_id_bytes = [CHAIN_ID].pack('Q>').rjust(32, "\x00")
      address_bytes = [safe_address.gsub(/^0x/, '').downcase].pack('H64')
      Eth::Util.keccak256(domain_typehash + chain_id_bytes + address_bytes)
    end
  end

  # Build calldata for proxy wallet's execute function with specific selector
  def build_proxy_execute_calldata_with_selector(selector, dest_address, value, inner_calldata, func_sig)
    # Normalize destination address (pad to 32 bytes)
    dest_normalized = dest_address.to_s.gsub(/^0x/, '').downcase.rjust(64, '0')

    # Inner calldata (remove 0x prefix if present)
    inner_hex = inner_calldata.to_s.gsub(/^0x/, '')
    inner_bytes_length = inner_hex.length / 2
    length_hex = inner_bytes_length.to_s(16).rjust(64, '0')

    # Pad inner data to 32-byte boundary
    padding_needed = (32 - (inner_bytes_length % 32)) % 32
    inner_hex_padded = inner_hex + ('00' * padding_needed)

    value_hex = value.to_i.to_s(16).rjust(64, '0')

    case func_sig
    when 'execute(address,uint256,bytes)', 'executeCall(address,uint256,bytes)',
         'call(address,uint256,bytes)', 'execTransaction(address,uint256,bytes)'
      # Standard style: dest, value, data (offset)
      data_offset = '0000000000000000000000000000000000000000000000000000000000000060'
      '0x' + selector + dest_normalized + value_hex + data_offset + length_hex + inner_hex_padded

    when 'execute(address,uint256,bytes,uint8)'
      # Gnosis Safe style with operation type: dest, value, data (offset), operation
      data_offset = '0000000000000000000000000000000000000000000000000000000000000080'
      operation = '0000000000000000000000000000000000000000000000000000000000000000' # 0 = Call
      '0x' + selector + dest_normalized + value_hex + data_offset + operation + length_hex + inner_hex_padded

    when 'execute(address,bytes,uint256)'
      # Alternative order: dest, data (offset), value
      data_offset = '0000000000000000000000000000000000000000000000000000000000000040'
      '0x' + selector + dest_normalized + data_offset + value_hex + length_hex + inner_hex_padded

    when 'exec(address,bytes)', 'invoke(address,bytes)'
      # Simple without value: dest, data (offset)
      data_offset = '0000000000000000000000000000000000000000000000000000000000000040'
      '0x' + selector + dest_normalized + data_offset + length_hex + inner_hex_padded

    else
      raise "Unknown function signature: #{func_sig}"
    end
  end

  # Build calldata for CTF contract's redeemPositions function
  # redeemPositions(address collateralToken, bytes32 parentCollectionId, bytes32 conditionId, uint256[] indexSets)
  def build_redeem_calldata(condition_id)
    # Function selector for redeemPositions(address,bytes32,bytes32,uint256[])
    # keccak256("redeemPositions(address,bytes32,bytes32,uint256[])") = 0x01a8...
    function_selector = Eth::Util.keccak256("redeemPositions(address,bytes32,bytes32,uint256[])")[0, 4].unpack1('H*')

    # Normalize condition_id to bytes32 (ensure 0x prefix and 64 hex chars)
    condition_id_normalized = condition_id.to_s.downcase.gsub(/^0x/, '').rjust(64, '0')

    # Parameters:
    # 1. collateralToken: USDCe address (padded to 32 bytes)
    collateral_token = USDC_E_TOKEN.gsub(/^0x/, '').downcase.rjust(64, '0')

    # 2. parentCollectionId: bytes32(0)
    parent_collection_id = '0' * 64

    # 3. conditionId: the condition ID from the position
    condition_id_param = condition_id_normalized

    # 4. indexSets: uint256[] array with [1, 2] to redeem both YES and NO
    # For dynamic arrays, we need: offset to data, length, then elements
    # Offset: 4 params * 32 bytes = 128 = 0x80
    index_sets_offset = '0000000000000000000000000000000000000000000000000000000000000080'
    # Length: 2
    index_sets_length = '0000000000000000000000000000000000000000000000000000000000000002'
    # Elements: 1 and 2
    index_set_1 = '0000000000000000000000000000000000000000000000000000000000000001'
    index_set_2 = '0000000000000000000000000000000000000000000000000000000000000002'

    # Construct full calldata
    calldata = '0x' + function_selector +
      collateral_token +
      parent_collection_id +
      condition_id_param +
      index_sets_offset +
      index_sets_length +
      index_set_1 +
      index_set_2

    calldata
  end

  # Get current nonce for an address
  def get_nonce(address)
    response = HTTParty.post(
      POLYGON_RPC,
      headers: { 'Content-Type' => 'application/json' },
      body: {
        jsonrpc: '2.0',
        method: 'eth_getTransactionCount',
        params: [address, 'pending'],
        id: 1
      }.to_json
    )

    if response.success? && response['result']
      response['result'].to_i(16)
    else
      raise "Failed to get nonce: #{response.body}"
    end
  end

  # Get current gas price from network
  def get_gas_price
    response = HTTParty.post(
      POLYGON_RPC,
      headers: { 'Content-Type' => 'application/json' },
      body: {
        jsonrpc: '2.0',
        method: 'eth_gasPrice',
        params: [],
        id: 1
      }.to_json
    )

    if response.success? && response['result']
      response['result'].to_i(16)
    else
      raise "Failed to get gas price: #{response.body}"
    end
  end

  # Estimate gas for a transaction
  def estimate_gas(tx_params)
    response = HTTParty.post(
      POLYGON_RPC,
      headers: { 'Content-Type' => 'application/json' },
      body: {
        jsonrpc: '2.0',
        method: 'eth_estimateGas',
        params: [tx_params],
        id: 1
      }.to_json
    )

    if response.success? && response['result']
      response['result'].to_i(16)
    else
      error_msg = response['error']&.dig('message') || response.body
      raise "Failed to estimate gas: #{error_msg}"
    end
  end

  # Build and sign a legacy transaction with EIP-155 chain ID
  def build_and_sign_legacy_tx(key, nonce:, gas_price:, gas_limit:, to:, value:, data:, chain_id:)
    # Convert data from hex string to bytes if needed
    data_bytes = if data.is_a?(String) && data.start_with?('0x')
      [data.gsub(/^0x/, '')].pack('H*')
    elsif data.is_a?(String)
      [data].pack('H*')
    else
      data
    end

    # Create the transaction - chain_id is the SECOND parameter, not part of params hash!
    tx = Eth::Tx::Legacy.new({
      nonce: nonce,
      gas_price: gas_price,
      gas_limit: gas_limit,
      to: to,
      value: value,
      data: data_bytes
    }, chain_id)

    # Sign the transaction
    tx.sign(key)

    # Return the hex-encoded signed transaction
    tx.hex
  end

  # Send a signed raw transaction
  def send_raw_transaction(signed_tx_hex)
    # Ensure hex prefix
    signed_tx_hex = "0x#{signed_tx_hex}" unless signed_tx_hex.start_with?('0x')

    response = HTTParty.post(
      POLYGON_RPC,
      headers: { 'Content-Type' => 'application/json' },
      body: {
        jsonrpc: '2.0',
        method: 'eth_sendRawTransaction',
        params: [signed_tx_hex],
        id: 1
      }.to_json
    )

    if response.success? && response['result']
      response['result'] # Returns tx hash
    else
      error_msg = response['error']&.dig('message') || response.body
      raise "Failed to send transaction: #{error_msg}"
    end
  end
end
