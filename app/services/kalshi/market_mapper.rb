module Kalshi
  class MarketMapper
    # Layer 1: Static series mapping
    # Maps Kalshi series prefixes to Polymarket search criteria
    SERIES_MAP = {
      # NBA
      "KXNBAGAME"   => { poly_series: "nba", sport: "nba", type: :game_winner },
      "KXNBASPREAD" => { poly_series: "nba", sport: "nba", type: :spread },
      "KXNBATOTAL"  => { poly_series: "nba", sport: "nba", type: :total },
      "KXNBAPTS"    => { poly_series: "nba", sport: "nba", type: :player_points },
      # NFL
      "KXNFLGAME"   => { poly_series: "nfl", sport: "nfl", type: :game_winner },
      "KXNFLSPREAD" => { poly_series: "nfl", sport: "nfl", type: :spread },
      "KXNFLTOTAL"  => { poly_series: "nfl", sport: "nfl", type: :total },
      # NHL
      "KXNHLGAME"   => { poly_series: "nhl", sport: "nhl", type: :game_winner },
      "KXNHLSPREAD" => { poly_series: "nhl", sport: "nhl", type: :spread },
      "KXNHLTOTAL"  => { poly_series: "nhl", sport: "nhl", type: :total },
      # MLB
      "KXMLBGAME"   => { poly_series: "mlb", sport: "mlb", type: :game_winner },
      # Crypto
      "KXBTC"       => { poly_category: "Crypto", search: "bitcoin", type: :crypto_price },
      "KXETH"       => { poly_category: "Crypto", search: "ethereum", type: :crypto_price },
      "KXSOL"       => { poly_category: "Crypto", search: "solana", type: :crypto_price },
    }.freeze

    def initialize(debug: false)
      @client = Kalshi::Client.new(debug: debug)
      @parser = Kalshi::TickerParser.new
      @debug = debug
    end

    # Attempt to find a Kalshi market that matches the given Polymarket trade data.
    #
    # @param market_data [Hash] Polymarket market data (from Gamma API)
    #   Expected keys: "question"/"title", "conditionId", "category", "endDate",
    #                   "eventSlug"/"slug", "clobTokenIds", "outcomes"
    # @param trade_data [Hash] Extracted trade data
    #   Expected keys: :clob_token_id, :side
    #
    # @return [Hash] mapping result:
    #   { matched: true/false, kalshi_ticker: "...", kalshi_event_ticker: "...",
    #     kalshi_title: "...", match_method: "...", confidence: 0.0-1.0,
    #     candidate_count: N, error: nil }
    def find_match(market_data:, trade_data:)
      start_time = Time.current

      result = {
        matched: false,
        kalshi_ticker: nil,
        kalshi_event_ticker: nil,
        kalshi_title: nil,
        match_method: nil,
        confidence: 0.0,
        candidate_count: 0,
        error: nil
      }

      poly_title = market_data["question"] || market_data["title"] || ""
      poly_category = market_data["category"] || ""
      poly_slug = market_data["eventSlug"] || market_data["event_slug"] || market_data["slug"] || ""
      poly_end_date = parse_date_safe(market_data["endDate"] || market_data["gameStartTime"])
      poly_outcome = resolve_traded_outcome(market_data, trade_data)

      log_debug("Attempting to map Polymarket market: #{poly_title}")
      log_debug("  Category: #{poly_category}, Slug: #{poly_slug}, End date: #{poly_end_date}, Outcome: #{poly_outcome.inspect}")

      # Step 1: Determine which Kalshi series to search
      series_info = find_series_for_polymarket(poly_title, poly_category, poly_slug)

      # Fallback: dynamic series discovery when SERIES_MAP has no match
      unless series_info
        log_debug("  No static series mapping found, trying dynamic discovery...")
        series_info = discover_series(poly_slug, poly_title)
      end

      unless series_info
        result[:error] = "No Kalshi series mapping found for category '#{poly_category}' / title '#{poly_title.truncate(80)}'"
        log_debug("  #{result[:error]}")
        return finalize_result(result, start_time)
      end

      log_debug("  Matched to Kalshi series: #{series_info[:series_tickers].join(', ')} (type: #{series_info[:type]})")

      # Step 2: Fetch candidate Kalshi markets from matched series
      candidates = fetch_candidates(series_info[:series_tickers])
      result[:candidate_count] = candidates.length

      if candidates.empty?
        result[:error] = "No active Kalshi markets found for series #{series_info[:series_tickers].join(', ')}"
        log_debug("  #{result[:error]}")
        return finalize_result(result, start_time)
      end

      log_debug("  Found #{candidates.length} candidate Kalshi markets")

      # Step 3: Apply Layer 2 structured matching
      match = case series_info[:type]
              when :game_winner, :spread, :total
                match_sports_market(candidates, poly_title, poly_end_date, series_info, poly_slug, poly_outcome)
              when :crypto_price
                match_crypto_market(candidates, poly_title, poly_end_date, series_info)
              when :dynamic
                match_dynamic(candidates, poly_title, poly_end_date, poly_slug)
              else
                nil
              end

      if match
        result[:matched] = true
        result[:kalshi_ticker] = match[:ticker]
        result[:kalshi_event_ticker] = match[:event_ticker]
        result[:kalshi_title] = match[:title]
        result[:match_method] = match[:method]
        result[:confidence] = match[:confidence]
        log_debug("  MATCH FOUND: #{match[:ticker]} (#{match[:method]}, confidence: #{match[:confidence]})")
      else
        result[:error] = "No matching Kalshi market found among #{candidates.length} candidates"
        log_debug("  #{result[:error]}")
      end

      finalize_result(result, start_time)
    rescue => e
      Rails.logger.error("Kalshi::MarketMapper error: #{e.message}")
      Rails.logger.error(e.backtrace.first(5).join("\n"))
      result[:error] = "Exception: #{e.message}"
      finalize_result(result, start_time)
    end

    private

    # Dynamic series discovery fallback for Layer 1.
    # Fetches the full Kalshi series list (cached 1 hour), then fuzzy-matches
    # using the slug's first keyword and Polymarket title words.
    #
    # Returns the same shape as find_series_for_polymarket, or nil if nothing scores.
    def discover_series(poly_slug, poly_title)
      all_series = fetch_all_series_cached

      if all_series.empty?
        log_debug("  Dynamic discovery: no series returned from Kalshi API")
        return nil
      end

      slug_parts = poly_slug.to_s.downcase.split("-")
      slug_keyword = slug_parts.first.to_s.strip
      title_words = poly_title.to_s.downcase
        .gsub(/[^a-z0-9\s]/, " ")
        .split
        .reject { |w| w.length < 3 }
        .uniq

      log_debug("  Dynamic discovery: slug_keyword=#{slug_keyword.inspect}, title_words=#{title_words.first(6).inspect}")

      scored = all_series.map do |series|
        ticker = (series["ticker"] || "").downcase
        title  = (series["title"] || "").downcase
        tags   = Array(series["tags"]).map(&:downcase)

        score = 0.0

        # Score against slug keyword
        if slug_keyword.present? && slug_keyword.length >= 2
          score += 3.0 if ticker.include?(slug_keyword)
          score += 2.0 if title.include?(slug_keyword)
          score += 1.5 if tags.any? { |t| t.include?(slug_keyword) }
        end

        # Score against Polymarket title words
        title_words.each do |word|
          score += 1.0 if ticker.include?(word)
          score += 0.75 if title.include?(word)
          score += 0.5 if tags.any? { |t| t.include?(word) }
        end

        { series: series, score: score }
      end

      # Filter to entries that scored above threshold, take top 3
      threshold = 2.0
      top = scored.select { |s| s[:score] >= threshold }
        .sort_by { |s| -s[:score] }
        .first(3)

      if top.empty?
        log_debug("  Dynamic discovery: no series scored above threshold (#{threshold})")
        return nil
      end

      tickers = top.map { |s| s[:series]["ticker"] }
      log_debug("  Dynamic discovery: matched series #{tickers.inspect} (scores: #{top.map { |s| s[:score].round(2) }.inspect})")

      {
        series_tickers: tickers,
        type: :dynamic,
        info: { source: "dynamic_discovery", keyword: slug_keyword }
      }
    end

    # Fetch all Kalshi series, cached for 1 hour to avoid repeated API calls.
    def fetch_all_series_cached
      Rails.cache.fetch("kalshi/all_series", expires_in: 1.hour) do
        log_debug("  Fetching full series list from Kalshi API (cache miss)")
        @client.list_series
      end
    end

    # Layer 2 fallback: generic matching for dynamically discovered series.
    # Tries both sports and crypto matching approaches, picks the best result.
    # Falls back to pure title similarity + date matching.
    def match_dynamic(candidates, poly_title, poly_end_date, poly_slug)
      poly_lower = poly_title.downcase

      best_match = nil
      best_score = 0

      candidates.each do |market|
        score = 0.0
        kalshi_title = (market["title"] || "").downcase
        kalshi_subtitle = [market["yes_sub_title"], market["no_sub_title"], market["subtitle"]].compact.map(&:downcase).join(" ")

        # Title word overlap scoring
        poly_words = poly_lower.gsub(/[^a-z0-9\s]/, " ").split.reject { |w| w.length < 3 }.uniq
        kalshi_words = "#{kalshi_title} #{kalshi_subtitle}".gsub(/[^a-z0-9\s]/, " ").split.reject { |w| w.length < 3 }.uniq

        common_words = poly_words & kalshi_words
        # Weight by fraction of Polymarket words found (more overlap = better match)
        if poly_words.any?
          word_ratio = common_words.length.to_f / poly_words.length
          score += word_ratio * 0.5
        end

        # Date matching
        market_end = parse_date_safe(market["close_time"] || market["expiration_time"])
        if poly_end_date && market_end
          date_diff = (market_end - poly_end_date).abs
          if date_diff == 0
            score += 0.3
          elsif date_diff <= 1
            score += 0.15
          else
            next # Date too far off
          end
        else
          score += 0.05
        end

        # Bonus: exact slug keyword in Kalshi ticker
        slug_keyword = poly_slug.to_s.downcase.split("-").first.to_s
        if slug_keyword.length >= 2 && market["ticker"].to_s.downcase.include?(slug_keyword)
          score += 0.15
        end

        if score > best_score
          best_score = score
          best_match = {
            ticker: market["ticker"],
            event_ticker: market["event_ticker"],
            title: [market["title"], market["subtitle"], market["yes_sub_title"], market["no_sub_title"]].compact.uniq.join(" — "),
            method: "dynamic_discovery",
            confidence: [score, 1.0].min
          }
        end
      end

      best_match
    end

    # Layer 1: Find which Kalshi series to search based on Polymarket data
    def find_series_for_polymarket(poly_title, poly_category, poly_slug = "")
      title_lower = poly_title.downcase
      category_lower = poly_category.downcase
      slug_lower = poly_slug.downcase

      matched_entries = []

      SERIES_MAP.each do |series_ticker, info|
        score = 0

        # Match by Polymarket series/category
        if info[:poly_series] && category_lower.include?(info[:poly_series])
          score += 2
        end

        if info[:poly_category] && category_lower.include?(info[:poly_category].downcase)
          score += 2
        end

        # Match by search keyword in title
        if info[:search] && title_lower.include?(info[:search].downcase)
          score += 3
        end

        # Match by event slug prefix (e.g. "nba-hou-was-2026-03-02" starts with "nba")
        if info[:poly_series] && slug_lower.start_with?(info[:poly_series])
          score += 2
        end

        # Sport-specific: check for sport name in title or category
        if info[:sport]
          sport_lower = info[:sport].downcase
          score += 1 if title_lower.include?(sport_lower) || category_lower.include?(sport_lower) || slug_lower.start_with?(sport_lower)
        end

        matched_entries << { series_ticker: series_ticker, info: info, score: score } if score > 0
      end

      return nil if matched_entries.empty?

      # Group by type and return the best matches
      best = matched_entries.max_by { |e| e[:score] }
      type = best[:info][:type]

      # Collect all series tickers for the same type (e.g., KXNBAGAME for game_winner)
      same_type = matched_entries.select { |e| e[:info][:type] == type }

      {
        series_tickers: same_type.map { |e| e[:series_ticker] },
        type: type,
        info: best[:info]
      }
    end

    # Fetch active Kalshi markets for given series tickers
    def fetch_candidates(series_tickers)
      all_markets = []

      series_tickers.each do |series_ticker|
        response = @client.get_markets(series_ticker: series_ticker, status: "open", limit: 200)
        markets = response["markets"] || []
        all_markets.concat(markets)
      end

      all_markets
    rescue => e
      Rails.logger.error("Kalshi::MarketMapper error fetching candidates: #{e.message}")
      []
    end

    # Layer 2: Sports matching
    #
    # When slug team codes are available (e.g., "nba-hou-was-2026-03-02" → HOU, WAS),
    # pre-filter candidates to only those matching BOTH teams. Combined with date
    # matching this typically narrows to exactly 1 candidate.
    #
    # Fallback to title/subtitle/team-code matching when slug is unavailable.
    #
    # Combined with date matching and type-specific matching (spread/total values).
    def match_sports_market(candidates, poly_title, poly_end_date, series_info, poly_slug = "", poly_outcome = nil)
      poly_lower = poly_title.downcase
      slug_team_codes = parse_team_codes_from_slug(poly_slug)

      # Resolve the traded outcome to a Kalshi team code (e.g., "Rockets" → "HOU")
      outcome_team_code = resolve_outcome_to_team_code(poly_outcome, series_info)
      log_debug("  Outcome team code: #{outcome_team_code.inspect} (from outcome: #{poly_outcome.inspect})") if outcome_team_code

      # Pre-filter: when we have slug team codes, only consider candidates matching BOTH teams.
      # This is the strongest signal and typically narrows to 1-2 candidates (same matchup, different dates).
      if slug_team_codes.length >= 2
        slug_filtered = candidates.select do |market|
          parsed = @parser.parse(market["ticker"])
          next false unless parsed&.dig(:teams)&.length&.>=(2)
          kalshi_teams = parsed[:teams].map(&:upcase)
          slug_team_codes.all? { |code| kalshi_teams.include?(code) }
        end

        if slug_filtered.any?
          log_debug("  Slug pre-filter: #{slug_filtered.length} candidates match both teams #{slug_team_codes.inspect} (from #{candidates.length} total)")
          candidates = slug_filtered
        else
          log_debug("  Slug pre-filter: no candidates match both teams #{slug_team_codes.inspect}, falling back to all #{candidates.length}")
        end
      end

      # Outcome filter: for game_winner markets, narrow to the contract for the traded team.
      # e.g., if Polymarket traded "Rockets" (HOU), only consider KXNBAGAME-...-HOU, not -WAS.
      if outcome_team_code && series_info[:type] == :game_winner
        outcome_filtered = candidates.select do |market|
          parsed = @parser.parse(market["ticker"])
          next false unless parsed&.dig(:outcome)
          parsed[:outcome].upcase == outcome_team_code
        end

        if outcome_filtered.any?
          log_debug("  Outcome filter: #{outcome_filtered.length} candidates match outcome #{outcome_team_code} (from #{candidates.length})")
          candidates = outcome_filtered
        else
          log_debug("  Outcome filter: no candidates match outcome #{outcome_team_code}, falling back to #{candidates.length}")
        end
      end

      # Extract spread/total value from Polymarket title if applicable
      poly_spread = extract_spread_from_title(poly_title) if series_info[:type] == :spread
      poly_total = extract_total_from_title(poly_title) if series_info[:type] == :total

      best_match = nil
      best_score = 0

      candidates.each do |market|
        parsed = @parser.parse(market["ticker"])
        next unless parsed

        score = 0.0
        method_used = nil

        # --- Team matching (slug codes first, then title fields, then hardcoded map) ---
        team_score, team_method = score_team_match(market, parsed, poly_lower, series_info, slug_team_codes)
        next unless team_score > 0
        score += team_score
        method_used = team_method

        # --- Date matching ---
        if poly_end_date && parsed[:date]
          date_diff = (parsed[:date] - poly_end_date).abs
          if date_diff == 0
            score += 0.3
          elsif date_diff <= 1
            score += 0.15  # Adjacent day (timezone differences)
          else
            next  # Date too far off, skip
          end
        else
          score += 0.1  # No date to compare, give partial credit
        end

        # --- Type-specific matching ---
        case series_info[:type]
        when :spread
          if poly_spread && parsed[:spread]
            if (poly_spread - parsed[:spread]).abs < 0.5
              score += 0.3
            else
              next  # Spread doesn't match
            end
          else
            score += 0.1
          end
        when :total
          if poly_total && parsed[:total]
            if (poly_total - parsed[:total]).abs < 0.5
              score += 0.3
            else
              next  # Total doesn't match
            end
          else
            score += 0.1
          end
        when :game_winner
          score += 0.2
        end

        if score > best_score
          best_score = score
          best_match = {
            ticker: market["ticker"],
            event_ticker: market["event_ticker"],
            title: [market["title"], market["yes_sub_title"], market["no_sub_title"]].compact.uniq.join(" — "),
            method: method_used,
            confidence: [score, 1.0].min
          }
        end
      end

      best_match
    end

    # Score team matching for a Kalshi market against a Polymarket title.
    # Returns [score, method_name] or [0, nil] if no match.
    #
    # Priority:
    #   0. Slug team codes — e.g., slug "nba-hou-was-2026-03-02" → ["HOU","WAS"]
    #      Both codes must appear in the Kalshi ticker's parsed teams.
    #   1. Kalshi title field — e.g., "Phoenix at Sacramento Winner?"
    #      Expands city names to include team name variants (Phoenix → Suns, etc.)
    #   2. Kalshi yes_sub_title / no_sub_title — e.g., "Sacramento" / "Phoenix"
    #      Same expansion logic.
    #   3. Hardcoded team code map — fallback using ticker-parsed team codes
    def score_team_match(kalshi_market, parsed, poly_lower, series_info, slug_team_codes = [])
      league = series_info.dig(:info, :sport)

      # --- Attempt 0: Match using team codes from Polymarket slug ---
      # Slug codes (e.g., ["HOU","WAS"]) are the strongest signal because they come
      # directly from Polymarket's structured slug, not from fuzzy title text.
      if slug_team_codes.length >= 2 && parsed[:teams]&.length&.>=(2)
        kalshi_teams = parsed[:teams].map(&:upcase)
        slug_matched = slug_team_codes.count { |code| kalshi_teams.include?(code) }
        if slug_matched >= 2
          log_debug("    Slug team code match: #{slug_team_codes.inspect} ↔ #{kalshi_teams.inspect}")
          return [0.6, "slug_team_codes"]
        end
      end

      # --- Attempt 1: Match using Kalshi's title field ---
      # Kalshi titles use city names: "Phoenix at Sacramento Winner?"
      # We expand each city into all known team name variants for that city.
      kalshi_title = (kalshi_market["title"] || "").downcase
      kalshi_cities = extract_city_words_from_kalshi_title(kalshi_title)

      if kalshi_cities.length >= 2
        # Direct city name match first (fastest)
        cities_in_poly = kalshi_cities.count { |city| poly_lower.include?(city) }
        if cities_in_poly >= 2
          log_debug("    Title match (direct): #{kalshi_cities.inspect} found in Polymarket title")
          return [0.5, "title_match"]
        end

        # Expand city names to team name variants (e.g., "phoenix" → ["phoenix suns", "suns"])
        expanded_matches = kalshi_cities.count { |city| city_or_team_in_text?(city, poly_lower, league) }
        if expanded_matches >= 2
          log_debug("    Title match (expanded): #{kalshi_cities.inspect} matched via team name expansion")
          return [0.45, "title_match_expanded"]
        end
      end

      # --- Attempt 2: Match using yes_sub_title / no_sub_title ---
      # These are single city/team names: "Sacramento", "Phoenix"
      yes_sub = (kalshi_market["yes_sub_title"] || "").downcase.strip
      no_sub = (kalshi_market["no_sub_title"] || "").downcase.strip

      if yes_sub.present? && no_sub.present?
        # Direct match
        if poly_lower.include?(yes_sub) && poly_lower.include?(no_sub)
          log_debug("    Subtitle match (direct): yes=#{yes_sub}, no=#{no_sub}")
          return [0.4, "subtitle_match"]
        end

        # Expanded match (city → team names)
        yes_found = city_or_team_in_text?(yes_sub, poly_lower, league)
        no_found = city_or_team_in_text?(no_sub, poly_lower, league)
        if yes_found && no_found
          log_debug("    Subtitle match (expanded): yes=#{yes_sub}, no=#{no_sub}")
          return [0.35, "subtitle_match_expanded"]
        end
      end

      # --- Attempt 3: Fallback to hardcoded team code map ---
      if parsed[:teams]
        kalshi_league = @parser.league_for_series(parsed[:series]) || league
        kalshi_team_names = parsed[:teams].flat_map { |code| @parser.team_names(code, league: kalshi_league).map(&:downcase) }
        teams_in_title = kalshi_team_names.count { |name| poly_lower.include?(name) }

        if teams_in_title >= 2
          log_debug("    Team code fallback: #{parsed[:teams].inspect} matched via hardcoded map")
          return [0.3, "team_code_fallback"]
        end
      end

      [0, nil]
    end

    # Check if a city name (from Kalshi) or any of its associated team names
    # appear in the given text. E.g., "phoenix" matches if text contains
    # "phoenix", "phoenix suns", or "suns".
    def city_or_team_in_text?(city_name, text, league = nil)
      return true if text.include?(city_name)

      # Find all teams whose full name starts with this city
      teams_to_check = if league
                         Kalshi::TickerParser::TEAMS_BY_LEAGUE[league] || {}
                       else
                         Kalshi::TickerParser::TEAMS_BY_LEAGUE.values.reduce({}) { |acc, h| acc.merge(h) }
                       end

      teams_to_check.each_value do |names|
        # names = ["Phoenix Suns", "Suns"] — check if the full name starts with the city
        full_name = names.first&.downcase || ""
        if full_name.start_with?(city_name)
          # This team belongs to this city — check all name variants
          return true if names.any? { |n| text.include?(n.downcase) }
        end
      end

      false
    end

    # Extract city/team words from a Kalshi title like "Phoenix at Sacramento Winner?"
    # or "New Orleans at Los Angeles L Winner?"
    # Returns an array of meaningful location strings found in the title.
    def extract_city_words_from_kalshi_title(kalshi_title_lower)
      # Remove common suffixes/filler
      cleaned = kalshi_title_lower
        .gsub(/\bwinner\??\b/, "")
        .gsub(/\bspread\??\b/, "")
        .gsub(/\btotal\??\b/, "")
        .gsub(/\bpoints\??\b/, "")
        .gsub(/\bover\/under\??\b/, "")
        .strip

      # Split on " at " which is Kalshi's standard format: "Team A at Team B"
      parts = cleaned.split(/\s+at\s+/)
      return [] unless parts.length == 2

      # Each part is a city/team name, possibly multi-word ("new orleans", "los angeles l")
      # Clean up trailing single letters used for disambiguation (e.g., "los angeles l" for Lakers)
      parts.map { |p| p.strip.gsub(/\s+[a-z]\z/, "").strip }.reject(&:blank?)
    end

    # Layer 2: Crypto matching — match by asset + date + strike
    def match_crypto_market(candidates, poly_title, poly_end_date, series_info)
      title_lower = poly_title.downcase

      # Extract price threshold from Polymarket title
      poly_strike = extract_price_from_title(poly_title)
      return nil unless poly_strike

      log_debug("  Polymarket crypto strike: $#{poly_strike}")

      best_match = nil
      best_score = 0

      candidates.each do |market|
        parsed = @parser.parse(market["ticker"])
        next unless parsed

        score = 0.0

        # Strike matching
        if parsed[:strike] && parsed[:strike_type] == "greater"
          strike_diff_pct = ((parsed[:strike] - poly_strike) / poly_strike).abs
          if strike_diff_pct < 0.001  # Within 0.1%
            score += 0.5
          elsif strike_diff_pct < 0.01  # Within 1%
            score += 0.3
          else
            next  # Strike too different
          end
        else
          next  # No strike or wrong type
        end

        # Date matching
        if poly_end_date && parsed[:date]
          date_diff = (parsed[:date] - poly_end_date).abs
          if date_diff == 0
            score += 0.3
          elsif date_diff <= 1
            score += 0.15
          else
            next
          end
        else
          score += 0.1
        end

        # Keyword matching (bitcoin, ethereum, etc.)
        search_term = series_info.dig(:info, :search) || ""
        if search_term.present? && title_lower.include?(search_term.downcase)
          score += 0.1
        end

        if score > best_score
          best_score = score
          best_match = {
            ticker: market["ticker"],
            event_ticker: market["event_ticker"],
            title: [market["title"], market["subtitle"]].compact.join(" — "),
            method: "strike_match",
            confidence: [score, 1.0].min
          }
        end
      end

      best_match
    end

    # Extract team names mentioned in a Polymarket title
    # Returns array of team code matches, scoped to league if provided
    def extract_teams_from_title(title_lower, league: nil)
      found = []

      leagues_to_check = if league
                           { league => Kalshi::TickerParser::TEAMS_BY_LEAGUE[league] || {} }
                         else
                           Kalshi::TickerParser::TEAMS_BY_LEAGUE
                         end

      leagues_to_check.each do |_league_name, teams|
        teams.each do |code, names|
          names.each do |name|
            if title_lower.include?(name.downcase)
              found << code unless found.include?(code)
              break
            end
          end
        end
      end

      found
    end

    # Extract spread value from title like "by more than 5.5 points"
    def extract_spread_from_title(title)
      match = title.match(/(?:by|spread|margin)\s+(?:more\s+than\s+|over\s+|of\s+)?(\d+\.?\d*)\s*(?:points?|pts)?/i)
      match ? match[1].to_f : nil
    end

    # Extract total points value from title like "over 229.5 total points"
    def extract_total_from_title(title)
      match = title.match(/(?:over|under|total)\s+(\d+\.?\d*)\s*(?:total\s+)?(?:points?|pts)?/i)
      match ? match[1].to_f : nil
    end

    # Extract price/dollar value from title like "exceed $100,000" or "above 100000"
    def extract_price_from_title(title)
      # Match "$100,000" or "$100000" or "100,000" or "100000"
      match = title.match(/\$?([\d,]+(?:\.\d+)?)\s*(?:dollars?|usd)?/i)
      return nil unless match

      value = match[1].gsub(",", "").to_f
      # Filter out unreasonably small values (likely percentages or quantities, not prices)
      value > 100 ? value : nil
    end

    # Resolve which Polymarket outcome was traded by matching clob_token_id
    # against the market_data's clobTokenIds array to find the outcome name.
    # e.g., market has outcomes ["Rockets","Wizards"] and clobTokenIds ["token_a","token_b"],
    # trade used token_b → outcome is "Wizards".
    def resolve_traded_outcome(market_data, trade_data)
      return nil unless trade_data && market_data

      clob_token_id = trade_data[:clob_token_id]&.to_s
      return nil unless clob_token_id.present?

      outcomes = market_data["outcomes"]
      outcomes = JSON.parse(outcomes) if outcomes.is_a?(String)
      return nil unless outcomes.is_a?(Array)

      token_ids = market_data["clobTokenIds"]
      token_ids = JSON.parse(token_ids) if token_ids.is_a?(String)
      return nil unless token_ids.is_a?(Array)

      idx = token_ids.index(clob_token_id)
      return nil unless idx

      outcomes[idx]
    rescue JSON::ParserError
      nil
    end

    # Map a Polymarket outcome name (e.g., "Rockets") to a Kalshi team code (e.g., "HOU")
    # by searching the TickerParser's team name database.
    def resolve_outcome_to_team_code(outcome_name, series_info)
      return nil unless outcome_name.present?

      league = series_info.dig(:info, :sport)
      outcome_lower = outcome_name.downcase

      leagues_to_check = if league
                           { league => Kalshi::TickerParser::TEAMS_BY_LEAGUE[league] || {} }
                         else
                           Kalshi::TickerParser::TEAMS_BY_LEAGUE
                         end

      leagues_to_check.each do |_league_name, teams|
        teams.each do |code, names|
          return code if names.any? { |n| n.downcase == outcome_lower }
        end
      end

      nil
    end

    # Parse team codes from a Polymarket event slug.
    # Slug format for sports: "{sport}-{away}-{home}-{date}"
    # e.g., "nba-hou-was-2026-03-02" → ["HOU", "WAS"]
    def parse_team_codes_from_slug(slug)
      return [] unless slug.present?

      parts = slug.to_s.downcase.split("-")
      # Expect at least: sport, team1, team2, year, month, day (6 parts)
      return [] unless parts.length >= 6

      sport = parts[0]
      return [] unless %w[nba nfl nhl mlb].include?(sport)

      [parts[1].upcase, parts[2].upcase]
    end

    def parse_date_safe(date_str)
      return nil unless date_str.present?
      Date.parse(date_str.to_s)
    rescue ArgumentError, TypeError
      nil
    end

    def finalize_result(result, start_time)
      result[:duration_seconds] = (Time.current - start_time).round(3)
      result
    end

    def log_debug(message)
      Rails.logger.debug("Kalshi::MarketMapper: #{message}") if @debug
    end
  end
end
