class KalshiMappingJob < ApplicationJob
  queue_as :default

  # Fire-and-forget job that attempts to map a Polymarket trade to a Kalshi market.
  # Logs the result to market_mapping_attempts for review.
  # Does NOT affect the existing Polymarket trading flow.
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
    else
      Rails.logger.info("KalshiMappingJob: No Kalshi match for SimpleTrade ##{simple_trade_id}: #{result[:error]}")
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
  end
end
