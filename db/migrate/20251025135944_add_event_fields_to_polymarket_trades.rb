class AddEventFieldsToPolymarketTrades < ActiveRecord::Migration[7.1]
  def change
    add_column :polymarket_trades, :event_title, :string
    add_column :polymarket_trades, :event_start_time, :datetime
    add_column :polymarket_trades, :event_end_time, :datetime
    add_column :polymarket_trades, :game_id, :string
    add_column :polymarket_trades, :raw_json, :jsonb
    
    add_index :polymarket_trades, :event_start_time
    add_index :polymarket_trades, :game_id
    add_index :polymarket_trades, :raw_json, using: :gin
  end
end
