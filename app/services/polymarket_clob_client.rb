# PolymarketClobClient - Ruby implementation of py-clob-client
#
# Matches Python's place_live_limit_order from main.py:
# - Uses separate signer (private key) and funder (proxy wallet) addresses
# - Validates order parameters (price 0.01-0.99, size > 0, notional >= $1)
# - Builds EIP-712 typed data structure for order signing
# - Signs with signer key, but uses funder address as maker (who pays/receives)
#
# Key differences from Python:
# - Python uses py-clob-client library (handles signing internally)
# - Ruby does manual EIP-712 signing with eth.rb gem
# - Both support signature_type (1=Magic/email, 2=browser wallet like MetaMask)
#
# Order flow:
# 1. build_order() - creates order struct with maker=funder, signer=signer
# 2. sign_order_eip712() - signs with signer's private key
# 3. submit_order() - POSTs to /order endpoint with L2 auth headers
#
class PolymarketClobClient
  include HTTParty

  CLOB_URL = 'https://clob.polymarket.com'
  base_uri CLOB_URL
  CHAIN_ID = 137 # Polygon mainnet
  EXCHANGE_CONTRACT = '0x4bFb41d5B3570DeFd03C39a9A4D8dE6Bd8B8982E'
  
  def initialize(account:)
    @account = account
    raise 'Account not ready to trade' unless account.ready_to_trade?
    @api_creds = nil  # Will be lazily loaded
  end
  
  # Test connection using /health endpoint (no auth required)
  def test_connection
    response = authenticated_get('/data/orders')
    response.success?
  rescue => e
    Rails.logger.error("PolymarketClobClient test_connection failed: #{e.message}")
    false
  end

  # Get account balances (from on-chain, not CLOB API)
  # Note: Checks FUNDER wallet balance (where the money is), not signer
  def get_balances
    Rails.logger.info("=== Fetching On-Chain Balance ===")
    Rails.logger.info("Checking FUNDER wallet: #{@account.funder_address}")
    Rails.logger.info("(Signer wallet: #{@account.signer_address})")
    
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
    polygon_rpc = 'https://polygon-rpc.com/'
    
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
  
  # Get orders
  def get_orders(market: nil, status: nil)
    query = {}
    query[:market] = market if market
    query[:status] = status if status
    
    path = '/orders'
    path += "?#{URI.encode_www_form(query)}" if query.any?
    
    response = authenticated_get(path)
    parse_response(response)
  end
  
  # Get specific order
  def get_order(order_id)
    response = authenticated_get("/orders/#{order_id}")
    parse_response(response)
  end
  
  # Generic bet placement (matches Python's place_live_limit_order)
  def place_bet(token_id:, side:, price:, size:)
    # Validate inputs (like Python's validators)
    raise ArgumentError, "side must be BUY or SELL" unless ['BUY', 'SELL'].include?(side.to_s.upcase)
    raise ArgumentError, "price must be between 0.01 and 0.99" unless (0.01..0.99).cover?(price.to_f)
    raise ArgumentError, "size must be > 0" unless size.to_f > 0
    
    # Validate minimum notional ($1) - matches Python's guard
    normalized_price = price.to_f.round(2)
    notional = (side.upcase == 'BUY' ? normalized_price : (1.0 - normalized_price)) * size.to_f
    if notional < 1.0
      raise ArgumentError, "Order notional $#{notional.round(2)} is below $1 minimum"
    end
    
    Rails.logger.info("=== Placing Bet ===")
    Rails.logger.info("Notional value: $#{notional.round(2)}")
    
    order = build_order(
      token_id: token_id,
      side: side,
      price: price,
      size: size
    )
    
    signed_order = sign_order_eip712(order)
    submit_order(signed_order)
  end
  
  # Copy existing PolymarketTrade
  def copy_trade(polymarket_trade)
    place_bet(
      token_id: polymarket_trade.token_id,
      side: polymarket_trade.side,
      price: polymarket_trade.price.to_f,
      size: polymarket_trade.size.to_f
    )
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
    
    Rails.logger.info("GET #{uri}")
    Rails.logger.info("Headers: #{headers.keys.join(', ')}")
    
    response = self.class.get(uri.to_s, headers: headers)
    
    Rails.logger.info("GET Response: #{response.code}")
    Rails.logger.info("GET Body preview: #{response.body[0..200]}")
    
    response
  end
  
  def authenticated_post(path, body)
    headers = create_l2_headers('POST', path, body)
    headers['Content-Type'] = 'application/json'
    
    Rails.logger.info("POST Headers: #{headers.keys.join(', ')}")
    
    # Use relative path since we have base_uri set
    self.class.post(path, headers: headers, body: body)
  end
  
  def build_order(token_id:, side:, price:, size:)
    # Convert token_id to integer (it comes as a decimal string or hex)
    token_id_int = if token_id.to_s.start_with?('0x')
      token_id.to_s.gsub(/^0x/, '').to_i(16)
    else
      token_id.to_i
    end
    
    # Normalize price to 0-1 range with 2 decimal precision (like Python's _normalize_price)
    # Polymarket uses 0.01 tick size (1 cent probability)
    normalized_price = price.to_f.round(2)
    
    # Convert amounts (USDC has 6 decimals, shares have 6 decimals)
    # Formula matches py-clob-client logic:
    # BUY:  spend (size * price) USDC to get size shares
    # SELL: give size shares to get (size * price) USDC
    if side.upcase == 'BUY'
      # Buying: maker gives USDC (size * price), taker gives shares (size)
      maker_amount = (size * normalized_price * 10**6).to_i
      taker_amount = (size * 10**6).to_i
    else
      # Selling: maker gives shares (size), taker gives USDC (size * price)
      maker_amount = (size * 10**6).to_i
      taker_amount = (size * normalized_price * 10**6).to_i
    end
    
    Rails.logger.info("=== Building Order ===")
    Rails.logger.info("Token ID: #{token_id_int}")
    Rails.logger.info("Side: #{side.upcase} (#{side.upcase == 'BUY' ? 0 : 1})")
    Rails.logger.info("Price: #{normalized_price} (raw: #{price})")
    Rails.logger.info("Size: #{size} shares")
    Rails.logger.info("Maker amount: #{maker_amount} (#{maker_amount / 1e6} USDC)")
    Rails.logger.info("Taker amount: #{taker_amount} (#{taker_amount / 1e6} shares)")
    Rails.logger.info("Maker (funder): #{@account.funder_address}")
    Rails.logger.info("Signer: #{@account.signer_address}")
    
    {
      salt: SecureRandom.random_number(2**256),
      maker: @account.funder_address,
      signer: @account.signer_address,
      taker: '0x0000000000000000000000000000000000000000',
      tokenId: token_id_int,
      makerAmount: maker_amount,
      takerAmount: taker_amount,
      expiration: (Time.now + 30.days).to_i,
      nonce: 0,
      feeRateBps: 0,
      side: side.upcase == 'BUY' ? 0 : 1,
      signatureType: @account.signature_type
    }
  end
  
  def sign_order_eip712(order)
    domain = {
      name: 'Polymarket CTF Exchange',
      version: '1',
      chainId: CHAIN_ID,
      verifyingContract: EXCHANGE_CONTRACT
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
    
    signer_key = @account.signer_key
    signature = signer_key.sign_typed_data(typed_data)
    
    # Ensure signature has 0x prefix and is properly formatted
    signature = "0x#{signature}" unless signature.start_with?('0x')
    
    order.merge(signature: signature)
  end
  
  def submit_order(signed_order)
    creds = get_or_refresh_api_creds
    path = '/order'
    body = {
      order: signed_order,
      owner: creds['apiKey'] || @account.signer_address,
      orderType: 'FOK' # Fill or Kill
    }.to_json
    
    Rails.logger.info("=== Submitting Order ===")
    Rails.logger.info("URL: #{CLOB_URL}#{path}")
    Rails.logger.info("Signed order keys: #{signed_order.keys}")
    
    response = authenticated_post(path, body)
    
    Rails.logger.info("Response code: #{response.code}")
    Rails.logger.info("Response body: #{response.body[0..500]}") # First 500 chars
    
    unless response.success?
      raise "Order submission failed: #{response.code} - #{response.body}"
    end
    
    JSON.parse(response.body)
  end
  
  def create_l2_headers(method, path, body = '')
    # CRITICAL: Python uses seconds timestamp (not milliseconds!)
    timestamp = Time.now.to_i.to_s
    
    # Get or refresh API credentials (matches py-clob-client's create_or_derive_api_creds)
    creds = get_or_refresh_api_creds
    
    # Create the signature payload (exactly matching Python)
    message = timestamp + method + path
    # Add body if present (Python adds body only if truthy)
    message += body if body && !body.empty?
    
    # CRITICAL: Must use urlsafe base64 (matching Python's urlsafe_b64decode/encode)
    # Python: base64_secret = base64.urlsafe_b64decode(secret)
    # Note: urlsafe_decode64 handles missing padding automatically
    begin
      decoded_secret = Base64.urlsafe_decode64(creds['secret'])
    rescue ArgumentError
      # If urlsafe fails, try adding padding
      secret_with_padding = creds['secret']
      secret_with_padding += '=' * (4 - secret_with_padding.length % 4) if secret_with_padding.length % 4 != 0
      decoded_secret = Base64.urlsafe_decode64(secret_with_padding)
    end
    
    # Create HMAC signature
    hmac_digest = OpenSSL::HMAC.digest('sha256', decoded_secret, message)
    
    # Python: base64.urlsafe_b64encode(h.digest()).decode("utf-8")
    # Python's urlsafe_b64encode includes padding by default
    signature = Base64.urlsafe_encode64(hmac_digest).chomp
    
    Rails.logger.debug("=== L2 Headers Debug ===")
    Rails.logger.debug("Timestamp: #{timestamp}")
    Rails.logger.debug("Method: #{method}")
    Rails.logger.debug("Path: #{path}")
    Rails.logger.debug("Body: #{body[0..100]}") if body && !body.empty?
    Rails.logger.debug("Message: #{message[0..200]}")
    Rails.logger.debug("API Key: #{creds['apiKey']}")
    Rails.logger.debug("Secret length: #{creds['secret'].length}")
    Rails.logger.debug("Decoded secret length: #{decoded_secret.length}")
    Rails.logger.debug("Signature: #{signature}")
    
    {
      'POLY_ADDRESS' => @account.signer_address,
      'POLY_SIGNATURE' => signature,
      'POLY_TIMESTAMP' => timestamp,
      'POLY_API_KEY' => creds['apiKey'],
      'POLY_PASSPHRASE' => creds['passphrase']
    }
  end
  
  # Get or refresh API credentials (like py-clob-client's set_api_creds)
  def get_or_refresh_api_creds
    return @api_creds if @api_creds
    
    Rails.logger.info("Deriving fresh API credentials for account #{@account.id}")
    @api_creds = PolymarketAccountCreator.create_or_derive_api_key(signer_key: @account.signer_key)
    
    Rails.logger.info("✅ API credentials derived successfully")
    Rails.logger.info("API Key: #{@api_creds['apiKey']}")
    
    @api_creds
  rescue => e
    Rails.logger.error("Failed to derive API credentials: #{e.message}")
    raise "Cannot authenticate with Polymarket CLOB: #{e.message}"
  end
  
  def parse_response(response)
    return nil unless response.success?
    JSON.parse(response.body)
  rescue JSON::ParserError => e
    Rails.logger.error("Failed to parse response: #{e.message}")
    nil
  end
end

