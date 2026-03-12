class AddMarketOrderRetryToCopybotWatchersAndSimpleTrades < ActiveRecord::Migration[7.1]
  def change
    # Watcher-level retry configuration
    add_column :copybot_watchers, :market_order_retry_interval_seconds, :integer
    add_column :copybot_watchers, :market_order_max_retry_attempts, :integer

    # Trade-level retry tracking
    add_column :simple_trades, :retry_attempt, :integer, default: 0, null: false
    add_reference :simple_trades, :parent_trade, foreign_key: { to_table: :simple_trades, on_delete: :nullify }, null: true
  end
end
