class PolymarketAccount < ApplicationRecord
  belongs_to :admin_user
  
  # Encrypt the funder private key (needed for EIP-712 order signing)
  encrypts :encrypted_funder_key
  
  # Signature types for Polymarket orders
  # 0 = EOA (Externally Owned Account - standard Ethereum wallet) - DEPRECATED
  # 1 = POLY_GNOSIS_SAFE (Magic/email authentication - recommended)
  # 2 = POLY_PROXY (Browser wallet like MetaMask/Coinbase)
  SIGNATURE_TYPE_EOA = 0           # Legacy
  SIGNATURE_TYPE_MAGIC = 1         # Magic/email (recommended)
  SIGNATURE_TYPE_PROXY = 2         # Browser wallet
  
  enum status: { pending: 0, active: 1, error: 2 }

  scope :auto_redeem_enabled, -> { where(auto_redeem: true, status: :active) }

  validates :name, :funder_address, :api_key, :api_secret, :api_passphrase, presence: true
  validates :funder_address, format: { with: /\A0x[a-fA-F0-9]{40}\z/ }
  validates :signature_type, inclusion: { in: [0, 1, 2] }
  
  # Check if ready to trade (no approval needed anymore)
  def ready_to_trade?
    active? && api_key.present? && api_secret.present? && api_passphrase.present? && encrypted_funder_key.present?
  end
  
  # Human-readable signature type
  def signature_type_name
    case signature_type
    when SIGNATURE_TYPE_EOA
      "EOA (Legacy)"
    when SIGNATURE_TYPE_MAGIC
      "Magic/Email"
    when SIGNATURE_TYPE_PROXY
      "Browser Wallet"
    else
      "Unknown (#{signature_type})"
    end
  end
  
  # Get decrypted funder key for order signing
  def funder_key
    return nil if encrypted_funder_key.blank?
    ::Eth::Key.new(priv: encrypted_funder_key)
  end
  
  # Console helper: Get CLOB client instance
  def client
    @client ||= PolymarketClobClient.new(account: self)
  end
  
  # Console helper: Test connection and return status
  def test_connection
    return { success: false, error: 'Account not ready to trade' } unless ready_to_trade?
    
    begin
      balances = client.get_balances
      if balances
        update(last_connected_at: Time.current)
        { success: true, balances: balances, message: "✅ Connected! USDC: $#{balances['USDC']}" }
      else
        { success: false, error: 'No response from API - check logs for details' }
      end
    rescue => e
      { success: false, error: e.message, backtrace: e.backtrace.first(5) }
    end
  end
  
  # Console helper: Get current balance
  def balance
    return nil unless ready_to_trade?
    
    begin
      balances = client.get_balances
      balances&.dig('USDC')
    rescue => e
      Rails.logger.error("Failed to get balance: #{e.message}")
      nil
    end
  end
  
  # Get on-chain USDC balance (fallback method)
  def onchain_usdc_balance
    check_erc20_balance('0x2791Bca1f2de4661ED88A30C99A7a9449Aa84174') # USDC.e (Polymarket uses this)
  end
  
  # Check both USDC tokens
  def check_all_usdc_balances
    {
      'USDC.e (Bridged - Polymarket)' => check_erc20_balance('0x2791Bca1f2de4661ED88A30C99A7a9449Aa84174'),
      'USDC (Native)' => check_erc20_balance('0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359'),
      'MATIC' => check_matic_balance
    }
  end
  
  # Helper: Look up a market and see token IDs
  def lookup_market(slug)
    client.get_market_info(slug)
  end
  
  # Refresh API credentials (call this if you get 401 errors)
  def refresh_credentials!
    client.refresh_api_credentials!
  end

  # The signer address (derived from private key) — this is the address that
  # sends transactions and pays gas, NOT the proxy wallet (funder_address)
  def signer_address
    return nil unless funder_key
    funder_key.address.to_s
  end

  # POL (native Polygon token) balance on the SIGNER address — needed for gas fees.
  # The signer (not the proxy wallet) pays gas when calling the Proxy Wallet Factory.
  def pol_balance
    addr = signer_address
    return 0.0 unless addr
    check_native_balance(addr)
  end

  # Check if the signer wallet has enough POL for gas fees
  # Batch redemptions can cost ~0.5 POL at high gas prices
  def has_gas_funds?
    pol_balance >= 0.5
  end

  private
  
  def check_erc20_balance(token_address)
    polygon_rpc = 'https://polygon-mainnet.g.alchemy.com/v2/WmL2QdgHyYncDfo6_gyrh'
    
    # ERC20 balanceOf(address owner) function
    function_selector = '0x70a08231'
    padded_address = funder_address.gsub(/^0x/, '').downcase.rjust(64, '0')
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
      balance = balance_raw / 1_000_000.0
      balance.round(6)
    else
      Rails.logger.error("Failed to check balance for #{token_address}: #{response.body}")
      0.0
    end
  rescue => e
    Rails.logger.error("Error checking balance: #{e.message}")
    0.0
  end
  
  def check_matic_balance
    check_native_balance(funder_address)
  end

  def check_native_balance(address)
    polygon_rpc = 'https://polygon-mainnet.g.alchemy.com/v2/WmL2QdgHyYncDfo6_gyrh'

    response = HTTParty.post(
      polygon_rpc,
      headers: { 'Content-Type' => 'application/json' },
      body: {
        jsonrpc: '2.0',
        method: 'eth_getBalance',
        params: [address, 'latest'],
        id: 1
      }.to_json
    )

    if response.success? && response['result']
      balance_raw = response['result'].to_i(16)
      balance = balance_raw / 1e18
      balance.round(6)
    else
      0.0
    end
  rescue
    0.0
  end
end

