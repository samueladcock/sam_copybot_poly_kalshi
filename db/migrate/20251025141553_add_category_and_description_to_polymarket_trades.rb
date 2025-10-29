class AddCategoryAndDescriptionToPolymarketTrades < ActiveRecord::Migration[7.1]
  def change
    add_column :polymarket_trades, :category, :string
    add_column :polymarket_trades, :description, :text
  end
end
