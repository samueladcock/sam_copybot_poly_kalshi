class AddAvgCopyPriceToSimpleTrades < ActiveRecord::Migration[7.1]
  def change
    add_column :simple_trades, :avg_copy_price, :decimal, precision: 10, scale: 6
  end
end
