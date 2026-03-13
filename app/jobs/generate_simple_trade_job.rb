class GenerateSimpleTradeJob < ApplicationJob
  queue_as :default

  def perform(api_request_log_id)
    log = ApiRequestLog.find_by(id: api_request_log_id)
    return unless log

    unless log.admin_user
      log.destroy!
      return
    end

    trade_data = log.extract_trade_data!
    return unless trade_data

    market_data_array = log.extract_market_data!(trade_data)
    return unless market_data_array&.any?

    market_data = market_data_array.first
    return unless market_data

    created_count = 0
    # Find watchers owned by this admin through either polymarket or kalshi accounts
    poly_ids = log.admin_user.polymarket_accounts.select(:id)
    kalshi_ids = log.admin_user.kalshi_accounts.select(:id)
    watchers = CopybotWatcher.enabled.where(
      "polymarket_account_id IN (?) OR kalshi_account_id IN (?)", poly_ids, kalshi_ids
    )
    watchers.each do |watcher|
      trade_addr = (trade_data[:proxy_wallet] || trade_data[:user]).to_s.downcase
      watcher_addr = watcher.source_wallet_address.to_s.downcase
      next unless watcher_addr == trade_addr

      simple_trade = SimpleTrade.create_from_trade_and_market_data(
        api_request_log: log,
        trade_data: trade_data,
        market_data: market_data,
        copybot_watcher: watcher,
        admin_user: log.admin_user
      )
      created_count += 1

      # Only run Kalshi mapping for Kalshi-targeted watchers
      if simple_trade&.persisted? && watcher.platform_kalshi?
        KalshiMappingJob.perform_later(simple_trade.id, market_data.to_json)
      end
    end

    if created_count.zero?
      log.destroy!
    end
  end
end
