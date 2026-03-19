module Kalshi
  class Client
    include HTTParty
    default_timeout 10

    ENVIRONMENTS = {
      "production" => "https://api.elections.kalshi.com/trade-api/v2",
      "demo" => "https://demo-api.kalshi.co/trade-api/v2"
    }.freeze

    # Initialize with optional authentication credentials.
    # Public endpoints (markets, events, series) work without credentials.
    # Authenticated endpoints (orders, balance, positions) require api_key + private_key_pem.
    # environment: "production" or "demo" (default: "production")
    def initialize(api_key: nil, private_key_pem: nil, environment: "production", debug: false)
      @api_key = api_key
      @private_key = OpenSSL::PKey::RSA.new(private_key_pem) if private_key_pem.present?
      @environment = environment
      @base_uri = ENVIRONMENTS[environment] || ENVIRONMENTS["production"]
      @debug = debug
    end

    def authenticated?
      @api_key.present? && @private_key.present?
    end

    # ── Public endpoints (no auth required) ──

    def get_markets(status: nil, event_ticker: nil, series_ticker: nil, tickers: nil, limit: 100, cursor: nil)
      query = { limit: limit }
      query[:status] = status if status
      query[:event_ticker] = event_ticker if event_ticker
      query[:series_ticker] = series_ticker if series_ticker
      query[:tickers] = tickers if tickers
      query[:cursor] = cursor if cursor

      response = request(:get, "/markets", query: query)

      unless response.success?
        log_debug("Markets API error: #{response.code} - #{response.body}")
        return { "markets" => [], "cursor" => nil }
      end

      response.parsed_response || { "markets" => [], "cursor" => nil }
    rescue => e
      Rails.logger.error("Kalshi::Client error fetching markets: #{e.message}")
      { "markets" => [], "cursor" => nil }
    end

    def get_market(ticker)
      response = request(:get, "/markets/#{ticker}")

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

    def get_events(status: nil, series_ticker: nil, with_nested_markets: false, limit: 100, cursor: nil)
      query = { limit: limit }
      query[:status] = status if status
      query[:series_ticker] = series_ticker if series_ticker
      query[:with_nested_markets] = true if with_nested_markets
      query[:cursor] = cursor if cursor

      response = request(:get, "/events", query: query)

      unless response.success?
        log_debug("Events API error: #{response.code} - #{response.body}")
        return { "events" => [], "cursor" => nil }
      end

      response.parsed_response || { "events" => [], "cursor" => nil }
    rescue => e
      Rails.logger.error("Kalshi::Client error fetching events: #{e.message}")
      { "events" => [], "cursor" => nil }
    end

    def list_series(category: nil)
      query = {}
      query[:category] = category if category

      response = request(:get, "/series", query: query)

      unless response.success?
        log_debug("Series API error: #{response.code} - #{response.body}")
        return []
      end

      response.parsed_response["series"] || []
    rescue => e
      Rails.logger.error("Kalshi::Client error fetching series: #{e.message}")
      []
    end

    def get_orderbook(ticker)
      response = request(:get, "/markets/#{ticker}/orderbook")

      unless response.success?
        log_debug("Orderbook API error for #{ticker}: #{response.code}")
        return nil
      end

      response.parsed_response
    rescue => e
      Rails.logger.error("Kalshi::Client error fetching orderbook for #{ticker}: #{e.message}")
      nil
    end

    # ── Authenticated endpoints ──

    # Place an order on Kalshi.
    #
    # @param ticker [String] Market ticker (e.g., "KXNBAGAME-26MAR03PHXSAC-SAC")
    # @param side [String] "yes" or "no"
    # @param action [String] "buy" or "sell"
    # @param count [Integer] Number of contracts
    # @param yes_price [Integer] Price in cents (1-99)
    # @param time_in_force [String] "fill_or_kill", "good_till_canceled", or "immediate_or_cancel"
    # @param expiration_ts [Integer, nil] Unix timestamp for order expiration (used with good_till_canceled)
    #
    # @return [Hash] Order response with "order" key, or nil on error
    def place_order(ticker:, side:, action:, count:, yes_price: nil, no_price: nil, time_in_force: "immediate_or_cancel", expiration_ts: nil)
      body = {
        ticker: ticker,
        side: side,
        action: action,
        count: count
      }
      body[:yes_price] = yes_price if yes_price
      body[:no_price] = no_price if no_price
      body[:time_in_force] = time_in_force
      body[:expiration_ts] = expiration_ts if expiration_ts

      response = authenticated_request(:post, "/portfolio/orders", body: body)

      unless response.success?
        log_debug("Place order error: #{response.code} - #{response.body}")
        return { "error" => response.parsed_response || response.body.to_s }
      end

      response.parsed_response
    end

    # Get an order by ID
    def get_order(order_id)
      response = authenticated_request(:get, "/portfolio/orders/#{order_id}")
      return nil unless response.success?
      response.parsed_response&.dig("order")
    end

    # Get account balance
    def get_balance
      response = authenticated_request(:get, "/portfolio/balance")
      return nil unless response.success?
      response.parsed_response&.dig("balance")
    end

    # Get open positions
    def get_positions(ticker: nil, limit: 100)
      query = { limit: limit }
      query[:ticker] = ticker if ticker

      response = authenticated_request(:get, "/portfolio/positions", query: query)
      return nil unless response.success?
      response.parsed_response
    end

    private

    # Unauthenticated request using the instance base_uri
    def request(method, path, query: nil)
      opts = {}
      opts[:query] = query if query&.any?
      self.class.send(method, "#{@base_uri}#{path}", opts)
    end

    # Build and sign an authenticated request using RSA-PSS.
    # Kalshi requires: KALSHI-ACCESS-KEY, KALSHI-ACCESS-TIMESTAMP, KALSHI-ACCESS-SIGNATURE
    def authenticated_request(method, path, body: nil, query: nil)
      raise "Kalshi::Client not authenticated (missing api_key or private_key)" unless authenticated?

      # Timestamp: Unix epoch milliseconds as string
      timestamp = (Time.now.to_f * 1000).to_i.to_s
      # Signature message: timestamp + METHOD + path (without query params, body NOT included)
      sign_path = "/trade-api/v2#{path}"
      message = "#{timestamp}#{method.to_s.upcase}#{sign_path}"

      signature = Base64.strict_encode64(
        @private_key.sign_pss("SHA256", message, salt_length: :digest, mgf1_hash: "SHA256")
      )

      headers = {
        "KALSHI-ACCESS-KEY" => @api_key,
        "KALSHI-ACCESS-TIMESTAMP" => timestamp,
        "KALSHI-ACCESS-SIGNATURE" => signature,
        "Content-Type" => "application/json",
        "Accept" => "application/json"
      }

      url = "#{@base_uri}#{path}"
      url += "?#{URI.encode_www_form(query)}" if query&.any?

      opts = { headers: headers }
      opts[:body] = body.to_json if body

      self.class.send(method, url, opts)
    end

    def log_debug(message)
      Rails.logger.debug("Kalshi::Client: #{message}") if @debug
    end
  end
end
