class AddSkipAndMaxDaysToCopybotWatchers < ActiveRecord::Migration[7.1]
  def change
    unless column_exists?(:copybot_watchers, :skip_if_event_start_time_unknown)
      add_column :copybot_watchers, :skip_if_event_start_time_unknown, :boolean, default: false, null: false
    end

    unless column_exists?(:copybot_watchers, :max_days_until_event_start)
      add_column :copybot_watchers, :max_days_until_event_start, :integer
    end
  end
end
