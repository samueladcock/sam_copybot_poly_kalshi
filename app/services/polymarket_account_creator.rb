class PolymarketAccountCreator
  CHAIN_ID = 137 # Polygon mainnet
  CLOB_URL = 'https://clob.polymarket.com'
  
  # Create a Polymarket account with API credentials
  # 
  # @param signature_type [Integer] 1=Magic/email (default), 2=Browser wallet, 0=EOA (legacy)
  def self.create(admin_user:, name:, username:, funder_address:, signer_address:, signature_type: PolymarketAccount::SIGNATURE_TYPE_MAGIC)
    # Authenticate with Polymarket to get API credentials
    signer_key = ::Eth::Key.new
    api_creds = create_api_key(signer_key)
    
    # Create account
    account = PolymarketAccount.find_or_initialize_by(
      admin_user: admin_user,
      funder_address: funder_address
    )

    account.update!(
      name: name,
      username: username,
      signer_address: signer_key.address.to_s,
      encrypted_signer_key: signer_key.private_hex,
      api_key: api_creds['apiKey'],
      api_secret: api_creds['secret'],
      api_passphrase: api_creds['passphrase'],
      signature_type: signature_type,
      status: :pending  # Needs approval
    )

    account
  rescue => e
    Rails.logger.error("Failed to create account: #{e.message}")
    Rails.logger.error(e.backtrace.join("\n"))
    raise e
  end

  def self.create_or_derive_api_key(funder_key:)
    begin
      create_api_key(funder_key)
    rescue => e
      derive_api_key(funder_key)
    end
  end
  
  private

  def self.create_api_key(funder_key)
    headers = get_l1_headers(funder_key)
    # Call the API with headers (not body)
    response = HTTParty.post(
      "#{CLOB_URL}/auth/api-key",
      headers: headers
    )
    raise "Failed to create API key: #{response.parsed_response}" unless response.success?
    response.parsed_response
  end

  def self.derive_api_key(funder_key)
    headers = get_l1_headers(funder_key)
    puts "headers: #{headers}"
    # Call the API with headers (not body)
    response = HTTParty.get(
      "#{CLOB_URL}/auth/derive-api-key",
      headers: headers
    )

    raise "Failed to derive API key: #{response.parsed_response}" unless response.success?
    response.parsed_response
  end
  
  def self.get_l1_headers(funder_key)
    # Generate timestamp - Unix timestamp in seconds (matching TypeScript implementation)
    timestamp = Time.now.to_i.to_s
    nonce = 0
    address = funder_key.address.to_s.downcase
    
    # Build EIP-712 structured data per Polymarket docs
    domain = {
      name: 'ClobAuthDomain',
      version: '1',
      chainId: CHAIN_ID
    }
    
    # The message structure from Polymarket docs
    message = {
      address: address,
      timestamp: timestamp,
      nonce: nonce,
      message: "This message attests that I control the given wallet"
    }
    
    # Sign with EIP-712
    signature = sign_eip712_auth(funder_key, domain, message)
    
    # Ensure signature has 0x prefix
    signature = "0x#{signature}" unless signature.start_with?('0x')

    {
      'POLY_ADDRESS' => address,
      'POLY_SIGNATURE' => signature,
      'POLY_TIMESTAMP' => timestamp,
      'POLY_NONCE' => nonce.to_s
    }
  end
  
  def self.sign_eip712_auth(funder_key, domain, message)
    # EIP-712 type definitions per Polymarket docs
    # NOTE: eth.rb gem expects symbol keys!
    typed_data = {
      types: {
        EIP712Domain: [
          { name: "name", type: "string" },
          { name: "version", type: "string" },
          { name: "chainId", type: "uint256" }
        ],
        ClobAuth: [
          { name: "address", type: "address" },
          { name: "timestamp", type: "string" },
          { name: "nonce", type: "uint256" },
          { name: "message", type: "string" }
        ]
      },
      primaryType: "ClobAuth",
      domain: {
        name: domain[:name],
        version: domain[:version],
        chainId: domain[:chainId]
      },
      message: {
        address: message[:address],
        timestamp: message[:timestamp],
        nonce: message[:nonce],
        message: message[:message]
      }
    }
    
    # Sign the typed data without chain_id to get standard 65-byte signature
    sig = funder_key.sign_typed_data(typed_data)
    
    # Debug the signature
    Rails.logger.info("Generated signature: #{sig}")
    Rails.logger.info("Signature class: #{sig.class}")
    Rails.logger.info("Signature length: #{sig.length}")
    
    sig
  end
end
