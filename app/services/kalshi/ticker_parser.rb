module Kalshi
  class TickerParser
    # Series prefix → league mapping
    SERIES_LEAGUE = {
      "KXNBA" => "nba", "KXNFL" => "nfl", "KXNHL" => "nhl", "KXMLB" => "mlb",
    }.freeze

    MONTH_MAP = {
      "JAN" => 1, "FEB" => 2, "MAR" => 3, "APR" => 4,
      "MAY" => 5, "JUN" => 6, "JUL" => 7, "AUG" => 8,
      "SEP" => 9, "OCT" => 10, "NOV" => 11, "DEC" => 12
    }.freeze

    # Parse a Kalshi ticker into structured components
    #
    # Examples:
    #   "KXNBAGAME-26MAR03PHXSAC-SAC"  → { series: "KXNBAGAME", date: 2026-03-03, teams: ["PHX","SAC"], outcome: "SAC" }
    #   "KXBTC-25FEB28-T100000"         → { series: "KXBTC", date: 2025-02-28, strike: 100000.0, strike_type: "greater" }
    #   "KXNBASPREAD-26MAR01NOPLAC-LAC11" → { series: "KXNBASPREAD", date: 2026-03-01, teams: ["NOP","LAC"], outcome: "LAC", spread: 11.0 }
    #   "KXNBATOTAL-26MAR01NOPLAC-229"  → { series: "KXNBATOTAL", date: 2026-03-01, teams: ["NOP","LAC"], total: 229.0 }
    def parse(ticker)
      return nil unless ticker.is_a?(String) && ticker.present?

      parts = ticker.split("-")
      return nil if parts.length < 2

      series = parts[0]
      date_and_teams_part = parts[1]
      strike_parts = parts[2..] || []
      strike_str = strike_parts.join("-")

      result = { series: series, raw_ticker: ticker }

      # Parse strike/outcome first — the outcome is needed to disambiguate team codes
      strike_info = parse_strike(strike_str, series)
      result.merge!(strike_info) if strike_info

      # Parse date + optional teams from second segment
      date_info = parse_date_and_teams(date_and_teams_part, outcome_hint: result[:outcome])
      result.merge!(date_info) if date_info

      result
    end

    # Determine which league a series belongs to
    def league_for_series(series)
      SERIES_LEAGUE.each do |prefix, league|
        return league if series&.start_with?(prefix)
      end
      nil
    end

    private

    # Parse "26MAR03PHXSAC" → { date: Date, teams: ["PHX", "SAC"] }
    # Or    "26MAR03TBMIN"  → { date: Date, teams: ["TB", "MIN"] }  (2+3 letter codes)
    # Or    "25FEB28"        → { date: Date }
    def parse_date_and_teams(str, outcome_hint: nil)
      return nil unless str.present?

      # Match: 2-digit year, 3-letter month, 2-digit day, optional hour, optional team codes
      match = str.match(/\A(\d{2})([A-Z]{3})(\d{2})(\d{2})?([A-Z]*)\z/)
      return nil unless match

      year = 2000 + match[1].to_i
      month_str = match[2]
      day = match[3].to_i
      hour = match[4]&.to_i
      team_str = match[5]

      month = MONTH_MAP[month_str]
      return nil unless month

      result = {}

      begin
        result[:date] = Date.new(year, month, day)
        result[:hour] = hour if hour
      rescue ArgumentError
        return nil
      end

      # Extract team codes from remaining string.
      # Standard format: two 3-letter codes (e.g., "PHXSAC" → ["PHX","SAC"]).
      # Some sports use 2-letter codes (e.g., "TBMIN" → ["TB","MIN"]).
      # For 4-5 char strings, use the outcome hint to find the correct split.
      if team_str.present?
        if team_str.length >= 6
          teams = team_str.scan(/[A-Z]{3}/)
          result[:teams] = teams if teams.length >= 2
        elsif team_str.length >= 4
          result[:teams] = split_team_codes(team_str, outcome_hint)
        end
      end

      result
    end

    # Split a concatenated team string (4-5 chars) into two team codes.
    # Uses the outcome hint (from ticker's 3rd segment) to pick the correct split
    # when ambiguous — e.g., "TBMIN" with outcome "TB" → ["TB","MIN"].
    def split_team_codes(team_str, outcome_hint)
      candidates = []
      [2, 3].each do |split|
        t1, t2 = team_str[0...split], team_str[split..]
        candidates << [t1, t2] if t1.length.between?(2, 3) && t2.length.between?(2, 3)
      end

      return nil if candidates.empty?
      return candidates.first if candidates.length == 1

      # Disambiguate: pick the split where the outcome matches one of the codes
      if outcome_hint
        match = candidates.find { |t1, t2| t1 == outcome_hint || t2 == outcome_hint }
        return match if match
      end

      candidates.first
    end

    # Parse strike/outcome portion of the ticker
    # "T100000"  → { strike: 100000.0, strike_type: "greater" }
    # "B75500"   → { strike: 75500.0, strike_type: "between" }  (floor of a bracket)
    # "SAC"      → { outcome: "SAC" }
    # "LAC11"    → { outcome: "LAC", spread: 11.0 }
    # "229"      → { total: 229.0 }
    def parse_strike(str, series)
      return nil unless str.present?

      result = {}

      # Threshold strike: T100000 or T75749.99
      if str.match?(/\AT[\d.]+\z/)
        result[:strike] = str[1..].to_f
        result[:strike_type] = "greater"
        return result
      end

      # Between/bracket strike: B75500
      if str.match?(/\AB[\d.]+\z/)
        result[:strike] = str[1..].to_f
        result[:strike_type] = "between"
        return result
      end

      # Sports total: pure number (for TOTAL series)
      if series&.include?("TOTAL") && str.match?(/\A[\d.]+\z/)
        result[:total] = str.to_f
        return result
      end

      # Sports spread: team code + number (e.g., "LAC11", "PHX5")
      if series&.include?("SPREAD")
        spread_match = str.match(/\A([A-Z]{3})(\d+(?:\.\d+)?)\z/)
        if spread_match
          result[:outcome] = spread_match[1]
          result[:spread] = spread_match[2].to_f
          return result
        end
      end

      # Team outcome: plain team code (e.g., "SAC", "PHX")
      if str.match?(/\A[A-Z]{2,4}\z/)
        result[:outcome] = str
        return result
      end

      # Player props or other complex formats — return raw
      result[:outcome_raw] = str unless str.empty?
      result.presence
    end
  end
end
