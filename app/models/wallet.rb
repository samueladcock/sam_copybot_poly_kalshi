class Wallet < ApplicationRecord
  # Associations
  belongs_to :admin_user, optional: true
  has_many :polymarket_trades, dependent: :nullify

  
  # Callbacks
  before_validation :normalize_address
  after_commit :create_alchemy_webhook, on: :create
  after_update :update_alchemy_webhook, if: :saved_change_to_address?
  before_destroy :delete_alchemy_webhook
  
  # Validations
  validates :address, presence: true, uniqueness: { scope: :admin_user_id, case_sensitive: false }
  
  # Instance methods
  
  # Get the auth token for this wallet (per-wallet or fallback to ENV)
  def auth_token
    alchemy_auth_token.presence || ENV['ALCHEMY_AUTH_TOKEN']
  end
  
  # Get the webhook URL for this wallet
  def webhook_url
    domain = ENV['DOMAIN']
    if domain.blank?
      Rails.logger.warn("DOMAIN environment variable not set - cannot create webhook URL")
      return nil
    end
    # Ensure domain has protocol
    domain = "https://#{domain}" unless domain.start_with?('http://', 'https://')
    "#{domain}/webhooks/alchemy"
  end
  
  # Test connection and activate webhook
  # Used by admin panel for manual testing
  # This will create the webhook directly - if it succeeds, the token is valid
  def test_and_activate_webhook!
    token = auth_token
    return false unless token.present?
    
    Rails.logger.info("Testing Alchemy connection and creating webhook for wallet ##{id}")
    
    # If webhook already exists, just update status
    if alchemy_webhook_id.present?
      Rails.logger.info("Webhook already exists (#{alchemy_webhook_id}), updating status to active")
      update_columns(
        alchemy_webhook_status: "active",
        alchemy_webhook_error: nil
      ) 
      return true
    end
    
    # Create webhook - this will test the connection and create the webhook
    create_alchemy_webhook
    
    # Check if webhook was created successfully
    reload
    if alchemy_webhook_id.present? && alchemy_webhook_status == "active"
      Rails.logger.info("✓ Webhook created and activated successfully")
      true
    else
      Rails.logger.error("✗ Failed to create webhook: #{alchemy_webhook_error}")
      false
    end
  rescue => e
    Rails.logger.error("Error in test_and_activate_webhook! for wallet ##{id}: #{e.message}")
    update_columns(
      alchemy_webhook_status: "failed",
      alchemy_webhook_error: e.message
    )
    false
  end
  
  # Recreate webhook (delete old one and create new)
  def recreate_webhook!
    token = auth_token
    return false unless token.present?
    
    old_webhook_id = alchemy_webhook_id
    
    # Delete existing webhook if present
    if old_webhook_id.present?
      delete_alchemy_webhook
      # Clear the webhook_id so we can create a new one
      update_column(:alchemy_webhook_id, nil)
    end
    
    # Create new webhook
    create_alchemy_webhook
    
    # Return true if we now have a webhook_id, false otherwise
    reload
    alchemy_webhook_id.present? && alchemy_webhook_status == "active"
  end
  
  private

  def normalize_address
    self.address = address.to_s.strip.downcase if address.present?
  end
  
  # Create Alchemy webhook for this wallet
  def create_alchemy_webhook
    token = auth_token
    return unless token.present?
    return if address.blank?
    
    url = webhook_url
    if url.blank?
      Rails.logger.error("Cannot create webhook: DOMAIN not configured")
      update_columns(
        alchemy_webhook_status: "failed",
        alchemy_webhook_error: "DOMAIN environment variable not set"
      )
      return
    end
    
    Rails.logger.info("Creating Alchemy webhook for wallet ##{id} (#{address})")
    
    client = AlchemyWebhookClient.new(auth_token: token, debug: false)
    result = client.create_webhook(address: address, webhook_url: url)
    
    if result[:success] && result[:webhook_id]
      update_columns(
        alchemy_webhook_id: result[:webhook_id],
        alchemy_webhook_status: "active",
        alchemy_webhook_error: nil,
        alchemy_webhook_created_at: Time.current
      )
      Rails.logger.info("✓ Webhook created successfully: #{result[:webhook_id]}")
    else
      error_msg = result[:error] || "Unknown error"
      update_columns(
        alchemy_webhook_status: "failed",
        alchemy_webhook_error: error_msg
      )
      Rails.logger.error("✗ Failed to create webhook: #{error_msg}")
    end
  rescue => e
    Rails.logger.error("Error creating Alchemy webhook for wallet ##{id}: #{e.message}")
    Rails.logger.error(e.backtrace.join("\n"))
    update_columns(
      alchemy_webhook_status: "failed",
      alchemy_webhook_error: e.message
    )
    # Don't raise - allow wallet creation to continue even if webhook fails
  end
  
  # Update Alchemy webhook when address changes
  def update_alchemy_webhook
    return unless alchemy_webhook_id.present?
    token = auth_token
    return unless token.present?
    return if address.blank?
    
    Rails.logger.info("Updating Alchemy webhook #{alchemy_webhook_id} for wallet ##{id}")
    
    client = AlchemyWebhookClient.new(auth_token: token, debug: false)
    result = client.update_webhook(webhook_id: alchemy_webhook_id, address: address)
    
    if result[:success]
      update_columns(
        alchemy_webhook_status: "active",
        alchemy_webhook_error: nil
      )
      Rails.logger.info("✓ Webhook updated successfully")
    else
      error_msg = result[:error] || "Unknown error"
      update_columns(
        alchemy_webhook_status: "failed",
        alchemy_webhook_error: error_msg
      )
      Rails.logger.error("✗ Failed to update webhook: #{error_msg}")
    end
  rescue => e
    Rails.logger.error("Error updating Alchemy webhook for wallet ##{id}: #{e.message}")
    update_columns(
      alchemy_webhook_status: "failed",
      alchemy_webhook_error: e.message
    )
    # Don't raise - allow wallet update to continue even if webhook fails
  end
  
  # Delete Alchemy webhook before wallet is destroyed
  def delete_alchemy_webhook
    return unless alchemy_webhook_id.present?
    token = auth_token
    return unless token.present?
    
    Rails.logger.info("Deleting Alchemy webhook #{alchemy_webhook_id} for wallet ##{id}")
    
    client = AlchemyWebhookClient.new(auth_token: token, debug: true)
    result = client.delete_webhook(webhook_id: alchemy_webhook_id)
    
    if result[:success]
      Rails.logger.info("✓ Webhook deleted successfully")
    else
      error_msg = result[:error] || "Unknown error"
      Rails.logger.error("✗ Failed to delete webhook: #{error_msg}")
      # Don't raise - allow wallet deletion to continue even if webhook deletion fails
    end
  rescue => e
    Rails.logger.error("Error deleting Alchemy webhook for wallet ##{id}: #{e.message}")
    # Don't raise - allow wallet deletion to continue even if webhook deletion fails
  end
end
