class AddOrderExecutionTypeToCopybotWatchers < ActiveRecord::Migration[7.1]
  def change
    add_column :copybot_watchers, :order_execution_type, :string, default: 'limit', null: false
  end
end
