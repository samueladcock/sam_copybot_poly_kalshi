module Kalshi
  class Client
    include HTTParty
    base_uri "https://api.elections.kalshi.com/trade-api/v2"
    default_timeout 10

    def initialize(debug: false)
      @debug = debug
    end

    # Search markets with filters
    # Returns { markets: [...], cursor: "..." }
    def get_markets(status: nil, event_ticker: nil, series_ticker: nil, tickers: nil, limit: 100, cursor: nil)
      query = { limit: limit }
      query[:status] = status if status
      query[:event_ticker] = event_ticker if event_ticker
      query[:series_ticker] = series_ticker if series_ticker
      query[:tickers] = tickers if tickers
      query[:cursor] = cursor if cursor

      response = self.class.get("/markets", query: query)

      unless response.success?
        log_debug("Markets API error: #{response.code} - #{response.body}")
        return { "markets" => [], "cursor" => nil }
      end

      response.parsed_response || { "markets" => [], "cursor" => nil }
    rescue => e
      Rails.logger.error("Kalshi::Client error fetching markets: #{e.message}")
      { "markets" => [], "cursor" => nil }
    end

    # Get a single market by ticker
    def get_market(ticker)
      response = self.class.get("/markets/#{ticker}")

      unless response.success?
        log_debug("Market API error for #{ticker}: #{response.code}")
        return nil
      end

      parsed = response.parsed_response
      parsed.is_a?(Hash) ? (parsed["market"] || parsed) : nil
    rescue => e
      Rails.logger.error("Kalshi::Client error fetching market #{ticker}: #{e.message}")
      nil
    end

    # Search events with filters
    def get_events(status: nil, series_ticker: nil, with_nested_markets: false, limit: 100, cursor: nil)
      query = { limit: limit }
      query[:status] = status if status
      query[:series_ticker] = series_ticker if series_ticker
      query[:with_nested_markets] = true if with_nested_markets
      query[:cursor] = cursor if cursor

      response = self.class.get("/events", query: query)

      unless response.success?
        log_debug("Events API error: #{response.code} - #{response.body}")
        return { "events" => [], "cursor" => nil }
      end

      response.parsed_response || { "events" => [], "cursor" => nil }
    rescue => e
      Rails.logger.error("Kalshi::Client error fetching events: #{e.message}")
      { "events" => [], "cursor" => nil }
    end

    # List all series (optionally filtered by category)
    # Returns array of { "ticker", "title", "category", "tags", ... }
    def list_series(category: nil)
      query = {}
      query[:category] = category if category

      response = self.class.get("/series", query: query)

      unless response.success?
        log_debug("Series API error: #{response.code} - #{response.body}")
        return []
      end

      response.parsed_response["series"] || []
    rescue => e
      Rails.logger.error("Kalshi::Client error fetching series: #{e.message}")
      []
    end

    # Get orderbook for a market
    def get_orderbook(ticker)
      response = self.class.get("/markets/#{ticker}/orderbook")

      unless response.success?
        log_debug("Orderbook API error for #{ticker}: #{response.code}")
        return nil
      end

      response.parsed_response
    rescue => e
      Rails.logger.error("Kalshi::Client error fetching orderbook for #{ticker}: #{e.message}")
      nil
    end

    private

    def log_debug(message)
      Rails.logger.debug("Kalshi::Client: #{message}") if @debug
    end
  end
end
