module Kalshi
  class MarketMapper
    # Maps known sport slug prefixes to Kalshi series prefixes for direct resolution.
    # Unknown prefixes fall through to dynamic discovery, which still benefits from
    # structural slug matching (team codes + date) when the slug follows the pattern.
    SPORT_PREFIX = {
      "nba" => "KXNBA",
      "nfl" => "KXNFL",
      "nhl" => "KXNHL",
      "mlb" => "KXMLB",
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
        kalshi_side: "yes",
        match_method: nil,
        confidence: 0.0,
        candidate_count: 0,
        error: nil
      }

      poly_title = market_data["question"] || market_data["title"] || ""
      poly_category = market_data["category"] || ""
      poly_slug = market_data["eventSlug"] || market_data["event_slug"] || market_data["slug"] || ""
      poly_end_date = parse_date_safe(market_data["endDate"] || market_data["gameStartTime"])

      log_debug("Attempting to map Polymarket market: #{poly_title}")
      log_debug("  Category: #{poly_category}, Slug: #{poly_slug}, End date: #{poly_end_date}")

      # Step 1: Determine which Kalshi series to search
      series_info = resolve_series(poly_title, poly_slug)

      # Fallback: dynamic series discovery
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

      # Step 2+3: Match based on market type
      # Sports paths try ticker-based matching first, then event-based text matching as fallback.
      match = nil

      case series_info[:type]
      when :game_winner, :spread, :total, :map_winner
        candidates = fetch_candidates(series_info[:series_tickers])
        result[:candidate_count] = candidates.length
        if candidates.any?
          log_debug("  Found #{candidates.length} candidate Kalshi markets")
          match = match_sports_market(candidates, poly_title, poly_end_date, series_info, poly_slug, market_data, trade_data)
        end
        unless match
          log_debug("  Ticker-based match failed, trying event-based text matching...")
          match = match_via_events(series_info, poly_title, poly_end_date, market_data, trade_data, poly_slug)
        end
      when :crypto_price
        candidates = fetch_candidates(series_info[:series_tickers])
        result[:candidate_count] = candidates.length
        if candidates.any?
          log_debug("  Found #{candidates.length} candidate Kalshi markets")
          match = match_crypto_market(candidates, poly_title, poly_end_date, series_info)
        end
      when :dynamic
        if parse_team_codes_from_slug(poly_slug).length >= 2
          candidates = fetch_candidates(series_info[:series_tickers])
          result[:candidate_count] = candidates.length
          if candidates.any?
            log_debug("  Found #{candidates.length} candidate Kalshi markets")
            match = match_sports_market(candidates, poly_title, poly_end_date, series_info, poly_slug, market_data, trade_data)
          end
          unless match
            log_debug("  Ticker-based match failed, trying event-based text matching...")
            match = match_via_events(series_info, poly_title, poly_end_date, market_data, trade_data, poly_slug)
          end
        end
        unless match
          candidates ||= fetch_candidates(series_info[:series_tickers])
          result[:candidate_count] = candidates.length
          if candidates.any?
            log_debug("  Found #{candidates.length} candidate Kalshi markets")
            match = match_dynamic(candidates, poly_title, poly_end_date, poly_slug)
          end
        end
      end

      if match && match[:confidence] >= 0.99
        result[:candidate_count] = match.delete(:candidate_count) if match[:candidate_count]
        result[:matched] = true
        result[:kalshi_ticker] = match[:ticker]
        result[:kalshi_event_ticker] = match[:event_ticker]
        result[:kalshi_title] = match[:title]
        result[:kalshi_side] = resolve_kalshi_side(series_info, market_data, trade_data)
        result[:match_method] = match[:method]
        result[:confidence] = match[:confidence]
        log_debug("  MATCH FOUND: #{match[:ticker]} (#{match[:method]}, confidence: #{match[:confidence]}, side: #{result[:kalshi_side]})")
      else
        reason = match ? "confidence #{match[:confidence]} below 0.99 threshold" : "no candidate matched"
        result[:error] = "No matching Kalshi market: #{reason}"
        result[:confidence] = match[:confidence] if match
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

    # Layer 1: Resolve which Kalshi series to search.
    #
    # Structured slugs: slug prefix → KX{PREFIX} + market type suffix.
    #   Known prefixes (SPORT_PREFIX) get direct mapping.
    #   Unknown prefixes with team codes construct KX{PREFIX}GAME automatically
    #   (matches Kalshi's naming convention: KXLOLGAME, KXCS2GAME, etc.)
    # Crypto: title keyword detection → KX series ticker.
    def resolve_series(poly_title, poly_slug)
      slug_parts = poly_slug.to_s.downcase.split("-")
      slug_prefix = slug_parts.first.to_s
      title_lower = poly_title.downcase

      # Known sports: slug prefix → Kalshi series prefix + inferred market type
      if SPORT_PREFIX.key?(slug_prefix)
        prefix = SPORT_PREFIX[slug_prefix]
        market_type = infer_market_type(poly_title, poly_slug)
        return nil unless market_type  # Unrecognized slug suffix — skip

        suffix = case market_type
                 when :spread     then "SPREAD"
                 when :total      then "TOTAL"
                 when :map_winner then "MAP"
                 else                  "GAME"
                 end

        return {
          series_tickers: ["#{prefix}#{suffix}"],
          type: market_type,
          info: { sport: slug_prefix, game_number: extract_game_number(poly_slug) }
        }
      end

      # Any structured slug with team codes: construct series ticker from slug prefix.
      # e.g., slug "lol-jdg-blg-2026-03-04" → series "KXLOLGAME"
      if parse_team_codes_from_slug(poly_slug).length >= 2
        prefix = "KX#{slug_prefix.upcase}"
        market_type = infer_market_type(poly_title, poly_slug)
        return nil unless market_type  # Unrecognized slug suffix — skip

        suffix = case market_type
                 when :spread     then "SPREAD"
                 when :total      then "TOTAL"
                 when :map_winner then "MAP"
                 else                  "GAME"
                 end

        return {
          series_tickers: ["#{prefix}#{suffix}"],
          type: market_type,
          info: { sport: slug_prefix, game_number: extract_game_number(poly_slug) }
        }
      end

      # Crypto: title keyword detection
      crypto_map = { "bitcoin" => "KXBTC", "ethereum" => "KXETH", "solana" => "KXSOL" }
      crypto_map.each do |keyword, ticker|
        if title_lower.include?(keyword)
          return {
            series_tickers: [ticker],
            type: :crypto_price,
            info: { search: keyword }
          }
        end
      end

      nil
    end

    # Infer the market type from Polymarket slug and title.
    # Slug is the most reliable signal (e.g., "nba-bkn-por-2026-03-23-total-220pt5").
    # Title is a fallback (e.g., "Spread: Warriors (-2.5)", "O/U 220.5").
    #
    # Returns :spread, :total, :map_winner, :game_winner, or nil if the slug
    # has an unrecognized suffix we don't know how to map.
    def infer_market_type(title, slug = "")
      slug_lower = slug.to_s.downcase

      # Extract content after the date (YYYY-MM-DD) in the slug
      slug_suffix = slug_lower.match(/-\d{4}-\d{2}-\d{2}(?:-(.+))?\z/)&.then { |m| m[1] }

      # If there's a suffix after the date, it must be a recognized pattern.
      # Known: "spread-...", "total-...", "game1/map2", or a short outcome code (2-5 chars).
      if slug_suffix.present?
        return :spread     if slug_suffix.start_with?("spread")
        return :total      if slug_suffix.start_with?("total")
        return :map_winner if slug_suffix.match?(/\A(game|map)\d+\z/)
        # Short trailing code (e.g., "mac") is an outcome code — treat as game_winner
        return :game_winner if slug_suffix.match?(/\A[a-z]{2,5}\z/)
        # Unrecognized suffix — skip to avoid incorrect mapping
        return nil
      end

      # No suffix after date — check title for type clues
      lower = title.downcase
      return :spread if lower.match?(/\b(spread|by\s+more\s+than|margin)\b/)
      return :total  if lower.match?(/\b(o\/u|over\/under|total\s+points|over\s+\d|under\s+\d)\b/)
      return :map_winner if lower.match?(/\b(game\s+\d+|map\s+\d+)\s+winner\b/i)
      :game_winner
    end

    # Extract the game/map number from a Polymarket slug.
    # e.g., "dota2-ty-ts8-2026-03-26-game1" → 1
    def extract_game_number(slug)
      match = slug.to_s.match(/(?:game|map)(\d+)\z/i)
      match ? match[1].to_i : nil
    end

    # Dynamic series discovery fallback for Layer 1.
    # Fetches the full Kalshi series list (cached 1 hour), then fuzzy-matches
    # using the slug's first keyword and Polymarket title words.
    #
    # Returns the same shape as resolve_series, or nil if nothing scores.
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

    # Layer 2: Sports matching using slug team codes vs parsed Kalshi ticker codes.
    #
    # Matching relies on:
    #   1. Slug team codes — e.g., slug "nba-hou-was-2026-03-02" → ["HOU","WAS"]
    #      Both codes must appear in the Kalshi ticker's parsed teams.
    #   2. Date matching — parsed date from Kalshi ticker vs Polymarket end date.
    #   3. Spread/total value matching — numeric values from title vs ticker.
    #
    # Falls through to event-based text matching (match_via_events) when this fails.
    def match_sports_market(candidates, poly_title, poly_end_date, series_info, poly_slug = "", market_data = {}, trade_data = {})
      poly_lower = poly_title.downcase
      slug_team_codes = parse_team_codes_from_slug(poly_slug)

      # Pre-filter: when we have slug team codes, only consider candidates matching BOTH teams.
      if slug_team_codes.length >= 2
        slug_filtered = candidates.select do |market|
          parsed = @parser.parse(market["ticker"])
          next false unless parsed&.dig(:teams)&.length&.>=(2)
          kalshi_teams = parsed[:teams].map(&:upcase)
          slug_team_codes.all? { |code| kalshi_teams.any? { |kt| team_code_matches?(code, kt) } }
        end

        if slug_filtered.any?
          log_debug("  Slug pre-filter: #{slug_filtered.length} candidates match both teams #{slug_team_codes.inspect} (from #{candidates.length} total)")
          candidates = slug_filtered
        else
          log_debug("  Slug pre-filter: no candidates match both teams #{slug_team_codes.inspect}, falling back to all #{candidates.length}")
        end
      end

      # Outcome filter: for game_winner and map_winner, narrow to the contract for the traded team.
      if %i[game_winner map_winner].include?(series_info[:type])
        outcome_code = resolve_traded_team_code(market_data, trade_data, slug_team_codes)
        if outcome_code
          log_debug("  Outcome team code: #{outcome_code} (positional match from clob_token_id)")
          outcome_filtered = candidates.select do |market|
            parsed = @parser.parse(market["ticker"])
            # game_winner: outcome is "TS". map_winner: outcome_raw is "1-TS".
            kalshi_team = parsed[:outcome]&.upcase ||
              parsed[:outcome_raw]&.match(/-([A-Z0-9]+)\z/)&.then { |m| m[1] }
            next false unless kalshi_team
            team_code_matches?(outcome_code, kalshi_team)
          end

          if outcome_filtered.any?
            log_debug("  Outcome filter: #{outcome_filtered.length} candidates match outcome #{outcome_code} (from #{candidates.length})")
            candidates = outcome_filtered
          else
            log_debug("  Outcome filter: no candidates match outcome #{outcome_code}, falling back to #{candidates.length}")
          end
        end
      end

      # Extract spread/total value from Polymarket slug + title
      poly_spread = extract_spread_from_title(poly_title, poly_slug) if series_info[:type] == :spread
      poly_total = extract_total_from_title(poly_title, poly_slug) if series_info[:type] == :total

      # For spreads, determine which team the spread is for from the slug.
      # Slug format: "...-spread-home-5pt5" or "...-spread-away-2pt5"
      # "home" = slug_team_codes[1], "away" = slug_team_codes[0]
      spread_team_code = nil
      if series_info[:type] == :spread && slug_team_codes.length >= 2
        slug_lower = poly_slug.to_s.downcase
        if slug_lower.include?("-spread-home-")
          spread_team_code = slug_team_codes[1]
        elsif slug_lower.include?("-spread-away-")
          spread_team_code = slug_team_codes[0]
        end
        log_debug("  Spread team code: #{spread_team_code}") if spread_team_code
      end

      best_match = nil
      best_score = 0

      candidates.each do |market|
        parsed = @parser.parse(market["ticker"])
        next unless parsed

        score = 0.0

        # --- Team matching: slug codes when available (0.40) ---
        slug_codes_matched = false
        if slug_team_codes.length >= 2 && parsed[:teams]&.length&.>=(2)
          kalshi_teams = parsed[:teams].map(&:upcase)
          matched = slug_team_codes.count { |code| kalshi_teams.any? { |kt| team_code_matches?(code, kt) } }
          if matched >= 2
            score += 0.40
            slug_codes_matched = true
          end
        end

        # --- Title overlap: fallback when slug codes don't match (up to ~0.30) ---
        unless slug_codes_matched
          kalshi_title_lower = (market["title"] || "").downcase
          poly_words = poly_lower.gsub(/[^a-z0-9\s]/, " ").split.reject { |w| w.length < 3 }.uniq
          kalshi_words = kalshi_title_lower.gsub(/[^a-z0-9\s]/, " ").split.reject { |w| w.length < 3 }.uniq
          common = poly_words & kalshi_words
          if poly_words.any?
            score += (common.length.to_f / poly_words.length) * 0.25
          end

          kalshi_sub = (market["yes_sub_title"] || "").downcase.strip
          if kalshi_sub.present? && kalshi_sub.length >= 3 && poly_lower.include?(kalshi_sub)
            score += 0.10
          end
        end

        # --- Date matching (0.30) ---
        # Adjacent day (diff=1) is common due to UTC timezone drift and gets near-full credit
        # when slug codes already confirm the right game.
        if poly_end_date && parsed[:date]
          date_diff = (parsed[:date] - poly_end_date).abs
          if date_diff == 0
            score += 0.30
          elsif date_diff <= 1 && slug_codes_matched
            score += 0.29
          else
            next
          end
        elsif slug_codes_matched
          score += 0.05
        else
          next
        end

        # --- Type-specific matching (0.30) ---
        # Kalshi tickers truncate spread/total by 0.5 (BOS8 = 8.5, 229 = 229.5).
        # Add 0.5 back before comparing.
        case series_info[:type]
        when :spread
          next unless poly_spread && parsed[:spread]
          kalshi_spread = parsed[:spread] + 0.5
          next unless (poly_spread - kalshi_spread).abs < 0.5
          # Verify the spread is for the correct team (e.g., DET3 not NOP3)
          if spread_team_code && parsed[:outcome]
            next unless parsed[:outcome].upcase == spread_team_code
          end
          score += 0.30
        when :total
          next unless poly_total && parsed[:total]
          kalshi_total = parsed[:total] + 0.5
          if (poly_total - kalshi_total).abs < 0.5
            score += 0.30
          else
            next
          end
        when :game_winner
          score += 0.30
        when :map_winner
          # Match the game/map number from the slug against the Kalshi ticker.
          # Kalshi MAP tickers have outcome_raw like "1-TS" (map 1, Team Spirit).
          poly_game_num = series_info.dig(:info, :game_number)
          kalshi_game_num = parsed[:outcome_raw]&.match(/\A(\d+)-/)&.then { |m| m[1].to_i }
          next unless poly_game_num && kalshi_game_num && poly_game_num == kalshi_game_num
          score += 0.30
        end

        method = slug_codes_matched ? "slug_team_codes" : "date_match"

        if score > best_score
          best_score = score
          best_match = {
            ticker: market["ticker"],
            event_ticker: market["event_ticker"],
            title: [market["title"], market["yes_sub_title"], market["no_sub_title"]].compact.uniq.join(" — "),
            method: method,
            confidence: score.round(2)
          }
        end
      end

      best_match
    end

    # Fetch Kalshi events with nested markets for given series tickers.
    def fetch_events_with_markets(series_tickers)
      all_events = []

      series_tickers.each do |series_ticker|
        response = @client.get_events(series_ticker: series_ticker, status: "open", with_nested_markets: true)
        events = response["events"] || []
        all_events.concat(events)
      end

      all_events
    rescue => e
      Rails.logger.error("Kalshi::MarketMapper error fetching events: #{e.message}")
      []
    end

    # Phase 1: Match a Kalshi event against Polymarket data using text similarity + date proximity.
    #
    # Scores each event on:
    #   - Title word overlap (up to 0.40): normalized overlap between Kalshi title+sub_title
    #     and Poly question+groupItemTitle
    #   - Date match — same day (0.30), adjacent day (0.15), >1 day (skip)
    #
    # Max event score: 0.70 (Phase 2 contract selection adds up to 0.30 → total 1.0)
    # Returns { event:, confidence: } for the best match above 0.40 threshold, or nil.
    def match_event(events, poly_title, poly_end_date, market_data)
      poly_text = [
        poly_title,
        market_data["groupItemTitle"]
      ].compact.join(" ").downcase
      poly_words = poly_text.gsub(/[^a-z0-9\s]/, " ").split.reject { |w| w.length < 2 }.uniq

      best_event = nil
      best_score = 0.0

      events.each do |event|
        score = 0.0

        # Title word overlap (up to 0.40)
        event_text = [event["title"], event["sub_title"]].compact.join(" ").downcase
        event_words = event_text.gsub(/[^a-z0-9\s]/, " ").split.reject { |w| w.length < 2 }.uniq

        if poly_words.any? && event_words.any?
          shorter, longer = [poly_words, event_words].sort_by(&:length)
          common = shorter & longer
          overlap = common.length.to_f / shorter.length
          score += overlap * 0.40
        end

        # Date matching (up to 0.30)
        event_markets = event["markets"] || []
        event_date = nil
        if event_markets.any?
          event_date = parse_date_safe(
            event_markets.first["expected_expiration_time"] || event_markets.first["close_time"]
          )
        end

        poly_date = poly_end_date || parse_date_safe(market_data["gameStartTime"])

        if poly_date && event_date
          date_diff = (event_date - poly_date).abs
          if date_diff == 0
            score += 0.30
          elsif date_diff <= 1
            score += 0.15
          else
            next # Hard filter: date too far off
          end
        end

        log_debug("    Event '#{event['title']}' score: #{score.round(3)}")

        if score > best_score
          best_score = score
          best_event = { event: event, confidence: score }
        end
      end

      return nil unless best_event && best_score >= 0.40

      log_debug("  Best event match: '#{best_event[:event]['title']}' (confidence: #{best_score.round(3)})")
      best_event
    end

    # Phase 2: Select the specific contract within an event's markets.
    #
    # For game_winner: matches traded outcome name against yes_sub_title.
    # For spread/total: matches numeric values from title.
    #
    # Returns { ticker:, event_ticker:, title:, confidence_delta: } or nil.
    def select_contract(markets, poly_title, market_data, trade_data, series_info, poly_slug = "")
      outcome_name = resolve_traded_outcome_name(market_data, trade_data)
      log_debug("  Resolved traded outcome name: #{outcome_name.inspect}")

      best_match = nil
      best_delta = 0.0

      markets.each do |market|
        sub_title = (market["yes_sub_title"] || "").strip
        delta = 0.0

        case series_info[:type]
        when :game_winner, :map_winner
          next if sub_title.blank?
          lower_sub = sub_title.downcase

          if outcome_name
            lower_outcome = outcome_name.downcase
            if lower_sub == lower_outcome
              delta = 0.30
            elsif lower_sub.include?(lower_outcome) || lower_outcome.include?(lower_sub)
              delta = 0.25
            elsif synonyms_match?(lower_outcome, lower_sub)
              delta = 0.25
            else
              next
            end
          else
            # Fallback: extract subject from title/groupItemTitle
            subject = extract_subject_from_title(poly_title, market_data)
            if subject
              lower_subject = subject.downcase
              if lower_sub.include?(lower_subject) || lower_subject.include?(lower_sub)
                delta = 0.20
              else
                next
              end
            else
              next
            end
          end
        when :spread
          poly_spread = extract_spread_from_title(poly_title, poly_slug)
          kalshi_spread = extract_spread_from_title(market["title"] || "")
          next unless poly_spread && kalshi_spread
          if (poly_spread - kalshi_spread).abs < 0.5
            delta = 0.30
          else
            next
          end
        when :total
          poly_total = extract_total_from_title(poly_title, poly_slug)
          kalshi_total = extract_total_from_title(market["title"] || "")
          if poly_total && kalshi_total && (poly_total - kalshi_total).abs < 0.5
            delta = 0.30
          else
            next
          end
        end

        if delta > best_delta
          best_delta = delta
          best_match = {
            ticker: market["ticker"],
            event_ticker: market["event_ticker"],
            title: [market["title"], market["yes_sub_title"], market["no_sub_title"]].compact.uniq.join(" — "),
            confidence_delta: delta
          }
        end
      end

      best_match
    end

    # Orchestrator: event-based matching pipeline.
    # Fetches events → matches event (Phase 1) → selects contract (Phase 2).
    def match_via_events(series_info, poly_title, poly_end_date, market_data, trade_data, poly_slug)
      events = fetch_events_with_markets(series_info[:series_tickers])
      log_debug("  Fetched #{events.length} events with nested markets")

      return nil if events.empty?

      # Phase 1: Match event by text + date
      event_result = match_event(events, poly_title, poly_end_date, market_data)
      return nil unless event_result

      event = event_result[:event]
      event_confidence = event_result[:confidence]
      event_markets = event["markets"] || []

      return nil if event_markets.empty?

      # Phase 2: Select specific contract
      contract = select_contract(event_markets, poly_title, market_data, trade_data, series_info, poly_slug)

      if contract
        total_confidence = (event_confidence + contract[:confidence_delta]).round(2)
        {
          ticker: contract[:ticker],
          event_ticker: contract[:event_ticker] || event["event_ticker"],
          title: contract[:title],
          method: "event_text_match",
          confidence: [total_confidence, 1.0].min,
          candidate_count: event_markets.length
        }
      else
        log_debug("  No specific contract selected within matched event '#{event['title']}'")
        nil
      end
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

    # Extract spread value from title or slug.
    # Title formats: "by more than 5.5 points", "Spread: Warriors (-2.5)", "wins by over 2.5"
    # Slug format: "nba-gsw-dal-2026-03-23-spread-away-2pt5" (2pt5 = 2.5)
    def extract_spread_from_title(title, slug = "")
      # Try slug first (most reliable): "...-spread-away-2pt5" or "...-spread-home-13pt5"
      slug_match = slug.to_s.match(/spread-(?:home|away)-(\d+)pt(\d+)/i)
      return "#{slug_match[1]}.#{slug_match[2]}".to_f if slug_match

      # Title: "Spread: Warriors (-2.5)" or "Spread -2.5"
      match = title.match(/spread[:\s]+.*?[-\(](\d+\.?\d*)/i)
      return match[1].to_f if match

      # Title: "by more than 5.5 points", "wins by over 2.5"
      match = title.match(/(?:by|margin)\s+(?:more\s+than\s+|over\s+|of\s+)?(\d+\.?\d*)\s*(?:points?|pts)?/i)
      return match[1].to_f if match

      # Title: "wins by over 2.5 goals"
      match = title.match(/(?:over|by)\s+(\d+\.?\d*)\s*(?:goals?|points?|pts)?/i)
      match ? match[1].to_f : nil
    end

    # Extract total points value from title or slug.
    # Title formats: "over 229.5 total points", "O/U 220.5"
    # Slug format: "nba-bkn-por-2026-03-23-total-220pt5" (220pt5 = 220.5)
    def extract_total_from_title(title, slug = "")
      # Try slug first (most reliable): "...-total-220pt5"
      slug_match = slug.to_s.match(/total-(\d+)pt(\d+)/i)
      return "#{slug_match[1]}.#{slug_match[2]}".to_f if slug_match

      # Title: "O/U 220.5"
      match = title.match(/o\/u\s+(\d+\.?\d*)/i)
      return match[1].to_f if match

      # Title: "over 229.5 total points", "under 220.5"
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

    # Resolve which Kalshi team code was traded using positional matching.
    # The clob_token_id's index in clobTokenIds maps to the same index in slug_team_codes.
    #
    # e.g., slug "nba-det-cle-..." → slug_team_codes ["DET","CLE"]
    #        clobTokenIds ["token_a","token_b"], traded token_b → index 1 → "CLE"
    def resolve_traded_team_code(market_data, trade_data, slug_team_codes)
      return nil unless trade_data && market_data && slug_team_codes.length >= 2

      clob_token_id = trade_data[:clob_token_id]&.to_s
      return nil unless clob_token_id.present?

      token_ids = market_data["clobTokenIds"]
      token_ids = JSON.parse(token_ids) if token_ids.is_a?(String)
      return nil unless token_ids.is_a?(Array)

      idx = token_ids.index(clob_token_id)
      return nil unless idx && idx < slug_team_codes.length

      slug_team_codes[idx]
    rescue JSON::ParserError
      nil
    end

    # Resolve the traded outcome name using positional matching.
    # Maps clob_token_id index in clobTokenIds → same index in outcomes array.
    #
    # e.g., outcomes ["Cavaliers","Timberwolves"], clobTokenIds ["token_a","token_b"],
    #        traded token_b → index 1 → "Timberwolves"
    def resolve_traded_outcome_name(market_data, trade_data)
      return nil unless trade_data && market_data

      clob_token_id = trade_data[:clob_token_id]&.to_s
      return nil unless clob_token_id.present?

      token_ids = market_data["clobTokenIds"]
      token_ids = JSON.parse(token_ids) if token_ids.is_a?(String)
      return nil unless token_ids.is_a?(Array)

      outcomes = market_data["outcomes"]
      outcomes = JSON.parse(outcomes) if outcomes.is_a?(String)
      return nil unless outcomes.is_a?(Array)

      idx = token_ids.index(clob_token_id)
      return nil unless idx && idx < outcomes.length

      outcomes[idx]
    rescue JSON::ParserError
      nil
    end

    # Determine the Kalshi side (yes/no) based on the traded Polymarket outcome.
    #
    # Kalshi total contracts are binary: YES = Over, NO = Under.
    # For game_winner and spread, we match the correct team's contract so side is always "yes".
    def resolve_kalshi_side(series_info, market_data, trade_data)
      outcome_name = resolve_traded_outcome_name(market_data, trade_data)
      return "yes" unless outcome_name

      case series_info&.dig(:type)
      when :total
        outcome_name.downcase == "under" ? "no" : "yes"
      else
        "yes"
      end
    end

    # Extract the subject (team/player name) from a Polymarket title.
    # Prefers groupItemTitle; falls back to regex extraction.
    def extract_subject_from_title(poly_title, market_data)
      group_title = market_data["groupItemTitle"]
      return group_title if group_title.present?

      match = poly_title.match(/Will\s+(.+?)\s+(?:win|beat)/i)
      match ? match[1].strip : nil
    end

    # Check if a slug team code matches a Kalshi ticker team code.
    # Polymarket slugs use variable-length codes (e.g., "TB", "MIN") while Kalshi
    # tickers always use 3-letter codes (e.g., "TBL", "MIN"). Allows prefix matching
    # in either direction so "TB" matches "TBL".
    def team_code_matches?(slug_code, ticker_code)
      slug_code == ticker_code || ticker_code.start_with?(slug_code) || slug_code.start_with?(ticker_code)
    end

    # Check if two outcome names are synonyms (e.g., "tie" and "draw").
    def synonyms_match?(a, b)
      tie_synonyms = %w[tie draw]
      tie_synonyms.include?(a) && tie_synonyms.include?(b)
    end

    # Parse team codes from a Polymarket event slug.
    # Locates the YYYY-MM-DD date within the slug, then extracts the two parts before it
    # as team codes. Handles trailing segments (e.g., outcome codes) after the date.
    #
    # e.g., "nba-hou-was-2026-03-02"     → ["HOU", "WAS"]
    #        "lol-jdg-blg-2026-03-04"     → ["JDG", "BLG"]
    #        "epl-mac-not-2026-03-04-mac" → ["MAC", "NOT"]
    def parse_team_codes_from_slug(slug)
      return [] unless slug.present?

      parts = slug.to_s.downcase.split("-")
      return [] unless parts.length >= 6

      # Find the 4-digit year to anchor the date
      year_idx = parts.index { |p| p.match?(/\A\d{4}\z/) }
      return [] unless year_idx && year_idx >= 3

      # Validate month and day follow the year
      month, day = parts[year_idx + 1], parts[year_idx + 2]
      return [] unless month&.match?(/\A\d{2}\z/) && day&.match?(/\A\d{2}\z/)

      # Team codes are the two parts immediately before the year
      team1, team2 = parts[year_idx - 2], parts[year_idx - 1]
      return [] unless team1.match?(/\A[a-z0-9]{2,5}\z/) && team2.match?(/\A[a-z0-9]{2,5}\z/)

      [team1.upcase, team2.upcase]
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
