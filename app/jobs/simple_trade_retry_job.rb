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
      expiration_epoch: nil, # FAK orders have no expiry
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
  rescue => e
    Rails.logger.error("SimpleTradeRetryJob: Failed for SimpleTrade ##{simple_trade_id}: #{e.message}")
    Rails.logger.error(e.backtrace.first(5).join("\n"))
  end
end
