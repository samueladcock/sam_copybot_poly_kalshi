class CreateMarketMappingAttempts < ActiveRecord::Migration[7.1]
  def change
    create_table :market_mapping_attempts do |t|
      # Polymarket side
      t.string :poly_condition_id
      t.string :poly_market_title
      t.string :poly_category
      t.string :poly_event_slug
      t.string :poly_clob_token_id

      # Kalshi side (populated when match found)
      t.string :kalshi_ticker
      t.string :kalshi_event_ticker
      t.string :kalshi_title

      # Mapping metadata
      t.string :match_method       # "series_lookup", "team_date", "strike_match", nil
      t.float :confidence          # 0.0-1.0
      t.integer :candidate_count   # how many Kalshi markets were considered
      t.boolean :matched, default: false, null: false

      # Diagnostics
      t.text :error
      t.decimal :duration_seconds, precision: 10, scale: 3

      # Associations
      t.bigint :admin_user_id
      t.bigint :simple_trade_id

      t.timestamps
    end

    add_index :market_mapping_attempts, :admin_user_id
    add_index :market_mapping_attempts, :simple_trade_id
    add_index :market_mapping_attempts, :matched
    add_index :market_mapping_attempts, :poly_condition_id
    add_index :market_mapping_attempts, :kalshi_ticker
    add_index :market_mapping_attempts, :match_method

    add_foreign_key :market_mapping_attempts, :admin_users
    add_foreign_key :market_mapping_attempts, :simple_trades, on_delete: :nullify
  end
end
