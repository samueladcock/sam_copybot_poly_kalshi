class AddExecutionPlatformToSimpleTrades < ActiveRecord::Migration[7.1]
  def up
    add_column :simple_trades, :execution_platform, :string

    # Backfill from copybot_watcher
    execute <<-SQL
      UPDATE simple_trades
      SET execution_platform = copybot_watchers.execution_platform
      FROM copybot_watchers
      WHERE simple_trades.copybot_watcher_id = copybot_watchers.id
        AND simple_trades.execution_platform IS NULL
    SQL

    # Default to polymarket for trades without a watcher
    execute <<-SQL
      UPDATE simple_trades
      SET execution_platform = 'polymarket'
      WHERE execution_platform IS NULL
    SQL
  end

  def down
    remove_column :simple_trades, :execution_platform
  end
end
