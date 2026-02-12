class CreateCopybotWatchers < ActiveRecord::Migration[7.1]
  def change
    create_table :copybot_watchers do |t|
      t.references :polymarket_account, null: false, foreign_key: true
      t.string :source_wallet_address, null: false
      t.string :trade_type_filter, null: false, default: 'both' # both, taker_only, maker_only
      t.string :copy_size_mode, null: false, default: 'percent' # percent, fixed_usdc
      t.decimal :copy_size_value, precision: 20, scale: 6, null: false, default: 100
      t.integer :max_slippage_cents_buy
      t.integer :max_slippage_cents_sell
      t.integer :expire_minutes_before_event_start
      t.integer :fallback_ttl_minutes
      t.boolean :enabled, null: false, default: true
      t.timestamps
    end

    add_index :copybot_watchers, :source_wallet_address
    add_index :copybot_watchers, [:polymarket_account_id], unique: true, name: 'index_copybot_watchers_on_unique_funder'
  end
end


