class AddMaxPositionValueToCopybotWatchers < ActiveRecord::Migration[7.1]
  def change
    add_column :copybot_watchers, :max_position_value, :decimal, precision: 10, scale: 2
  end
end
