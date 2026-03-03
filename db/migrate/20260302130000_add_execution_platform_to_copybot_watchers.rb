class AddExecutionPlatformToCopybotWatchers < ActiveRecord::Migration[7.1]
  def change
    add_column :copybot_watchers, :execution_platform, :string, default: "polymarket", null: false
    add_index :copybot_watchers, :execution_platform
  end
end
