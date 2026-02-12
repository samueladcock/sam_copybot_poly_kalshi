class RemoveUniqueFunderIndexFromCopybotWatchers < ActiveRecord::Migration[7.1]
  def change
    reversible do |dir|
      dir.up do
        remove_index :copybot_watchers, name: "index_copybot_watchers_on_unique_funder", if_exists: true
      end

      dir.down do
        add_index :copybot_watchers, :polymarket_account_id, unique: true, name: "index_copybot_watchers_on_unique_funder"
      end
    end
  end
end
