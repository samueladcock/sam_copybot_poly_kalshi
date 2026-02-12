class AddSkipIfEventStartedToCopybotWatchers < ActiveRecord::Migration[7.1]
  def change
    add_column :copybot_watchers, :skip_if_event_starts_within_minutes, :integer
  end
end
