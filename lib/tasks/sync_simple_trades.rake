namespace :simple_trades do
  desc "Re-enqueue poll jobs for stuck and recent trades to sync status and last_response. Set LOOKBACK_HOURS=24 to adjust window (default: 1)."
  task sync: :environment do
    lookback_hours = (ENV['LOOKBACK_HOURS'] || 1).to_f
    Rails.logger.info("[TradeSync] Starting sync (lookback: #{lookback_hours}h)...")

    # 1. Stuck trades: open/partially_filled older than 5 minutes (Polymarket only)
    stuck = SimpleTrade
      .joins(:copybot_watcher)
      .where(copybot_watchers: { execution_platform: 'polymarket' })
      .where(status: [:open, :partially_filled])
      .where.not(order_id: nil)
      .where("simple_trades.placed_at < ?", 5.minutes.ago)

    Rails.logger.info("[TradeSync] Re-polling #{stuck.count} stuck trade(s)")
    stuck.find_each do |trade|
      SimpleTradeOrderPollJob.perform_later(trade.id)
    end

    # 2. Recently filled trades — re-poll to update last_response to full order format (Polymarket only)
    recent_filled = SimpleTrade
      .joins(:copybot_watcher)
      .where(copybot_watchers: { execution_platform: 'polymarket' })
      .where(status: [:filled, :partially_filled])
      .where.not(order_id: nil)
      .where("simple_trades.updated_at > ?", lookback_hours.hours.ago)

    needs_update = recent_filled.select do |trade|
      resp = trade.last_response
      resp.is_a?(Hash) && resp['size_matched'].nil?
    end

    Rails.logger.info("[TradeSync] Re-polling #{needs_update.count} filled trade(s) needing last_response update")
    needs_update.each do |trade|
      SimpleTradeOrderPollJob.perform_later(trade.id)
    end

    Rails.logger.info("[TradeSync] Done — enqueued #{stuck.count + needs_update.count} poll job(s)")
  end
end
