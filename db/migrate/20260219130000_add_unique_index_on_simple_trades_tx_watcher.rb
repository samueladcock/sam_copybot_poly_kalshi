class AddUniqueIndexOnSimpleTradesTxWatcher < ActiveRecord::Migration[7.1]
  def change
    add_index :simple_trades, [:transaction_hash, :copybot_watcher_id],
              unique: true,
              where: "parent_trade_id IS NULL",
              name: "idx_simple_trades_unique_tx_watcher"
  end
end
