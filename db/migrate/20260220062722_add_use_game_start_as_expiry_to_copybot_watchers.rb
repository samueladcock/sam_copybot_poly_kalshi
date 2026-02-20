class AddUseGameStartAsExpiryToCopybotWatchers < ActiveRecord::Migration[7.1]
  def change
    add_column :copybot_watchers, :use_game_start_as_expiry, :boolean, default: false, null: false
  end
end
