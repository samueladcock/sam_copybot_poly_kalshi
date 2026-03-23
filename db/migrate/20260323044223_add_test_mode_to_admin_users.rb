class AddTestModeToAdminUsers < ActiveRecord::Migration[7.1]
  def change
    add_column :admin_users, :test_mode, :boolean, default: false, null: false
  end
end
