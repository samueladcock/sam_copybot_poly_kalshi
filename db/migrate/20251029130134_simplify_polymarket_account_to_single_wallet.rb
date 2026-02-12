class SimplifyPolymarketAccountToSingleWallet < ActiveRecord::Migration[7.1]
  def change
    # Rename signer to funder (same wallet now)
    rename_column :polymarket_accounts, :encrypted_signer_key, :encrypted_funder_key
    rename_column :polymarket_accounts, :signer_address, :_deprecated_signer_address
    
    # Make deprecated signer address nullable and remove unique index (we don't use it anymore)
    change_column_null :polymarket_accounts, :_deprecated_signer_address, true
    remove_index :polymarket_accounts, :_deprecated_signer_address, if_exists: true
    
    # Remove approval-related fields (no longer needed - accounts go straight to active)
    remove_column :polymarket_accounts, :approval_completed, :boolean
    remove_column :polymarket_accounts, :approved_at, :datetime
    
  end
end
