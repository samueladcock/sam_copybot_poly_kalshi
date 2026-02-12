class AddAlchemyWebhookFieldsToWallets < ActiveRecord::Migration[7.1]
  def change
    add_column :wallets, :alchemy_webhook_id, :string
    add_column :wallets, :alchemy_auth_token, :text
    add_column :wallets, :alchemy_webhook_status, :string
    add_column :wallets, :alchemy_webhook_error, :text
    add_column :wallets, :alchemy_webhook_created_at, :datetime
  end
end
