class AddPolymarketUsernameToWallets < ActiveRecord::Migration[7.1]
  def change
    add_column :wallets, :polymarket_username, :text
  end
end
