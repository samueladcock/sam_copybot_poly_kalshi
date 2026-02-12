class AddAdminUserToPolymarketOrders < ActiveRecord::Migration[7.1]
  def change
    add_reference :polymarket_orders, :admin_user, null: true, foreign_key: true, index: true
  end
end
