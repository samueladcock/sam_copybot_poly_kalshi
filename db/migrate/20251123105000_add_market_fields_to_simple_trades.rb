class AddMarketFieldsToSimpleTrades < ActiveRecord::Migration[7.1]
  def change
    add_column :simple_trades, :event_slug, :string
    add_index :simple_trades, :event_slug
  end
end

