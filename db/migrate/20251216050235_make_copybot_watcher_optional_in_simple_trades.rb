class MakeCopybotWatcherOptionalInSimpleTrades < ActiveRecord::Migration[7.1]
  def change
    # Remove the existing foreign key constraint
    remove_foreign_key :simple_trades, :copybot_watchers

    # Make the copybot_watcher_id column nullable
    change_column_null :simple_trades, :copybot_watcher_id, true

    # Add the foreign key back with on_delete: :nullify
    # This will set copybot_watcher_id to NULL when a CopybotWatcher is deleted
    add_foreign_key :simple_trades, :copybot_watchers, on_delete: :nullify
  end
end
