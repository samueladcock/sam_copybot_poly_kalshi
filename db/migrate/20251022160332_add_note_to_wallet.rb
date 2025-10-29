class AddNoteToWallet < ActiveRecord::Migration[7.1]
  def change
    add_column :wallets, :note, :text
  end
end
