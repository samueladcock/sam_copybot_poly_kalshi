class PolymarketClient
  include HTTParty
  base_uri "https://gamma-api.polymarket.com"
  default_timeout 8
  
  def initialize(debug: false)
    @debug = debug
  end
  
  def log_debug(message)
    Rails.logger.debug("PolymarketClient: #{message}") if @debug
  end

  def activity_for_user(addr, start_s: nil, end_s: nil, limit: 200)
    q = { user: addr, limit: limit, sortBy: "TIMESTAMP", sortDirection: "DESC" }
    q[:start] = start_s if start_s
    q[:end]   = end_s   if end_s
    
    r = self.class.get("https://data-api.polymarket.com/activity", query: q)
    
    unless r.success?
      Rails.logger.warn("Polymarket API error for activity: #{r.code} - #{r.body}")
      return []
    end
    
    parse_response(r)
  end

  def trades_for_user(addr, limit: 200)
    r = self.class.get("https://data-api.polymarket.com/trades", query: { user: addr, limit: limit, sortBy: "TIMESTAMP", sortDirection: "DESC", takersOnly: false })

    unless r.success?
      Rails.logger.warn("Polymarket API error for trades: #{r.code} - #{r.body}")
      return []
    end

    parse_response(r)
  end

  # Get total value of user's positions
  # Returns the total USD value or nil on error
  def get_position_value(user_address)
    return nil unless user_address.present?

    r = self.class.get("https://data-api.polymarket.com/value", query: { user: user_address })

    unless r.success?
      Rails.logger.warn("Polymarket API error for position value: #{r.code} - #{r.body}")
      return nil
    end

    parsed = r.parsed_response
    # Response format: [{ "user": "0x...", "value": 123 }]
    if parsed.is_a?(Array) && parsed.first
      parsed.first["value"]&.to_f
    elsif parsed.is_a?(Hash)
      parsed["value"]&.to_f
    else
      nil
    end
  rescue => e
    Rails.logger.error("Error fetching position value for #{user_address}: #{e.message}")
    nil
  end

  # Get position value for a specific market (by condition_id) and outcome side
  # Returns the USD value of the user's position for that specific outcome, or 0.0 on error
  def get_market_position_value(user_address, condition_id, outcome)
    return 0.0 unless user_address.present? && condition_id.present?

    r = self.class.get(
      "https://data-api.polymarket.com/positions",
      query: {
        user: user_address,
        market: condition_id,
        sizeThreshold: 0
      }
    )

    unless r.success?
      Rails.logger.warn("Polymarket API error for market position value: #{r.code} - #{r.body}")
      return 0.0
    end

    positions = parse_response(r)
    return 0.0 unless positions.is_a?(Array)

    # Only count the position for the specific outcome (Yes or No), not both
    if outcome.present?
      positions = positions.select { |p| p["outcome"]&.to_s&.downcase == outcome.to_s.downcase }
    end

    positions.sum { |p| (p["curValue"] || 0).to_f }
  rescue => e
    Rails.logger.error("Error fetching market position value for #{user_address}/#{condition_id}/#{outcome}: #{e.message}")
    0.0
  end

  # Get redeemable positions (resolved markets with winning positions)
  # Returns positions that are redeemable and have positive PnL
  def get_redeemable_positions(user_address, min_pnl: 0)
    return [] unless user_address.present?

    r = self.class.get(
      "https://data-api.polymarket.com/positions",
      query: {
        user: user_address,
        sizeThreshold: 0.1,
        redeemable: true,
        limit: 100,
        offset: 0
      }
    )

    unless r.success?
      Rails.logger.warn("Polymarket API error for redeemable positions: #{r.code}")
      return []
    end

    positions = parse_response(r)
    positions.select { |p| (p["cashPnl"] || 0).to_f > min_pnl }
  end

  # Determine if a trade is a taker (market) or maker (limit) trade
  # by checking the Data API /trades endpoint with takersOnly=true.
  #
  # Returns 'TAKER', 'MAKER', or nil (API error / not indexed yet)
  def determine_trade_type(user_address, transaction_hash)
    return nil unless user_address.present? && transaction_hash.present?

    normalized_hash = transaction_hash.to_s.downcase

    # Check taker-only trades first
    taker_response = self.class.get(
      "https://data-api.polymarket.com/trades",
      query: { user: user_address, takersOnly: true, limit: 100, sortBy: "TIMESTAMP", sortDirection: "DESC" }
    )

    if taker_response.success?
      taker_trades = parse_response(taker_response)
      if taker_trades.any? { |t| (t["transactionHash"] || t["transaction_hash"]).to_s.downcase == normalized_hash }
        log_debug("Trade #{transaction_hash} is TAKER (found in taker-only trades)")
        return 'TAKER'
      end
    end

    # Not in taker trades — check all trades to distinguish MAKER from "not indexed yet"
    all_response = self.class.get(
      "https://data-api.polymarket.com/trades",
      query: { user: user_address, limit: 100, sortBy: "TIMESTAMP", sortDirection: "DESC" }
    )

    if all_response.success?
      all_trades = parse_response(all_response)
      if all_trades.any? { |t| (t["transactionHash"] || t["transaction_hash"]).to_s.downcase == normalized_hash }
        log_debug("Trade #{transaction_hash} is MAKER (found in all trades but not taker-only)")
        return 'MAKER'
      end
    end

    # Trade not found in either query — not indexed yet
    log_debug("Trade #{transaction_hash} not found in Data API (may not be indexed yet)")
    nil
  rescue => e
    Rails.logger.error("PolymarketClient: Error determining trade type for #{transaction_hash}: #{e.message}")
    nil
  end

  # Direct lookup by token_id/condition_id using Gamma API
  def market_by_condition_id(condition_id)
    return nil unless condition_id
    
    clean_id = condition_id.to_s.downcase.gsub(/^0x/, '')
    
    log_debug("Looking up market for token_id: #{clean_id}")
    
    result = fetch_from_gamma_api(clean_id)
    if result
      log_debug("✓ Found market via Gamma API")
      return result
    end
    
    Rails.logger.warn("No market found for token_id: #{condition_id}")
    nil
  rescue => e
    Rails.logger.error("Error fetching market for #{condition_id}: #{e.message}")
    nil
  end

  def market_by_slug(slug)
    log_debug("Calling market_by_slug with slug: #{slug}")
    
    # Try multiple endpoint formats
    endpoints = [
      "/markets/#{slug}",
      "/market/#{slug}",
      "/markets?slug=#{slug}",
      "/market?slug=#{slug}"
    ]
    
    endpoints.each do |endpoint|
      log_debug("Trying endpoint: #{endpoint}")
      r = self.class.get(endpoint)
      
      if r.success?
        log_debug("✓ Success with endpoint: #{endpoint}")
        return r.parsed_response
      else
        log_debug("✗ Failed with endpoint: #{endpoint} - #{r.code} - #{r.body}")
      end
    end
    
    Rails.logger.warn("All endpoints failed for market slug: #{slug}")
    nil
  end

  def market_with_events(slug)
    log_debug("Fetching market with events for slug: #{slug}")
    
    result = market_by_slug(slug)
    return nil unless result
    
    # Handle array response
    market = result.is_a?(Array) ? result.first : result
    
    log_debug("Market has #{(market['events'] || []).count} events")
    
    market
  end

  private

  def fetch_from_gamma_api(token_id)
    # Try different query formats - Gamma API can search by token or condition
    query_formats = [
      { token_id: "0x#{token_id}" },
      { condition_id: "0x#{token_id}" },
      { id: "0x#{token_id}" }
    ]
    
    query_formats.each do |query|
      log_debug("Trying Gamma API with query: #{query.inspect}")
      r = self.class.get("/markets", query: query)
      
      if r.success?
        markets = parse_response(r)
        if markets.any?
          log_debug("✓ Gamma API found #{markets.count} markets")
          
          # BUGFIX: Search results don't include tokens array
          # We need to fetch each market individually to get tokens
          markets.each_with_index do |market, idx|
            market_slug = market["slug"] || market["market_slug"]
            
            if market_slug
              log_debug("  Market #{idx + 1}: #{market['question'] || market['title']} - Fetching full details...")
              
              # Fetch full market details which include tokens array
              full_market = market_by_slug(market_slug)
              
              if full_market
                # Check if this full market has our token
                tokens = full_market["tokens"] || []
                log_debug("    Full market has #{tokens.count} tokens")
                
                has_token = tokens.any? do |t|
                  t_id = (t["token_id"] || t["tokenId"])&.to_s&.downcase&.gsub(/^0x/, '')
                  match = t_id == token_id
                  log_debug("      Comparing #{t_id} == #{token_id}: #{match}") if t_id && @debug
                  match
                end
                
                if has_token
                  log_debug("  ✓ Found matching market with full data!")
                  return full_market
                end
              else
                log_debug("    Could not fetch full market details")
              end
            else
              log_debug("  Market #{idx + 1}: No slug available, skipping")
            end
          end
          
          log_debug("  ✗ No market in results contains token #{token_id}")
        end
      end
    end
    
    log_debug("✗ Gamma API found no matching markets")
    nil
  rescue => e
    Rails.logger.debug("Gamma API failed for #{token_id}: #{e.message}")
    nil
  end


  def parse_response(response)
    parsed = response.parsed_response
    
    case parsed
    when Array
      parsed
    when Hash
      parsed["data"] || parsed["results"] || [parsed]
    else
      []
    end
  end
end