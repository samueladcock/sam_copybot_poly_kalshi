class KalshiMappingJob < ApplicationJob
  queue_as :default

  # Maps a Polymarket trade to a Kalshi market, then executes the trade if mapping succeeds.
  # Logs the mapping result to market_mapping_attempts for review.
  def perform(simple_trade_id, market_data_json)
    simple_trade = SimpleTrade.find_by(id: simple_trade_id)
    return unless simple_trade

    market_data = JSON.parse(market_data_json)

    trade_data = {
      clob_token_id: simple_trade.clob_token_id,
      side: simple_trade.side
    }

    mapper = Kalshi::MarketMapper.new(debug: true)
    result = mapper.find_match(market_data: market_data, trade_data: trade_data)

    MarketMappingAttempt.create!(
      poly_condition_id: simple_trade.condition_id || market_data["conditionId"],
      poly_market_title: market_data["question"] || market_data["title"],
      poly_category: market_data["category"],
      poly_event_slug: simple_trade.event_slug || market_data["eventSlug"] || market_data["slug"],
      poly_clob_token_id: simple_trade.clob_token_id,
      kalshi_ticker: result[:kalshi_ticker],
      kalshi_event_ticker: result[:kalshi_event_ticker],
      kalshi_title: result[:kalshi_title],
      match_method: result[:match_method],
      confidence: result[:confidence],
      candidate_count: result[:candidate_count],
      matched: result[:matched],
      error: result[:error],
      duration_seconds: result[:duration_seconds],
      market_data: market_data,
      admin_user_id: simple_trade.admin_user_id,
      simple_trade_id: simple_trade.id
    )

    if result[:matched]
      Rails.logger.info("KalshiMappingJob: Mapped SimpleTrade ##{simple_trade_id} → #{result[:kalshi_ticker]} (confidence: #{result[:confidence]})")

      # Execute the trade on Kalshi if the SimpleTrade is still pending
      if simple_trade.pending?
        execute_kalshi_trade(simple_trade, result, market_data)
      end
    else
      Rails.logger.info("KalshiMappingJob: No Kalshi match for SimpleTrade ##{simple_trade_id}: #{result[:error]}")
      # Mark trade as failed since we can't map it
      simple_trade.update!(status: :failed, error: "Kalshi mapping failed: #{result[:error]}") if simple_trade.pending?
    end
  rescue => e
    Rails.logger.error("KalshiMappingJob error for SimpleTrade ##{simple_trade_id}: #{e.message}")
    Rails.logger.error(e.backtrace.first(5).join("\n"))

    # Still log the failed attempt
    MarketMappingAttempt.create(
      poly_clob_token_id: simple_trade&.clob_token_id,
      poly_condition_id: simple_trade&.condition_id,
      matched: false,
      error: "Job exception: #{e.message}",
      admin_user_id: simple_trade&.admin_user_id,
      simple_trade_id: simple_trade_id
    )

    # Mark trade as failed
    simple_trade&.update(status: :failed, error: "KalshiMappingJob exception: #{e.message}") if simple_trade&.pending?
  end

  private

  # Execute a trade on Kalshi after successful market mapping.
  # Translates Polymarket trade parameters → Kalshi order parameters.
  def execute_kalshi_trade(simple_trade, mapping_result, market_data)
    watcher = simple_trade.copybot_watcher
    unless watcher&.platform_kalshi?
      simple_trade.update!(status: :failed, error: "Watcher is not configured for Kalshi execution")
      return
    end

    kalshi_account = watcher.kalshi_account
    unless kalshi_account&.ready_to_trade?
      simple_trade.update!(status: :failed, error: "Kalshi account is not ready to trade (missing credentials or inactive)")
      return
    end

    client = kalshi_account.client

    # Translate Polymarket trade to Kalshi order:
    # - BUY on Polymarket = BUY YES on Kalshi (bullish on this outcome)
    # - SELL on Polymarket = BUY NO on Kalshi (bearish — equivalent to selling YES without holding)
    #   Kalshi "sell" requires holding contracts, so we buy the opposite side instead.
    # Translate Polymarket trade to Kalshi order:
    # - BUY on Polymarket = BUY YES on Kalshi
    # - SELL on Polymarket = SELL YES on Kalshi (selling previously bought contracts)
    action = simple_trade.side.to_s.downcase == "buy" ? "buy" : "sell"
    side = "yes"

    # Price: Polymarket 0-1 → Kalshi cents (integer 1-99)
    yes_price = (simple_trade.price.to_f * 100).round.clamp(1, 99)

    # Count: number of contracts (integer, minimum 1)
    count = simple_trade.size.to_i
    count = [count, 1].max

    # Time in force and expiration from watcher settings
    # Market orders (IOC) fill immediately — no expiration needed
    # Limit orders (GTC) use expiration_ts if the watcher computed one
    if watcher.order_execution_market?
      time_in_force = "immediate_or_cancel"
      expiration_ts = nil
    else
      time_in_force = "good_till_canceled"
      expiration_ts = simple_trade.expiration_epoch if simple_trade.expiration_epoch.present?
    end

    kalshi_ticker = mapping_result[:kalshi_ticker]

    order_payload = {
      kalshi_ticker: kalshi_ticker,
      kalshi_event_ticker: mapping_result[:kalshi_event_ticker],
      action: action,
      side: side,
      yes_price: yes_price,
      count: count,
      time_in_force: time_in_force,
      expiration_ts: expiration_ts,
      confidence: mapping_result[:confidence],
      match_method: mapping_result[:match_method]
    }.compact

    expiry_info = expiration_ts ? " exp=#{Time.at(expiration_ts)}" : ""
    Rails.logger.info("KalshiMappingJob: Placing #{action} #{side} #{count} contracts on #{kalshi_ticker} at #{yes_price}¢ (#{time_in_force}#{expiry_info})")

    response = client.place_order(
      ticker: kalshi_ticker,
      side: side,
      action: action,
      count: count,
      yes_price: yes_price,
      time_in_force: time_in_force,
      expiration_ts: expiration_ts
    )

    if response&.dig("error")
      error_msg = response["error"].is_a?(Hash) ? response["error"].to_json : response["error"].to_s
      simple_trade.update!(
        status: :failed,
        error: "Kalshi order error: #{error_msg}".truncate(1000),
        order_payload: order_payload,
        last_response: response
      )
      Rails.logger.error("KalshiMappingJob: Order failed for SimpleTrade ##{simple_trade.id}: #{error_msg}")
    else
      order = response&.dig("order") || response
      order_id = order&.dig("order_id") || order&.dig("id")

      # Map Kalshi order status to SimpleTrade status
      raw_status = order&.dig("status").to_s.downcase
      filled = order&.dig("fill_count_fp").to_f
      initial = order&.dig("initial_count_fp").to_f

      initial_status = case raw_status
      when "executed"
        :filled
      when "canceled"
        filled > 0 && filled < initial ? :partially_filled : :expired
      when "resting"
        filled > 0 ? :partially_filled : :open
      else
        :open
      end

      # Extract fill cost for avg_fill_price
      taker_cost = order&.dig("taker_fill_cost_dollars").to_f
      maker_cost = order&.dig("maker_fill_cost_dollars").to_f
      fill_cost = [taker_cost, maker_cost].max
      avg_price = filled > 0 ? (fill_cost / filled).round(6) : nil

      # Set error for canceled IOC orders with no fill (enables retry)
      error_msg = nil
      if raw_status == "canceled" && filled == 0
        error_msg = "Kalshi order canceled (no fill — no liquidity at submitted price)"
      elsif raw_status == "canceled" && filled > 0 && filled < initial
        error_msg = "Kalshi order canceled (partially filled: #{filled}/#{initial})"
      end

      update_attrs = {
        status: initial_status,
        order_id: order_id,
        placed_at: Time.current,
        order_payload: order_payload,
        last_response: response,
        last_checked_at: Time.current,
        filled_size: filled > 0 ? filled : nil,
        error: error_msg
      }
      update_attrs[:avg_fill_price] = avg_price if avg_price
      update_attrs[:filled_usdc] = fill_cost.round(6) if fill_cost > 0

      simple_trade.update!(update_attrs)
      Rails.logger.info("KalshiMappingJob: Order #{initial_status} for SimpleTrade ##{simple_trade.id} — Order ID: #{order_id} (filled: #{filled}/#{initial})")
    end
  rescue => e
    simple_trade.update!(status: :failed, error: "Kalshi execution error: #{e.message}".truncate(1000))

    # Save debug data separately so it doesn't block the status update
    begin
      simple_trade.update_columns(order_payload: order_payload) if order_payload
    rescue => debug_err
      Rails.logger.warn("KalshiMappingJob: Failed to save debug data for SimpleTrade ##{simple_trade.id}: #{debug_err.message}")
    end

    Rails.logger.error("KalshiMappingJob: Execution error for SimpleTrade ##{simple_trade.id}: #{e.message}")
  end
end
