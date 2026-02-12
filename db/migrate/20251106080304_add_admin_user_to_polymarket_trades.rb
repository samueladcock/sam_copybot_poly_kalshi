class AddAdminUserToPolymarketTrades < ActiveRecord::Migration[7.1]
  def change
    add_reference :polymarket_trades, :admin_user, null: true, foreign_key: true, index: true
  end
end
