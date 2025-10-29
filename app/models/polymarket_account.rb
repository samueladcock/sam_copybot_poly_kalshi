class PolymarketAccount < ApplicationRecord
  belongs_to :admin_user
  
  # Encrypt the signer private key
  encrypts :encrypted_signer_key
  
  enum status: { pending: 0, active: 1, error: 2 }
  
  validates :name, :signer_address, :funder_address, presence: true
  validates :signer_address, uniqueness: true
  validates :funder_address, format: { with: /\A0x[a-fA-F0-9]{40}\z/ }

  after_create :get_api_credentials!
  
  # Check if ready to trade
  def ready_to_trade?
    approval_completed? && api_key.present? && active?
  end
  
  # Get decrypted signer key
  def signer_key
    if encrypted_signer_key.blank?
      create_new_signer_key!
    else
      ::Eth::Key.new(priv: encrypted_signer_key)
    end
  end

  def create_new_signer_key!
    new_address = ::Eth::Key.new
    update(signer_address: new_address.address.to_s, encrypted_signer_key: new_address.private_hex)
    new_address
  end

  def get_api_credentials!
    @creds ||= PolymarketAccountCreator.create_or_derive_api_key(signer_key: signer_key)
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
  
  private
  
  def check_erc20_balance(token_address)
    polygon_rpc = 'https://polygon-rpc.com/'
    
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
    polygon_rpc = 'https://polygon-rpc.com/'
    
    response = HTTParty.post(
      polygon_rpc,
      headers: { 'Content-Type' => 'application/json' },
      body: {
        jsonrpc: '2.0',
        method: 'eth_getBalance',
        params: [funder_address, 'latest'],
        id: 1
      }.to_json
    )
    
    if response.success? && response['result']
      balance_raw = response['result'].to_i(16)
      balance = balance_raw / 1e18 # MATIC has 18 decimals
      balance.round(6)
    else
      0.0
    end
  rescue
    0.0
  end
end

