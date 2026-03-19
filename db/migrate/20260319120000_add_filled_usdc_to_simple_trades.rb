class AddFilledUsdcToSimpleTrades < ActiveRecord::Migration[7.1]
  def change
    add_column :simple_trades, :filled_usdc, :decimal, precision: 20, scale: 6
  end
end
