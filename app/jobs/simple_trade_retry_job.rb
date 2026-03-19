class SimpleTradeRetryJob < ApplicationJob
  queue_as :default

  def perform(simple_trade_id)
    trade = SimpleTrade.find_by(id: simple_trade_id)
    return unless trade

    unless trade.retry_eligible?
      Rails.logger.info("SimpleTradeRetryJob: SimpleTrade ##{trade.id} no longer eligible for retry")
      return
    end

    watcher = trade.copybot_watcher
    max_attempts = watcher.market_order_max_retry_attempts
    root_trade = trade.root_trade
    next_attempt = trade.retry_attempt + 1

    # Determine size for retry: subtract any filled amount
    remaining_size = (trade.size.to_f - trade.filled_size.to_f).round(6)
    if remaining_size < SimpleTrade::MINIMUM_SHARES
      Rails.logger.info("SimpleTradeRetryJob: SimpleTrade ##{trade.id} remaining size #{remaining_size} below minimum #{SimpleTrade::MINIMUM_SHARES}, skipping retry")
      return
    end

    # Simulated retries: re-create a fake failure instead of placing a real order.
    # This lets us test that the full retry chain + max attempts cap works end-to-end.
    if trade.simulated_retry?
      Rails.logger.info("SimpleTradeRetryJob: Simulated retry for SimpleTrade ##{trade.id} (attempt #{next_attempt}/#{max_attempts})")

      fake_error = "#{SimpleTrade::SIMULATED_RETRY_MARKER} Order placement failed: no orders found to match with FAK order. FAK orders are partially filled or killed if no match is found."
      simulated = SimpleTrade.new(
        api_request_log: trade.api_request_log,
        transaction_hash: trade.transaction_hash,
        clob_token_id: trade.clob_token_id,
        condition_id: trade.condition_id,
        side: trade.side,
        price: trade.price,
        size: remaining_size,
        amount_usdc: (remaining_size * trade.price.to_f).round(6),
        game_start_time: trade.game_start_time,
        neg_risk: trade.neg_risk,
        expiration_epoch: nil,
        event_slug: trade.event_slug,
        user_address: trade.user_address,
        proxy_wallet: trade.proxy_wallet,
        copybot_watcher: watcher,
        admin_user: trade.admin_user,
        order_type: 'market',
        status: :failed,
        error: fake_error,
        retry_attempt: next_attempt,
        parent_trade: root_trade
      )
      simulated.save!(validate: false)

      Rails.logger.info("SimpleTradeRetryJob: Created simulated retry SimpleTrade ##{simulated.id} for original ##{root_trade.id} (attempt #{next_attempt}/#{max_attempts})")

      # Trigger the next retry in the chain (after_update_commit won't fire
      # since we created it already in :failed state)
      simulated.send(:enqueue_retry_if_needed) if simulated.retry_eligible?
      return
    end

    Rails.logger.info("SimpleTradeRetryJob: Retrying SimpleTrade ##{trade.id} (attempt #{next_attempt}/#{max_attempts}, remaining: #{remaining_size} shares)")

    retry_trade = SimpleTrade.create!(
      api_request_log: trade.api_request_log,
      transaction_hash: trade.transaction_hash,
      clob_token_id: trade.clob_token_id,
      condition_id: trade.condition_id,
      side: trade.side,
      price: trade.price,
      size: remaining_size,
      amount_usdc: (remaining_size * trade.price.to_f).round(6),
      game_start_time: trade.game_start_time,
      neg_risk: trade.neg_risk,
      expiration_epoch: nil, # Market orders have no expiry
      event_slug: trade.event_slug,
      user_address: trade.user_address,
      proxy_wallet: trade.proxy_wallet,
      copybot_watcher: watcher,
      admin_user: trade.admin_user,
      order_type: 'market',
      status: :pending,
      retry_attempt: next_attempt,
      parent_trade: root_trade
    )

    Rails.logger.info("SimpleTradeRetryJob: Created retry SimpleTrade ##{retry_trade.id} for original ##{root_trade.id} (attempt #{next_attempt}/#{max_attempts})")

    # Kalshi retries: place order directly using the already-mapped ticker from the original trade.
    # place_bet! returns early for Kalshi, and KalshiMappingJob is only triggered from api_request_log,
    # so we execute directly here using the known ticker.
    if watcher.platform_kalshi?
      execute_kalshi_retry(retry_trade, trade)
    end
  rescue => e
    Rails.logger.error("SimpleTradeRetryJob: Failed for SimpleTrade ##{simple_trade_id}: #{e.message}")
    Rails.logger.error(e.backtrace.first(5).join("\n"))
  end

  private

  # Place a Kalshi retry order using the ticker from the original trade's order_payload.
  # Skips market mapping since it was already done for the first attempt.
  def execute_kalshi_retry(retry_trade, original_trade)
    watcher = retry_trade.copybot_watcher
    kalshi_account = watcher.kalshi_account

    unless kalshi_account&.ready_to_trade?
      retry_trade.update!(status: :failed, error: "Kalshi account not ready for retry")
      return
    end

    # Get the Kalshi ticker from the original trade's order_payload
    payload = original_trade.order_payload
    kalshi_ticker = payload&.dig("kalshi_ticker") || payload&.dig(:kalshi_ticker)

    unless kalshi_ticker
      retry_trade.update!(status: :failed, error: "Cannot retry: no Kalshi ticker found in original trade payload")
      return
    end

    client = kalshi_account.client
    action = retry_trade.side.to_s.downcase == "buy" ? "buy" : "sell"
    side = "yes"
    yes_price = (retry_trade.price.to_f * 100).round.clamp(1, 99)
    count = [retry_trade.size.to_i, 1].max

    order_payload = {
      kalshi_ticker: kalshi_ticker,
      action: action,
      side: side,
      yes_price: yes_price,
      count: count,
      time_in_force: "immediate_or_cancel",
      retry_attempt: retry_trade.retry_attempt
    }

    Rails.logger.info("SimpleTradeRetryJob: Kalshi retry #{action} #{side} #{count} on #{kalshi_ticker} at #{yes_price}¢ (attempt #{retry_trade.retry_attempt})")

    response = client.place_order(
      ticker: kalshi_ticker,
      side: side,
      action: action,
      count: count,
      yes_price: yes_price,
      time_in_force: "immediate_or_cancel"
    )

    if response&.dig("error")
      error_msg = response["error"].is_a?(Hash) ? response["error"].to_json : response["error"].to_s
      retry_trade.update!(
        status: :failed,
        error: "Kalshi retry error: #{error_msg}".truncate(1000),
        order_payload: order_payload,
        last_response: response
      )
      return
    end

    order = response&.dig("order") || response
    order_id = order&.dig("order_id") || order&.dig("id")
    raw_status = order&.dig("status").to_s.downcase
    filled = order&.dig("fill_count_fp").to_f
    initial = order&.dig("initial_count_fp").to_f

    status = case raw_status
    when "executed" then :filled
    when "canceled"
      filled > 0 && filled < initial ? :partially_filled : :expired
    when "resting"
      filled > 0 ? :partially_filled : :open
    else :open
    end

    taker_cost = order&.dig("taker_fill_cost_dollars").to_f
    maker_cost = order&.dig("maker_fill_cost_dollars").to_f
    fill_cost = [taker_cost, maker_cost].max
    avg_price = filled > 0 ? (fill_cost / filled).round(6) : nil

    error_msg = nil
    if raw_status == "canceled" && filled == 0
      error_msg = "Kalshi order canceled (no fill — no liquidity at submitted price)"
    elsif raw_status == "canceled" && filled > 0 && filled < initial
      error_msg = "Kalshi order canceled (partially filled: #{filled}/#{initial})"
    end

    update_attrs = {
      status: status,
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

    retry_trade.update!(update_attrs)
    Rails.logger.info("SimpleTradeRetryJob: Kalshi retry #{status} for SimpleTrade ##{retry_trade.id} (filled: #{filled}/#{initial})")
  rescue => e
    retry_trade.update!(status: :failed, error: "Kalshi retry error: #{e.message}".truncate(1000))
    Rails.logger.error("SimpleTradeRetryJob: Kalshi retry error for SimpleTrade ##{retry_trade.id}: #{e.message}")
  end
end
