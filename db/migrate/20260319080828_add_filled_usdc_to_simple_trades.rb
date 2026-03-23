class AddFilledUsdcToSimpleTrades < ActiveRecord::Migration[7.1]
  def change
    unless column_exists?(:simple_trades, :filled_usdc)
      add_column :simple_trades, :filled_usdc, :decimal, precision: 20, scale: 6
    end
  end
end
