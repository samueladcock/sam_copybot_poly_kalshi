class AddUniqueIndexOnWalletsByAdminAndAddress < ActiveRecord::Migration[7.1]
  def change
    # Normalize existing addresses to lowercase to align with app-level normalization
    reversible do |dir|
      dir.up do
        execute <<~SQL
          UPDATE wallets SET address = LOWER(TRIM(address)) WHERE address IS NOT NULL;
        SQL
      end
    end

    add_index :wallets, [:admin_user_id, :address], unique: true, name: "index_wallets_on_admin_and_address"
    add_index :wallets, :address unless index_exists?(:wallets, :address)
  end
end


