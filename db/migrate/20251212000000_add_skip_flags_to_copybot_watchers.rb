class AddSkipFlagsToCopybotWatchers < ActiveRecord::Migration[7.1]
  def change
    add_column :copybot_watchers, :skip_if_event_live, :boolean, default: false, null: false
    add_column :copybot_watchers, :skip_if_event_upcoming, :boolean, default: false, null: false
  end
end

