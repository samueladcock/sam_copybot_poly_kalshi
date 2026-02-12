class CreatePolymarketOrders < ActiveRecord::Migration[7.1]
  def change
    create_table :polymarket_orders do |t|
      t.references :polymarket_account, null: false, foreign_key: true
      t.string :order_id, null: false
      t.string :status
      t.string :side
      t.string :token_id
      t.decimal :price, precision: 10, scale: 6
      t.decimal :size, precision: 20, scale: 6
      t.decimal :filled_size, precision: 20, scale: 6, default: 0
      t.decimal :avg_fill_price, precision: 10, scale: 6
      t.jsonb :payload
      t.jsonb :last_response
      t.datetime :placed_at
      t.datetime :last_checked_at
      t.text :error

      t.timestamps
    end

    add_index :polymarket_orders, :order_id, unique: true
    add_index :polymarket_orders, :status
    add_index :polymarket_orders, :token_id
  end
end


