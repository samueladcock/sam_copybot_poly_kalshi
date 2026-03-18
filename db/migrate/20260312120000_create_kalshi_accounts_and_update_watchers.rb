class CreateKalshiAccountsAndUpdateWatchers < ActiveRecord::Migration[7.1]
  def change
    create_table :kalshi_accounts do |t|
      t.references :admin_user, null: false, foreign_key: true
      t.string :name
      t.string :api_key, null: false
      t.text :encrypted_private_key, null: false
      t.integer :status, default: 0, null: false
      t.datetime :last_connected_at

      t.timestamps
    end

    add_index :kalshi_accounts, :status

    # Add kalshi_account reference to copybot_watchers
    add_reference :copybot_watchers, :kalshi_account, foreign_key: true, null: true

    # Make polymarket_account_id nullable (required only when platform is polymarket)
    change_column_null :copybot_watchers, :polymarket_account_id, true
  end
end
