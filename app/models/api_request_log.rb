class ApiRequestLog < ApplicationRecord
  include AlchemyWebhookMethods

  belongs_to :admin_user, optional: true

  POLYMARKET_CTF_CONTRACT = "0x4d97dcd97ec945f40cf65f87097ace5ea0476045".freeze
  POLYMARKET_EXCHANGE = "0x4bfb41d5b3570defd03c39a9a4d8de6bd8b8982e".freeze
  
  # Retry schedule: 5s, 15s, 45s, 2min, 5min
  RETRY_DELAYS = [5.seconds, 15.seconds, 45.seconds, 2.minutes, 5.minutes].freeze
  MAX_RETRY_ATTEMPTS = 5

  # Associations
  has_many :polymarket_trades, dependent: :nullify
  has_many :enrichment_logs, dependent: :destroy
  has_many :simple_trades, dependent: :destroy

  # Callbacks
  # after_create :enrich_polymarket_transaction, if: :polymarket_transaction?

  after_create :generate_simple_trade!

  # Scopes
  scope :polymarket_transactions, -> {
    where("content::text ILIKE ?", "%#{POLYMARKET_CTF_CONTRACT}%")
      .where("content::text ILIKE ANY(ARRAY['%erc1155%', '%USDCE%'])")
  }
  
  scope :unenriched_polymarket, -> {
    polymarket_transactions
      .left_joins(:polymarket_trades)
      .where(polymarket_trades: { id: nil })
  }
  
  scope :pending_retry, -> {
    where("next_retry_at IS NOT NULL AND next_retry_at <= ?", Time.current)
  }
  
  scope :failed_enrichment, -> {
    polymarket_transactions
      .left_joins(:polymarket_trades)
      .where(polymarket_trades: { id: nil })
      .where("enrichment_attempts >= ?", MAX_RETRY_ATTEMPTS)
  }

  def wallet
    # get webhookId from content
    webhook_id = content["webhookId"]
    return nil unless webhook_id

    # get wallet from webhookId
    wallet = Wallet.find_by(alchemy_webhook_id: webhook_id)
  end

  def admin_user
    wallet&.admin_user
  end

  def generate_simple_trade!
    unless admin_user
      destroy!
      return nil
    end
    # Extract trade data from webhook
    trade_data = extract_trade_data!
    return nil unless trade_data

    # Determine maker/taker using Polymarket Data API
    # This must happen before the watcher loop so trade_type_filter can be applied
    source_address = (trade_data[:proxy_wallet] || trade_data[:user]).to_s.downcase
    begin
      client = PolymarketClient.new
      trade_type = client.determine_trade_type(source_address, trade_data[:transaction_hash])
      trade_data[:maker_or_taker] = trade_type # 'TAKER', 'MAKER', or nil
      Rails.logger.info("Source trade type for #{trade_data[:transaction_hash]}: #{trade_type || 'unknown (defaults to TAKER)'}")
    rescue => e
      Rails.logger.warn("Failed to determine trade type: #{e.message} (defaulting to nil/taker)")
      trade_data[:maker_or_taker] = nil
    end

    # Extract market data to get game_start_time and neg_risk
    market_data_array = extract_market_data!
    return nil unless market_data_array&.any?

    market_data = market_data_array.first
    return nil unless market_data

    created_count = 0
    CopybotWatcher.enabled.where(polymarket_account: admin_user.polymarket_accounts).each do |watcher|
      trade_addr = source_address
      watcher_addr = watcher.source_wallet_address.to_s.downcase
      next unless watcher_addr == trade_addr

      # Deduplication: skip if a SimpleTrade already exists for this tx + watcher
      if SimpleTrade.exists?(transaction_hash: trade_data[:transaction_hash], copybot_watcher_id: watcher.id)
        Rails.logger.info("Skipping duplicate: SimpleTrade already exists for tx #{trade_data[:transaction_hash]} + watcher ##{watcher.id}")
        created_count += 1 # Count as handled so we don't destroy the log
        next
      end

      # Apply trade_type_filter: skip trades that don't match the watcher's filter
      if trade_data[:maker_or_taker].present?
        if watcher.taker_only? && trade_data[:maker_or_taker] == 'MAKER'
          Rails.logger.info("Skipping MAKER trade for taker_only watcher ##{watcher.id}")
          next
        elsif watcher.maker_only? && trade_data[:maker_or_taker] == 'TAKER'
          Rails.logger.info("Skipping TAKER trade for maker_only watcher ##{watcher.id}")
          next
        end
      end

      SimpleTrade.create_from_trade_and_market_data(
        api_request_log: self,
        trade_data: trade_data,
        market_data: market_data,
        copybot_watcher: watcher,
        admin_user: admin_user
      )
      created_count += 1
    end

    # No CopybotWatcher handles this trade — delete the log
    if created_count.zero?
      destroy!
    end
  end

  def extract_trade_data!
    extract_trade_data = ::Polymarket::Extractor.new(self).extract_trade_data!
    return nil unless extract_trade_data

    extract_trade_data
  end

  def extract_market_data!
    trade_data = extract_trade_data!
    return nil unless trade_data

    extract_market_data = ::Polymarket::Market.new(debug: true).find_market_by_token_id(trade_data[:clob_token_id])
    return nil unless extract_market_data

    extract_market_data[:market_data]
  end

  # Instance methods
  def polymarket_transaction?
    return false unless content.present?
    
    content_str = content.is_a?(String) ? content : content.to_json
    content_str.downcase.include?(POLYMARKET_CTF_CONTRACT.downcase) &&
      (content_str.downcase.include?('erc1155') || content_str.downcase.include?('usdce'))
  end

  # Public method to retry enrichment (called via .delay)
  def retry_enrichment(attempt = 1)
    # Skip if already has a trade
    return if polymarket_trades.any?
    
    Rails.logger.info("Retry enrichment attempt #{attempt}/#{MAX_RETRY_ATTEMPTS} for ApiRequestLog ##{id}")
    
    # Update attempt counter
    update_column(:enrichment_attempts, attempt)
    
    # Try to enrich
    enricher = ::PolymarketEnricher.new(debug: attempt == MAX_RETRY_ATTEMPTS) # Debug on last attempt
    
    result = nil
    ::EnrichmentLog.log_enrichment(self) do
      result = enricher.enrich_and_save(self, force_update: true)
    end
    
    if result
      # SUCCESS!
      Rails.logger.info("✓ Successfully enriched ApiRequestLog ##{id} on attempt #{attempt}")
      update_columns(
        next_retry_at: nil,
        enrichment_error: nil
      )
    elsif attempt < MAX_RETRY_ATTEMPTS
      # Schedule next retry using .delay
      next_delay = RETRY_DELAYS[attempt]
      next_retry_time = next_delay.from_now
      
      update_columns(
        next_retry_at: next_retry_time,
        enrichment_error: "Market not indexed yet (attempt #{attempt})"
      )
      
      # Use .delay to schedule next retry
      delay(run_at: next_retry_time).retry_enrichment(attempt + 1)
      
      Rails.logger.info("→ Scheduled retry #{attempt + 1}/#{MAX_RETRY_ATTEMPTS} for ApiRequestLog ##{id} at #{next_retry_time}")
    else
      # MAX ATTEMPTS REACHED
      Rails.logger.warn("✗ Failed to enrich ApiRequestLog ##{id} after #{MAX_RETRY_ATTEMPTS} attempts")
      update_columns(
        next_retry_at: nil,
        enrichment_error: "Failed after #{MAX_RETRY_ATTEMPTS} attempts - market may not exist in Polymarket API"
      )
    end
  rescue => e
    Rails.logger.error("Error in retry_enrichment for ApiRequestLog ##{id}: #{e.message}")
    update_column(:enrichment_error, e.message)
  end

  private

  def enrich_polymarket_transaction
    ::EnrichmentLog.log_enrichment(self) do
      enricher = ::PolymarketEnricher.new(debug: false)
      result = enricher.enrich_and_save(self, force_update: true)
      
      # If enrichment failed (returned nil), schedule retry using .delay
      if result.nil?
        Rails.logger.info("Initial enrichment failed for ApiRequestLog ##{id}, scheduling retry in 5s")
        
        update_columns(
          enrichment_attempts: 1,
          next_retry_at: 5.seconds.from_now,
          enrichment_error: "Initial enrichment failed - market not indexed yet"
        )
        
        # Use .delay to schedule retry
        delay(run_at: 5.seconds.from_now).retry_enrichment(1)
      else
        # SUCCESS on first attempt
        Rails.logger.info("✓ Successfully enriched ApiRequestLog ##{id} on first attempt")
        update_columns(
          enrichment_attempts: 1,
          next_retry_at: nil,
          enrichment_error: nil
        )
      end
      
      result
    end
  rescue => e
    Rails.logger.error("Failed to enrich Polymarket transaction for ApiRequestLog ##{id}: #{e.message}")
    update_columns(
      enrichment_error: e.message,
      enrichment_attempts: (enrichment_attempts || 0) + 1
    )
  end
end