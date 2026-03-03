module Kalshi
  class TickerParser
    # League-specific team code maps. Keyed by league, then by Kalshi's 3-letter code.
    # Some codes overlap across leagues (DAL, DET, MIN, etc.) so we must be league-aware.
    TEAMS_BY_LEAGUE = {
      "nba" => {
        "ATL" => ["Atlanta Hawks", "Hawks"],
        "BOS" => ["Boston Celtics", "Celtics"],
        "BKN" => ["Brooklyn Nets", "Nets"],
        "CHA" => ["Charlotte Hornets", "Hornets"],
        "CHI" => ["Chicago Bulls", "Bulls"],
        "CLE" => ["Cleveland Cavaliers", "Cavaliers", "Cavs"],
        "DAL" => ["Dallas Mavericks", "Mavericks", "Mavs"],
        "DEN" => ["Denver Nuggets", "Nuggets"],
        "DET" => ["Detroit Pistons", "Pistons"],
        "GSW" => ["Golden State Warriors", "Warriors"],
        "HOU" => ["Houston Rockets", "Rockets"],
        "IND" => ["Indiana Pacers", "Pacers"],
        "LAC" => ["Los Angeles Clippers", "Clippers", "LA Clippers"],
        "LAL" => ["Los Angeles Lakers", "Lakers", "LA Lakers"],
        "MEM" => ["Memphis Grizzlies", "Grizzlies"],
        "MIA" => ["Miami Heat", "Heat"],
        "MIL" => ["Milwaukee Bucks", "Bucks"],
        "MIN" => ["Minnesota Timberwolves", "Timberwolves", "Wolves"],
        "NOP" => ["New Orleans Pelicans", "Pelicans"],
        "NYK" => ["New York Knicks", "Knicks"],
        "OKC" => ["Oklahoma City Thunder", "Thunder"],
        "ORL" => ["Orlando Magic", "Magic"],
        "PHI" => ["Philadelphia 76ers", "76ers", "Sixers"],
        "PHX" => ["Phoenix Suns", "Suns"],
        "POR" => ["Portland Trail Blazers", "Trail Blazers", "Blazers"],
        "SAC" => ["Sacramento Kings", "Kings"],
        "SAS" => ["San Antonio Spurs", "Spurs"],
        "TOR" => ["Toronto Raptors", "Raptors"],
        "UTA" => ["Utah Jazz", "Jazz"],
        "WAS" => ["Washington Wizards", "Wizards"],
      },
      "nfl" => {
        "ARI" => ["Arizona Cardinals", "Cardinals"],
        "BAL" => ["Baltimore Ravens", "Ravens"],
        "BUF" => ["Buffalo Bills", "Bills"],
        "CAR" => ["Carolina Panthers", "Panthers"],
        "CIN" => ["Cincinnati Bengals", "Bengals"],
        "DAL" => ["Dallas Cowboys", "Cowboys"],
        "DET" => ["Detroit Lions", "Lions"],
        "GBP" => ["Green Bay Packers", "Packers"],
        "HOU" => ["Houston Texans", "Texans"],
        "IND" => ["Indianapolis Colts", "Colts"],
        "JAX" => ["Jacksonville Jaguars", "Jaguars"],
        "KCC" => ["Kansas City Chiefs", "Chiefs"],
        "LVR" => ["Las Vegas Raiders", "Raiders"],
        "LAR" => ["Los Angeles Rams", "Rams", "LA Rams"],
        "MIA" => ["Miami Dolphins", "Dolphins"],
        "MIN" => ["Minnesota Vikings", "Vikings"],
        "NEP" => ["New England Patriots", "Patriots", "Pats"],
        "NOS" => ["New Orleans Saints", "Saints"],
        "NYG" => ["New York Giants", "Giants"],
        "NYJ" => ["New York Jets", "Jets"],
        "PHI" => ["Philadelphia Eagles", "Eagles"],
        "PIT" => ["Pittsburgh Steelers", "Steelers"],
        "SFN" => ["San Francisco 49ers", "49ers", "Niners"],
        "SEA" => ["Seattle Seahawks", "Seahawks"],
        "TBB" => ["Tampa Bay Buccaneers", "Buccaneers", "Bucs"],
        "TEN" => ["Tennessee Titans", "Titans"],
        "WAS" => ["Washington Commanders", "Commanders"],
      },
      "nhl" => {
        "ANA" => ["Anaheim Ducks", "Ducks"],
        "BOS" => ["Boston Bruins", "Bruins"],
        "BUF" => ["Buffalo Sabres", "Sabres"],
        "CGY" => ["Calgary Flames", "Flames"],
        "CAR" => ["Carolina Hurricanes", "Hurricanes"],
        "CHI" => ["Chicago Blackhawks", "Blackhawks"],
        "COL" => ["Colorado Avalanche", "Avalanche"],
        "CBJ" => ["Columbus Blue Jackets", "Blue Jackets"],
        "DAL" => ["Dallas Stars", "Stars"],
        "DET" => ["Detroit Red Wings", "Red Wings"],
        "EDM" => ["Edmonton Oilers", "Oilers"],
        "FLA" => ["Florida Panthers", "Panthers"],
        "LAK" => ["Los Angeles Kings", "Kings"],
        "MIN" => ["Minnesota Wild", "Wild"],
        "MTL" => ["Montreal Canadiens", "Canadiens", "Habs"],
        "NSH" => ["Nashville Predators", "Predators", "Preds"],
        "NJD" => ["New Jersey Devils", "Devils"],
        "NYI" => ["New York Islanders", "Islanders"],
        "NYR" => ["New York Rangers", "Rangers"],
        "OTT" => ["Ottawa Senators", "Senators"],
        "PHI" => ["Philadelphia Flyers", "Flyers"],
        "PIT" => ["Pittsburgh Penguins", "Penguins"],
        "SJS" => ["San Jose Sharks", "Sharks"],
        "SEA" => ["Seattle Kraken", "Kraken"],
        "STL" => ["St. Louis Blues", "Blues"],
        "TBL" => ["Tampa Bay Lightning", "Lightning"],
        "TOR" => ["Toronto Maple Leafs", "Maple Leafs", "Leafs"],
        "VAN" => ["Vancouver Canucks", "Canucks"],
        "VGK" => ["Vegas Golden Knights", "Golden Knights"],
        "WPG" => ["Winnipeg Jets", "Jets"],
        "WSH" => ["Washington Capitals", "Capitals", "Caps"],
      },
    }.freeze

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

      # Parse date + optional teams from second segment
      date_info = parse_date_and_teams(date_and_teams_part)
      result.merge!(date_info) if date_info

      # Parse strike/outcome from remaining segments
      strike_info = parse_strike(strike_str, series)
      result.merge!(strike_info) if strike_info

      result
    end

    # Get all known name variants for a team code, optionally scoped to a league.
    # If league is nil, returns names from all leagues for that code.
    def team_names(code, league: nil)
      code = code.to_s.upcase
      if league
        TEAMS_BY_LEAGUE.dig(league.to_s.downcase, code) || []
      else
        TEAMS_BY_LEAGUE.values.flat_map { |teams| teams[code] || [] }.uniq
      end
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
    # Or    "25FEB28"        → { date: Date }
    def parse_date_and_teams(str)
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

      # Extract team codes (3 letters each) from remaining string
      if team_str.present? && team_str.length >= 6
        teams = team_str.scan(/[A-Z]{3}/)
        result[:teams] = teams if teams.length >= 2
      end

      result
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
