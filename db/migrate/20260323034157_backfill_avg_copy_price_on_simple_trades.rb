class BackfillAvgCopyPriceOnSimpleTrades < ActiveRecord::Migration[7.1]
  def up
    say "Backfilling avg_copy_price from api_request_log webhook data..."

    updated = 0
    failed = 0

    SimpleTrade.where(avg_copy_price: nil).find_each do |trade|
      log = trade.api_request_log
      next unless log

      extractor = Polymarket::Extractor.new(log)
      trade_data = extractor.extract_trade_data!
      next unless trade_data && trade_data[:price]

      trade.update_column(:avg_copy_price, trade_data[:price].to_f)
      updated += 1
    rescue => e
      failed += 1
      say "Failed for SimpleTrade ##{trade.id}: #{e.message}", true
    end

    say "Backfilled #{updated} records (#{failed} failures)"
  end

  def down
    execute "UPDATE simple_trades SET avg_copy_price = NULL"
  end
end
