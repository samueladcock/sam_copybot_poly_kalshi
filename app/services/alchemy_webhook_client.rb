class AlchemyWebhookClient
  include HTTParty
  base_uri "https://dashboard.alchemy.com/api"
  default_timeout 10
  
  # Network for Polymarket (Polygon Mainnet)
  # Note: API uses MATIC_MAINNET (with underscore) - tested and confirmed
  NETWORK = "MATIC_MAINNET"
  WEBHOOK_TYPE = "ADDRESS_ACTIVITY"
  
  def initialize(auth_token:, debug: false)
    @auth_token = auth_token
    @debug = debug
    @headers = {
      "Content-Type" => "application/json",
      "X-Alchemy-Token" => auth_token
    }
  end
  
  def log_debug(message)
    Rails.logger.debug("AlchemyWebhookClient: #{message}") if @debug
  end
  
  # Create a new webhook for an address
  # @param address [String] Wallet address to monitor
  # @param webhook_url [String] URL where webhooks should be sent
  # @return [Hash] Response with :success, :webhook_id, :error
  def create_webhook(address:, webhook_url:)
    log_debug("Creating webhook for address: #{address}")
    
    # Use string keys as the API expects JSON with string keys
    payload = {
      "network" => NETWORK,
      "webhook_type" => WEBHOOK_TYPE,
      "webhook_url" => webhook_url,
      "addresses" => [address]
    }
    
    log_debug("Payload: #{payload.inspect}")
    log_debug("Payload JSON: #{payload.to_json}")
    log_debug("Headers: #{@headers.inspect}")
    
    response = self.class.post("/create-webhook", 
      body: payload.to_json,
      headers: @headers
    )
    
    log_debug("Response status: #{response.code}")
    log_debug("Response headers: #{response.headers.inspect}")
    log_debug("Response body: #{response.body}")
    
    # Log the full request for debugging
    if @debug
      Rails.logger.debug("Full request URL: #{self.class.base_uri}/create-webhook")
      Rails.logger.debug("Request method: POST")
    end
    
    if response.success?
      parsed = response.parsed_response
      # API returns webhook ID in data.id per the API spec
      webhook_id = parsed.dig("data", "id") || parsed["id"] || parsed["webhook_id"]
      
      if webhook_id
        log_debug("✓ Webhook created successfully: #{webhook_id}")
        {
          success: true,
          webhook_id: webhook_id,
          data: parsed
        }
      else
        log_debug("⚠️ Webhook created but no ID in response: #{parsed.inspect}")
        {
          success: false,
          error: "Webhook created but no ID returned",
          response: parsed
        }
      end
    else
      error_msg = parse_error(response)
      log_debug("✗ Failed to create webhook: #{error_msg}")
      {
        success: false,
        error: error_msg,
        response: response.parsed_response
      }
    end
  rescue => e
    Rails.logger.error("AlchemyWebhookClient.create_webhook error: #{e.message}")
    Rails.logger.error(e.backtrace.join("\n"))
    {
      success: false,
      error: e.message
    }
  end
  
  # Update an existing webhook with a new address
  # @param webhook_id [String] Alchemy webhook ID
  # @param address [String] New wallet address to monitor
  # @return [Hash] Response with :success, :error
  def update_webhook(webhook_id:, address:)
    log_debug("Updating webhook #{webhook_id} with address: #{address}")
    
    payload = {
      addresses: [address]
    }
    
    response = self.class.patch("/update-webhook/#{webhook_id}",
      body: payload.to_json,
      headers: @headers
    )
    
    log_debug("Response status: #{response.code}")
    log_debug("Response body: #{response.body}")
    
    if response.success?
      log_debug("✓ Webhook updated successfully")
      {
        success: true,
        data: response.parsed_response
      }
    else
      error_msg = parse_error(response)
      log_debug("✗ Failed to update webhook: #{error_msg}")
      {
        success: false,
        error: error_msg,
        response: response.parsed_response
      }
    end
  rescue => e
    Rails.logger.error("AlchemyWebhookClient.update_webhook error: #{e.message}")
    Rails.logger.error(e.backtrace.join("\n"))
    {
      success: false,
      error: e.message
    }
  end
  
  # Delete a webhook
  # @param webhook_id [String] Alchemy webhook ID
  # @return [Hash] Response with :success, :error
  def delete_webhook(webhook_id:)
    log_debug("Deleting webhook: #{webhook_id}")
    
    response = self.class.delete("/delete-webhook/?webhook_id=#{webhook_id}",
      headers: @headers
    )
    
    log_debug("Response status: #{response.code}")
    log_debug("Response body: #{response.body}")
    
    if response.success? || response.code == 404
      # 404 means webhook already deleted, which is fine
      log_debug("✓ Webhook deleted successfully")
      {
        success: true,
        data: response.parsed_response
      }
    else
      error_msg = parse_error(response)
      log_debug("✗ Failed to delete webhook: #{error_msg}")
      {
        success: false,
        error: error_msg,
        response: response.parsed_response
      }
    end
  rescue => e
    Rails.logger.error("AlchemyWebhookClient.delete_webhook error: #{e.message}")
    Rails.logger.error(e.backtrace.join("\n"))
    {
      success: false,
      error: e.message
    }
  end
  
  
  private
  
  def parse_error(response)
    parsed = response.parsed_response rescue {}
    
    if parsed.is_a?(Hash)
      parsed["message"] || parsed["error"] || parsed["errorMessage"] || 
      "HTTP #{response.code}: #{response.message}"
    else
      "HTTP #{response.code}: #{response.message}"
    end
  end
end

