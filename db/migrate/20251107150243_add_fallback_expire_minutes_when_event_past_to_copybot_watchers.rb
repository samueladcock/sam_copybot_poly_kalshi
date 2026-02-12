class AddFallbackExpireMinutesWhenEventPastToCopybotWatchers < ActiveRecord::Migration[7.1]
  def change
    add_column :copybot_watchers, :fallback_expire_minutes_when_event_past, :integer
  end
end
