class AddConditionIdToSimpleTrades < ActiveRecord::Migration[7.1]
  def change
    add_column :simple_trades, :condition_id, :string
    add_index :simple_trades, :condition_id
  end
end
