class CreatePolymarketAccounts < ActiveRecord::Migration[7.1]
  def change
    create_table :polymarket_accounts do |t|
      t.references :admin_user, null: false, foreign_key: true
      
      # Basic Info
      t.string :name
      t.string :username
      
      # Wallet Addresses
      t.string :signer_address, null: false  # We generate this
      t.string :funder_address, null: false  # Admin's wallet
      
      # Encrypted Signer Key (we store this - it's our generated wallet)
      t.text :encrypted_signer_key, null: false
      
      # API Credentials (from L1 auth using signer key)
      t.string :api_key, null: false
      t.string :api_secret, null: false
      t.string :api_passphrase, null: false
      
      # Approval Status
      t.boolean :approval_completed, default: false
      t.datetime :approved_at
      
      # Metadata
      t.integer :signature_type, default: 0
      t.datetime :last_connected_at
      t.integer :status, default: 0

      t.timestamps
    end
    
    add_index :polymarket_accounts, :signer_address, unique: true
    add_index :polymarket_accounts, :funder_address
    add_index :polymarket_accounts, :status
  end
end
