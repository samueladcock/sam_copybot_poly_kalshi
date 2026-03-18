class AddEnvironmentToKalshiAccounts < ActiveRecord::Migration[7.1]
  def change
    add_column :kalshi_accounts, :environment, :string, default: "production", null: false
  end
end
