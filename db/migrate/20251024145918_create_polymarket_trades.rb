class CreatePolymarketTrades < ActiveRecord::Migration[7.1]
  def change
    create_table :polymarket_trades do |t|
      # References
      t.references :api_request_log, foreign_key: true
      t.references :wallet, foreign_key: true
      
      # Transaction identifiers
      t.string :transaction_hash, null: false
      t.string :block_number
      
      # Trade details
      t.string :trade_type # "TRADE", "BUY", "SELL"
      t.string :side # "BUY" or "SELL"
      t.decimal :amount_usdc, precision: 20, scale: 6
      t.decimal :price, precision: 20, scale: 10
      t.decimal :size, precision: 20, scale: 6
      t.integer :timestamp # Unix timestamp from Polymarket
      
      # Market information
      t.string :market_title
      t.string :outcome
      t.string :slug
      t.string :event_slug
      t.integer :outcome_index
      
      # Token/Asset details
      t.string :condition_id
      t.string :asset
      t.string :token_id
      t.string :token_amount_hex
      t.decimal :shares, precision: 20, scale: 6
      
      # User information
      t.string :user_address
      t.string :proxy_wallet
      
      # Additional metadata
      t.string :icon_url
      t.jsonb :raw_data # Store the complete raw response
      
      # Timing tracking
      t.datetime :transaction_occurred_at # When the blockchain transaction happened
      t.datetime :webhook_received_at # When we received the webhook
      t.datetime :enriched_at # When we enriched the data
      
      # Status tracking
      t.integer :status, default: 0, null: false # enum: pending, enriching, enriched, copied, failed
      
      t.timestamps
    end
    
    add_index :polymarket_trades, :transaction_hash
    add_index :polymarket_trades, :user_address
    add_index :polymarket_trades, :proxy_wallet
    add_index :polymarket_trades, :status
    add_index :polymarket_trades, :condition_id
  end
end
