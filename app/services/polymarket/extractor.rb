class Polymarket::Extractor
  EXCHANGE = "0x4bfb41d5b3570defd03c39a9a4d8de6bd8b8982e".downcase
  CTF_CONTRACT = "0x4d97dcd97ec945f40cf65f87097ace5ea0476045".downcase

  attr_reader :api_log

  def initialize(api_log)
    @api_log = api_log
  end

  def extract_trade_data!
    # This can be extracted directly from the api_log.content
    content = parse_content(api_log.content)
    return nil unless content

    activities = content.dig("event", "activity") || []
    return nil if activities.empty?

    # Skip if no meaningful Polymarket activity
    return nil unless has_polymarket_activity?(activities)

    tx_hash = activities.first["hash"]
    return nil unless tx_hash

    log_debug("Extracting trade data from tx: #{tx_hash}")

    # Find ALL USDC transfers (aggregate multiple transfers in same transaction)
    usdc_transfers = activities.select { |a| a["asset"] == "USDCE" && a["category"] == "token" }
    
    # Find ALL ERC1155 token transfers (aggregate multiple transfers in same transaction)
    token_transfers = activities.select { |a| a["category"] == "erc1155" }
    
    return nil if usdc_transfers.empty? && token_transfers.empty?

    # Get the user address (exclude exchange and CTF contracts)
    user_address = activities.find { |a| 
      a["fromAddress"] && 
      a["fromAddress"].downcase != EXCHANGE && 
      a["fromAddress"].downcase != CTF_CONTRACT 
    }&.fetch("fromAddress") || activities.first["fromAddress"]

    data = {
      transaction_hash: tx_hash,
      block_number: activities.first["blockNum"],
      user: user_address,
      proxy_wallet: user_address,
      timestamp: nil,  # Not available in blockchain data
      type: "TRADE"    # Default type
    }

    shares = nil
    
    # Aggregate all USDC transfers
    if usdc_transfers.any?
      data[:amount_usdc] = usdc_transfers.sum { |t| t["value"].to_f }
      
      # Determine side: BUY if user sends USDC, SELL if user receives USDC
      # Use first transfer to determine direction (all should be same direction in a single trade)
      first_usdc = usdc_transfers.first
      data[:side] = first_usdc["fromAddress"].downcase == user_address.downcase ? "BUY" : "SELL"
      data[:usdc_from] = first_usdc["fromAddress"]
      data[:usdc_to] = first_usdc["toAddress"]
      
      log_debug("Aggregated #{usdc_transfers.count} USDC transfers: total = #{data[:amount_usdc]}")
    end

    # Aggregate all ERC1155 token transfers 
    if token_transfers.any?
      # Aggregate shares from all transfers
      total_shares_raw = 0
      token_transfers.each do |t|
        # Sum ALL metadata items in the array, not just the first one
        (t["erc1155Metadata"] || []).each do |metadata|
          if metadata && metadata["value"]
            shares_raw = metadata["value"].to_i(16)
            total_shares_raw += shares_raw
          end
        end
      end
      
      shares = total_shares_raw / 1_000_000.0
      
      # Use first transfer for metadata 
      first_token = token_transfers.first
      metadata = first_token.dig("erc1155Metadata", 0)
      if metadata
        token_id_raw = metadata["tokenId"]
        data[:token_id] = token_id_raw
        data[:asset] = token_id_raw
        data[:condition_id] = token_id_raw
        # Store aggregated hex value (convert back for reference)
        data[:token_amount_hex] = "0x#{total_shares_raw.to_s(16)}"
        
        # Convert token_id to integer for CLOB (matches build_order logic in PolymarketClobClient)
        # CLOB API expects integer token IDs, not hex strings
        data[:clob_token_id] = if token_id_raw.to_s.start_with?('0x')
          token_id_raw.to_s.gsub(/^0x/, '').to_i(16)
        else
          token_id_raw.to_i
        end
        
        data[:shares] = shares
        data[:size] = shares
        
        data[:token_from] = first_token["fromAddress"]
        data[:token_to] = first_token["toAddress"]
        
        log_debug("Aggregated #{token_transfers.count} ERC1155 transfers: total = #{shares} shares")
      end
    end

    # Calculate price: price = total_amount_usdc / total_shares
    if data[:amount_usdc] && shares && shares > 0
      data[:price] = (data[:amount_usdc] / shares).round(10)
    end

    # Note: market_title, outcome, slug, etc. require API calls
    # This method only extracts what's available in the webhook
    log_debug("✓ Extracted basic trade data: #{data[:side]} #{data[:shares]} shares at $#{data[:price]}")
    
    data
  end

  def parse_content(content)
    case content
    when String then JSON.parse(content)
    when Hash then content
    else nil
    end
  rescue JSON::ParserError
    nil
  end

  def log_debug(message)
    Rails.logger.debug(message)
  end

  def has_polymarket_activity?(activities)
    # Must have at least one of:
    # 1. USDC token transfer
    # 2. ERC1155 token transfer
    # 3. Interaction with Polymarket contracts (non-internal)
    activities.any? do |activity|
      is_usdc = activity["asset"] == "USDCE" && activity["category"] == "token"
      is_erc1155 = activity["category"] == "erc1155"
      touches_polymarket = [
        activity["toAddress"],
        activity["fromAddress"],
        activity.dig("rawContract", "address")
      ].compact.map(&:downcase).any? { |addr| addr == EXCHANGE || addr == CTF_CONTRACT }
      
      # Only count as meaningful if it's a token transfer or touches exchange/CTF
      (is_usdc || is_erc1155) || (touches_polymarket && activity["category"] != "internal")
    end
  end
end