class AddAdminUserToWallets < ActiveRecord::Migration[7.1]
  def change
    add_reference :wallets, :admin_user, null: true, foreign_key: true, index: true
  end
end
