class PolymarketEnricher
  EXCHANGE = "0x4bfb41d5b3570defd03c39a9a4d8de6bd8b8982e".downcase
  CTF_CONTRACT = "0x4d97dcd97ec945f40cf65f87097ace5ea0476045".downcase

  def initialize(client: nil, debug: false)
    @client = client || PolymarketClient.new(debug: debug)
    @debug = debug
  end

  def enrich_log(api_log)
    content = parse_content(api_log.content)
    return nil unless content

    activities = content.dig("event", "activity") || []
    return nil if activities.empty?

    # Skip if no meaningful Polymarket activity
    return nil unless has_polymarket_activity?(activities)

    tx_hash = activities.first["hash"]
    return nil unless tx_hash

    log_debug("Processing tx: #{tx_hash}")

    addresses = extract_addresses(activities)
    matches = fetch_matches(addresses, tx_hash, nil, nil)
    is_polymarket = true  # Already validated above

    trade_data = format_trade_data(matches, activities, tx_hash)
    
    # CRITICAL: If we couldn't get valid trade data with market info, return nil
    if trade_data.nil? || (trade_data.is_a?(Array) && trade_data.empty?)
      log_debug("⚠️  CRITICAL: No valid trade data - skipping")
      return nil
    end

    {
      tx_hash: tx_hash,
      addresses: addresses,
      matches: matches,
      is_polymarket: is_polymarket,
      activities: activities,
      trade_data: trade_data,
      reason: determine_reason(activities, matches, is_polymarket)
    }
  end
  
  def enrich_and_save(api_log, force_update: false)
    enriched_data = enrich_log(api_log)
    return nil unless enriched_data
    
    # Check if we already have a trade for this transaction
    existing_trade = ::PolymarketTrade.find_by(transaction_hash: enriched_data[:tx_hash])
    if existing_trade
      if force_update
        log_debug("Updating existing trade ##{existing_trade.id} for #{enriched_data[:tx_hash]}")
        return update_existing_trade(existing_trade, enriched_data, api_log)
      else
        log_debug("Trade already exists for #{enriched_data[:tx_hash]}")
        return existing_trade
      end
    end
    
    # Create the trade record
    trade = ::PolymarketTrade.create_from_enriched_data(enriched_data, api_request_log: api_log)
    
    if trade
      log_debug("Created PolymarketTrade ##{trade.id}")
    else
      log_debug("Failed to create PolymarketTrade")
    end
    
    trade
  rescue => e
    log_debug("Error saving enriched data: #{e.message}")
    Rails.logger.error("PolymarketEnricher error: #{e.message}\n#{e.backtrace.join("\n")}")
    nil
  end
  
  def update_existing_trade(trade, enriched_data, api_log)
    trade_data = enriched_data[:trade_data]&.first
    return trade unless trade_data
    
    # For API matches, we already have all critical data
    # For blockchain-parsed trades, we need to validate
    has_api_match = enriched_data[:matches]&.any?
    
    log_debug("Updating trade ##{trade.id} - Has API match: #{has_api_match}")
    
    # Use trade_data directly - it already has all critical fields
    market_title = trade_data[:market]
    outcome = trade_data[:outcome]
    
    # Validate critical copybot fields are present
    unless market_title.present? && outcome.present?
      log_debug("⚠️  CRITICAL: Cannot update trade without valid market title and outcome")
      log_debug("Market: #{market_title.inspect}, Outcome: #{outcome.inspect}")
      Rails.logger.error("Cannot update trade ##{trade.id}: Missing market or outcome in trade_data")
      return trade  # Return unchanged trade rather than saving bad data
    end
    
    # OPTIONAL: Try to fetch additional metadata (game times, category)
    # This is optional and won't fail the trade if it doesn't work
    if trade_data[:slug] || trade_data[:condition_id]
      log_debug("Attempting to fetch optional fresh market data")
      begin
        fresh_market_data = fetch_full_market_data(trade_data[:slug], trade_data[:condition_id])
        if fresh_market_data
          log_debug("✓ Got fresh metadata")
          # Use fresh data for optional fields if available
          trade_data[:game_start_time] ||= fresh_market_data[:game_start_time]
          trade_data[:end_date_iso] ||= fresh_market_data[:end_date_iso]
          trade_data[:category] ||= fresh_market_data[:category]
          trade_data[:description] ||= fresh_market_data[:description]
        else
          log_debug("⚠️  Fresh metadata not available - using trade_data as-is")
        end
      rescue => e
        log_debug("⚠️  Fresh metadata fetch failed: #{e.message} - using trade_data as-is")
      end
    end
    
    log_debug("Final market data - Title: #{market_title}, Outcome: #{outcome}, Slug: #{trade_data[:slug]}")
    
    # Parse datetime fields if they're strings
    event_start = parse_datetime_field(trade_data[:event_start_time] || trade_data[:game_start_time])
    event_end = parse_datetime_field(trade_data[:event_end_time] || trade_data[:end_date_iso])
    
    # Update the trade with data (using trade_data which has all critical fields)
    trade.update!(
      # Market information (critical - from trade_data)
      market_title: market_title,
      outcome: outcome,
      slug: trade_data[:slug],
      event_slug: trade_data[:event_slug],
      outcome_index: trade_data[:outcome_index],
      
      # Trade details (critical - from trade_data)
      trade_type: trade_data[:type],
      side: trade_data[:side],
      amount_usdc: trade_data[:amount_usdc],
      price: trade_data[:price],
      size: trade_data[:size],
      timestamp: trade_data[:timestamp],
      
      # Token/Asset details
      condition_id: trade_data[:condition_id],
      asset: trade_data[:asset],
      token_id: trade_data[:token_id],
      token_amount_hex: trade_data[:token_amount_hex],
      shares: trade_data[:shares] || trade_data[:size],  # Use size as fallback
      
      # User information
      user_address: trade_data[:user],
      proxy_wallet: trade_data[:proxy_wallet] || trade_data[:user],
      
      # Event/Game metadata (optional - may be nil)
      event_title: trade_data[:event_title],
      event_start_time: event_start,
      event_end_time: event_end,
      game_id: trade_data[:game_id],
      
      # Additional metadata (optional - may be nil)
      icon_url: trade_data[:icon],
      category: trade_data[:category],
      description: trade_data[:description],
      raw_data: trade_data,
      
      # Update timing
      enriched_at: Time.current
    )
    
    log_debug("✓ Updated PolymarketTrade ##{trade.id}: #{market_title}")
    trade
  rescue => e
    log_debug("Error updating trade: #{e.message}")
    Rails.logger.error("Error updating trade ##{trade.id}: #{e.message}")
    trade
  end
  

  private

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

  def format_trade_data(matches, activities, tx_hash)
    if matches.any?
      format_from_api_matches(matches, activities)
    else
      format_from_activities(activities, tx_hash)
    end
  end

  def format_from_api_matches(matches, activities)
    matches.map do |match|
      data = {
        type: match["type"],                      # TRADE, SPLIT, MERGE, REDEEM
        market: match["title"],                   # Market title
        outcome: match["outcome"],                # Outcome name (e.g., "Yes", "No")
        side: match["side"],                      # BUY or SELL
        price: match["price"],                    # Price (0-1)
        size: match["size"],                      # Size in tokens
        shares: match["size"],                    # Add shares field (same as size for API matches)
        amount_usdc: match["usdcSize"],           # Amount in USDC
        timestamp: match["timestamp"],            # Unix timestamp
        transaction_hash: match["transactionHash"],
        user: match["proxyWallet"],               # Proxy wallet address
        proxy_wallet: match["proxyWallet"],
        condition_id: match["conditionId"],       # Token condition ID
        slug: match["slug"],                      # Market slug
        event_slug: match["eventSlug"],
        outcome_index: match["outcomeIndex"],     # 0 or 1 for binary markets
        asset: match["asset"],                    # May be token id (not guaranteed)
        icon: match["icon"],                      # Market icon URL
        maker_or_taker: determine_maker_or_taker(activities, match["proxyWallet"])
      }

      # Ensure token_id is populated
      # Priority: explicit tokenId from API → asset if it looks like token id → derive from slug + outcome_index
      token_id = match["tokenId"] || match["token_id"]
      token_id ||= data[:asset] if data[:asset].to_s.length > 40 # heuristic: long hex/id strings

      if token_id.nil? && match["slug"].present? && match["outcomeIndex"].is_a?(Integer)
        begin
          market_resp = @client.market_with_events(match["slug"]) || @client.market_by_slug(match["slug"]) rescue nil
          market_resp = market_resp.first if market_resp.is_a?(Array)
          if market_resp
            clob_token_ids = market_resp["clobTokenIds"]
            clob_token_ids = JSON.parse(clob_token_ids) if clob_token_ids.is_a?(String)
            if clob_token_ids.is_a?(Array) && clob_token_ids[match["outcomeIndex"]]
              token_id = clob_token_ids[match["outcomeIndex"]]
            end
          end
        rescue => e
          log_debug("Failed to derive token_id from slug #{match['slug']}: #{e.message}")
        end
      end

      data[:token_id] = token_id if token_id.present?
      
      # OPTIONAL: Try to fetch additional market metadata (game times, category, description)
      # If this fails, we still have all critical copybot data above
      if match["slug"]
        log_debug("Attempting to fetch optional metadata for slug: #{match['slug']}")
        begin
          # For API matches, we don't need strict validation - just fetch the market
        market = @client.market_with_events(match["slug"])
          if market
            market = market.is_a?(Array) ? market.first : market
            
            # Extract event data using event_slug
            event_extracted = nil
            if match["eventSlug"]
              event_extracted = extract_event_data(market, match["eventSlug"])
              
              if event_extracted
                log_debug("✓ Extracted event data: #{event_extracted[:event_title]}")
                data.merge!(event_extracted.except(:raw_event_data))
              else
                log_debug("⚠️  Could not extract event data")
              end
            end
            
            # Add other market metadata
            data[:game_start_time] = parse_game_start_time(market)
            data[:end_date_iso] = market["end_date_iso"] || market["endDate"] || market["end_date"]
            data[:category] = extract_category(market)
            data[:description] = market["description"]
            
            # Build complete raw_json
            data[:raw_json] = {
              trade: match,                              # Original trade from API
              market: market,                            # Full market response
              event: event_extracted&.dig(:raw_event_data)   # Matched event
            }
            
            log_debug("✓ Successfully built raw_json with event data")
          else
            log_debug("⚠️  Could not fetch market - continuing with API match data")
          end
        rescue => e
          log_debug("⚠️  Optional metadata fetch failed: #{e.message} - continuing with API match data")
        end
      end

      # If token_id still missing but we have market_response in raw_json, try again
      if data[:token_id].blank? && data.dig(:raw_json, :market)
        begin
          market = data.dig(:raw_json, :market)
          clob_token_ids = market["clobTokenIds"]
          clob_token_ids = JSON.parse(clob_token_ids) if clob_token_ids.is_a?(String)
          if clob_token_ids.is_a?(Array) && data[:outcome_index].is_a?(Integer)
            derived = clob_token_ids[data[:outcome_index]]
            data[:token_id] = derived if derived.present?
          end
        rescue => e
          log_debug("Failed late-derive token_id from market raw_json: #{e.message}")
        end
      end
      
      data
    end
  end

  def format_from_activities(activities, tx_hash)
    log_debug("\n=== Formatting from #{activities.count} activities ===")
    
    # Find USDC transfer
    usdc_transfer = activities.find { |a| a["asset"] == "USDCE" && a["category"] == "token" }
    log_debug("USDC transfer found: #{!usdc_transfer.nil?}")

    # Find ERC1155 token transfer
    token_transfer = activities.find { |a| a["category"] == "erc1155" }
    log_debug("ERC1155 transfer found: #{!token_transfer.nil?}")

    return nil unless usdc_transfer || token_transfer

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
      timestamp: nil  # Not available in blockchain data
    }

    shares = nil
    
    # Extract USDC transfer data
    if usdc_transfer
      data[:amount_usdc] = usdc_transfer["value"]
      data[:side] = usdc_transfer["fromAddress"].downcase == user_address.downcase ? "BUY" : "SELL"
      data[:usdc_from] = usdc_transfer["fromAddress"]
      data[:usdc_to] = usdc_transfer["toAddress"]
    end

    # Extract ERC1155 token transfer data
    if token_transfer
      metadata = token_transfer.dig("erc1155Metadata", 0)
      if metadata
        data[:token_id] = metadata["tokenId"]
        data[:asset] = metadata["tokenId"]  # Same as token_id
        data[:condition_id] = metadata["tokenId"]  # Same as token_id
        data[:token_amount_hex] = metadata["value"]
        
        # Calculate shares (value is in hex, Polymarket uses 6 decimals)
        shares_raw = metadata["value"].to_i(16)
        shares = shares_raw / 1_000_000.0
        data[:shares] = shares
        data[:size] = shares
        
        data[:token_from] = token_transfer["fromAddress"]
        data[:token_to] = token_transfer["toAddress"]
        
        # Try to fetch full market info from Polymarket API
        market_info = fetch_market_info_by_token(metadata["tokenId"])
        if market_info
          data[:market] = market_info[:market]
          data[:outcome] = market_info[:outcome]
          data[:slug] = market_info[:slug]
          data[:icon] = market_info[:icon]
          data[:outcome_index] = market_info[:outcome_index]
          data[:event_slug] = market_info[:event_slug]
          data[:game_start_time] = market_info[:game_start_time]
          data[:end_date_iso] = market_info[:end_date_iso]
          data[:category] = market_info[:category]
          data[:description] = market_info[:description]
        else
          # CRITICAL: Cannot copy trade without market info - return nil to skip this trade
          log_debug("⚠️  CRITICAL: Cannot fetch market info for token #{metadata['tokenId']} - skipping trade")
          return nil
        end
      end
    end

    # Calculate price: price = amount_usdc / shares
    if data[:amount_usdc] && shares && shares > 0
      data[:price] = (data[:amount_usdc] / shares).round(10)
    end

    # Set type as TRADE since we're inferring from blockchain
    data[:type] = "TRADE"
    
    # Determine maker or taker from blockchain patterns
    data[:maker_or_taker] = determine_maker_or_taker(activities, user_address)

    [data]
  end

  def fetch_market_info_by_token(token_id)
    return nil unless token_id
    
    log_debug("Fetching market info for token: #{token_id}")
    
    # First try to get basic market data by condition ID
    result = @client.market_by_condition_id(token_id)
    
    if result
      slug = result["market_slug"] || result["slug"]
      log_debug("Found market slug: #{slug}")
      
      # Fetch full market data with game times
      if slug
        full_data = fetch_full_market_data(slug, token_id)
        return full_data if full_data
      end
      
      # CRITICAL: If full fetch failed, we don't have complete data - return nil
      log_debug("⚠️  CRITICAL: Could not fetch complete market data")
      return nil
    end
    
    log_debug("⚠️  No market info found for token: #{token_id}")
    nil
  rescue => e
    log_debug("Failed to fetch market info for #{token_id}: #{e.message}")
    nil
  end

  def fetch_full_market_data(slug, condition_id = nil)
    return nil unless slug || condition_id
    
    log_debug("Fetching full market data for slug: #{slug || 'N/A'}, condition: #{condition_id || 'N/A'}")
    
    # Fetch by slug (most reliable for getting all metadata)
    market = if slug
      result = @client.market_with_events(slug)
      if result.is_a?(Array)
        log_debug("Result is array with #{result.count} elements, taking first")
        result = result.first
      end
      result
    elsif condition_id
      # Try to get by condition_id first, then fetch by slug if found
      result = @client.market_by_condition_id(condition_id)
      if result && result["slug"]
        @client.market_with_events(result["slug"])
      else
        result
      end
    end
    
    return nil unless market
    
    # Validate we got the essential data
    market_title = market["question"] || market["title"]
    unless market_title.present?
      log_debug("⚠️  CRITICAL: Market data missing title/question")
      return nil
    end
    
    outcome = extract_outcome_for_token(market, condition_id)
    unless outcome.present?
      log_debug("⚠️  CRITICAL: Cannot extract outcome from market data")
      return nil
    end
    
    log_debug("✓ Full market data retrieved: #{market_title}")
    
    {
      market: market_title,
      outcome: outcome,
      slug: market["market_slug"] || market["slug"],
      icon: market["icon"] || market["image"],
      outcome_index: extract_outcome_index_for_token(market, condition_id),
      event_slug: market["event_slug"] || market["eventSlug"],
      game_start_time: parse_game_start_time(market),
      end_date_iso: market["end_date_iso"] || market["endDate"] || market["end_date"],
      category: extract_category(market),
      description: market["description"],
      market_response: market  # Pass through for raw_json
    }
  rescue => e
    log_debug("Failed to fetch full market data: #{e.message}")
    log_debug("Backtrace: #{e.backtrace.first(3).join(', ')}")
    nil
  end

  def extract_event_data(market_response, event_slug)
    return nil unless market_response && event_slug.present?
    
    events = market_response["events"] || []
    
    log_debug("Looking for event with slug: #{event_slug} in #{events.count} events")
    
    # Find matching event
    event = events.find { |e| e["slug"] == event_slug }
    
    if event
      log_debug("✓ Found matching event: #{event['title']}")
      {
        event_title: event["title"],
        event_start_time: event["startTime"] || event["start_date"],
        event_end_time: event["endDate"] || event["end_date"],
        game_id: event["gameId"],
        event_slug: event["slug"],
        raw_event_data: event  # Store complete event data
      }
    else
      log_debug("⚠️  No matching event found for slug: #{event_slug}")
      nil
    end
  end

  def parse_game_start_time(market)
    # Try multiple field names for game start time
    game_time = market["game_start_time"] || 
                market["gameStartTime"] || 
                market["start_date_iso"] || 
                market["startDate"]
    
    # For sports markets, sometimes embedded in metadata
    if game_time.nil? && market["metadata"]
      game_time = market["metadata"]["game_start_time"] ||
                  market["metadata"]["gameStartTime"]
    end
    
    # Parse if it's a string
    if game_time.is_a?(String)
      begin
        Time.parse(game_time).iso8601
      rescue
        game_time
      end
    else
      game_time
    end
  end

  def extract_category(market)
    # Try multiple ways to get category
    market["category"] || 
    market["tag"] || 
    (market["tags"]&.first) ||
    detect_category_from_title(market["question"] || market["title"])
  end

  def detect_category_from_title(title)
    return nil unless title
    
    # Detect sports categories from title
    sports_keywords = {
      "NFL" => ["nfl", "football", "super bowl"],
      "NBA" => ["nba", "basketball"],
      "MLB" => ["mlb", "baseball", "world series"],
      "NHL" => ["nhl", "hockey", "stanley cup"],
      "Soccer" => ["soccer", "fifa", "premier league", "champions league"],
      "Tennis" => ["tennis", "wimbledon", "us open"],
      "UFC" => ["ufc", "mma"],
      "Boxing" => ["boxing"]
    }
    
    title_lower = title.downcase
    
    sports_keywords.each do |category, keywords|
      return category if keywords.any? { |kw| title_lower.include?(kw) }
    end
    
    # Check for other common categories
    return "Politics" if title_lower.include?("election") || title_lower.include?("president")
    return "Crypto" if title_lower.include?("bitcoin") || title_lower.include?("ethereum")
    
    nil
  end

  def extract_outcome_for_token(market, token_id)
    return nil unless market && token_id
    
    tokens = market["tokens"] || []
    clean_token_id = token_id.to_s.downcase.gsub(/^0x/, '')
    
    # Find the specific token that matches
    matching_token = tokens.find do |t|
      t_id = (t["token_id"] || t["tokenId"]).to_s.downcase.gsub(/^0x/, '')
      t_id == clean_token_id
    end
    
    if matching_token
      # Return the outcome - must have a valid outcome
      outcome = matching_token["outcome"] || matching_token["name"] || matching_token["ticker"]
      return outcome if outcome.present?
    end
    
    # CRITICAL: Cannot determine outcome - return nil to fail
    log_debug("⚠️  CRITICAL: Cannot extract outcome for token #{token_id}")
    nil
  end

  def extract_outcome_index_for_token(market, token_id)
    return nil unless market && token_id
    
    tokens = market["tokens"] || []
    clean_token_id = token_id.to_s.downcase.gsub(/^0x/, '')
    
    # Find the index of the token that matches
    tokens.each_with_index do |t, index|
      t_id = (t["token_id"] || t["tokenId"]).to_s.downcase.gsub(/^0x/, '')
      return index if t_id == clean_token_id
    end
    
    nil
  end

  # NOTE: Maker/Taker determination uses blockchain heuristics and cannot
  # be 100% accurate without order book access. Most trades (>80%) are TAKER.
  # 
  # Heuristics:
  # - Atomic swap (USDC + tokens same tx) = TAKER (high confidence)
  # - Multiple contract interactions = TAKER (medium confidence)
  # - Simple transactions = MAKER (low confidence)
  #
  # For definitive determination, would need:
  # - Order book API access with order IDs
  # - Bitquery/blockchain indexer with OrderFilled events
  # - Enhanced Polymarket Data API with maker/taker field
  def determine_maker_or_taker(activities, user_address)
    # Clean up user address
    user_addr = user_address.to_s.downcase
    
    # Check if both USDC and tokens transfer in same transaction
    has_usdc = activities.any? { |a| a["asset"] == "USDCE" && a["category"] == "token" }
    has_tokens = activities.any? { |a| a["category"] == "erc1155" }
    
    # HEURISTIC 1: Atomic swap = TAKER
    if has_usdc && has_tokens
      log_debug("Both USDC and tokens in same tx → TAKER")
      return "TAKER"
    end
    
    # HEURISTIC 2: Transaction complexity
    exchange_interactions = activities.count do |a|
      [a["toAddress"], a["fromAddress"]].compact.map(&:downcase).include?(EXCHANGE)
    end
    
    ctf_interactions = activities.count do |a|
      [a["toAddress"], a["fromAddress"]].compact.map(&:downcase).include?(CTF_CONTRACT)
    end
    
    total_interactions = exchange_interactions + ctf_interactions
    
    if total_interactions >= 3
      log_debug("Multiple contract interactions (#{total_interactions}) → TAKER")
      return "TAKER"
    elsif total_interactions <= 1
      log_debug("Few contract interactions (#{total_interactions}) → possibly MAKER")
      return "MAKER"
    end
    
    # DEFAULT: Most trades are TAKER
    log_debug("Unable to determine definitively → defaulting to TAKER")
    "TAKER"
  end

  def log_debug(msg)
    puts msg if @debug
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

  def extract_addresses(activities)
    addresses = []
    
    activities.each do |activity|
      addresses << activity["fromAddress"]
      addresses << activity["toAddress"]
      addresses << activity.dig("rawContract", "address")
      
      # Extract operator address from ERC1155 log topics
      if activity.dig("log", "topics")
        operator = activity.dig("log", "topics", 1)
        if operator&.start_with?("0x000000000000000000000000")
          addresses << ("0x" + operator[-40..])
        end
      end
    end
    
    addresses.compact.map(&:downcase).uniq
  end

  def fetch_matches(addresses, tx_hash, start_s, end_s)
    matches = []
    
    addresses.each do |addr|
      log_debug("Checking address: #{addr}")
      
      activities = @client.activity_for_user(addr, start_s: start_s, end_s: end_s, limit: 300)
      trades = @client.trades_for_user(addr, limit: 300)

      log_debug("  Activities: #{activities.count}")
      log_debug("  Trades: #{trades.count}")
      
      # Look for matches in both activities and trades
      all_data = activities + trades
      
      tx_matches = all_data.select do |row|
        # Try different hash field names
        hash_fields = ["transactionHash", "txHash", "hash", "transaction_hash"]
        hash_fields.any? do |field|
          row[field]&.to_s&.downcase == tx_hash.downcase
        end
      end
      
      log_debug("  Matches: #{tx_matches.count}")
      matches.concat(tx_matches)
    rescue => e
      log_debug("Failed to fetch data for #{addr}: #{e.message}")
    end
    
    log_debug("Total matches found: #{matches.count}")
    matches.uniq
  end

  def determine_reason(activities, matches, is_polymarket)
    return "Matched in Polymarket API (#{matches.count} records)" if matches.any?
    return "Has token transfers" if is_polymarket
    "Not a Polymarket transaction"
  end

  # Helper to parse datetime fields that might be strings or already Time objects
  def parse_datetime_field(value)
    return nil if value.nil?
    return value if value.is_a?(Time) || value.is_a?(DateTime)
    
    # If it's a string, try to parse it
    if value.is_a?(String)
      begin
        Time.parse(value)
      rescue ArgumentError, TypeError
        nil
      end
    else
      nil
    end
  end
end