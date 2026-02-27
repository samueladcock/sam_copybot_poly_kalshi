class AddOrderTypeToSimpleTrades < ActiveRecord::Migration[7.1]
  def change
    add_column :simple_trades, :order_type, :string, null: true
  end
end
