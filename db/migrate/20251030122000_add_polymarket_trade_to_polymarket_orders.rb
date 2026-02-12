class AddPolymarketTradeToPolymarketOrders < ActiveRecord::Migration[7.1]
  def change
    add_reference :polymarket_orders, :polymarket_trade, null: true, foreign_key: true, index: true
  end
end

