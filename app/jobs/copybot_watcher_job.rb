class CopybotWatcherJob < ApplicationJob
  queue_as :default

  def perform(polymarket_trade_id)
    trade = PolymarketTrade.find_by(id: polymarket_trade_id)
    return unless trade

    CopybotWatcherProcessor.new.process_trade(trade)
  rescue => e
    Rails.logger.error("CopybotWatcherJob error: #{e.message}")
  end
end


