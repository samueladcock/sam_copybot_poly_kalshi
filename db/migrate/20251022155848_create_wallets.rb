class CreateWallets < ActiveRecord::Migration[7.1]
  def change
    create_table :wallets do |t|
      t.text :label
      t.text :address

      t.timestamps
    end
  end
end
