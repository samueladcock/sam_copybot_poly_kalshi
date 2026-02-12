class AddAutoRedeemToPolymarketAccounts < ActiveRecord::Migration[7.1]
  def change
    add_column :polymarket_accounts, :auto_redeem, :boolean, default: false, null: false
    add_column :polymarket_accounts, :last_auto_redeemed_at, :datetime
  end
end
