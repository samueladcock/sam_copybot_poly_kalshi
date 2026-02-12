class CreateSimpleTrades < ActiveRecord::Migration[7.1]
  def change
    create_table :simple_trades do |t|
      # Link to webhook
      t.references :api_request_log, null: false, foreign_key: true
      
      # Trade data from extract_trade_data! (required for place_bet)
      t.string :transaction_hash, null: false
      t.string :clob_token_id, null: false  # String token ID for CLOB API
      t.string :side, null: false  # BUY or SELL
      t.decimal :price, precision: 20, scale: 10, null: false  # 0.01-0.99
      t.decimal :size, precision: 20, scale: 6, null: false  # Shares/size
      t.decimal :amount_usdc, precision: 20, scale: 6  # Optional: USDC amount
      
      # Market data from extract_market_data! (for expiry calculation)
      t.datetime :game_start_time  # Event start time from market data
      t.boolean :neg_risk, default: false, null: false  # NegRisk market flag
      
      # Calculated expiry (10 minutes before game start, as epoch timestamp)
      t.bigint :expiration_epoch  # Unix timestamp for place_bet(expiration_epoch:)
      
      # Tracking
      t.integer :status, default: 0, null: false  # 0=pending, 1=placed, 2=failed
      t.datetime :placed_at  # When bet was successfully placed
      t.text :error  # Error message if placement failed
      
      # Additional metadata (optional, for reference)
      t.string :user_address  # User wallet address
      t.string :proxy_wallet  # Proxy wallet address

      t.references :copybot_watcher, foreign_key: true
      t.references :admin_user, foreign_key: true

      t.timestamps
      
      # Indexes
      t.index :transaction_hash
      t.index :clob_token_id
      t.index :status
      t.index :game_start_time
    end
  end
end
