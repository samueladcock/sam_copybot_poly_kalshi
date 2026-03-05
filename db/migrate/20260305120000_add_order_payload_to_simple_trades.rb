class AddOrderPayloadToSimpleTrades < ActiveRecord::Migration[7.1]
  def change
    add_column :simple_trades, :order_payload, :jsonb
  end
end
