# DEPRECATED: This model is no longer used. Trade processing now goes through SimpleTrade
# and CopybotWatcherProcessor. Do not add new features, references, or logic here.
# This file is kept only for existing data and migrations.
class PolymarketTrade < ApplicationRecord
  include ActionView::Helpers::DateHelper
  
  # Associations
  belongs_to :admin_user, optional: true
  belongs_to :api_request_log, optional: true
  belongs_to :wallet, optional: true
  has_one :enrichment_log, dependent: :nullify
  has_many :polymarket_orders, dependent: :nullify
  
  # Enums
  enum status: {
    pending: 0,
    enriching: 1,
    enriched: 2,
    copied: 3,
    failed: 4
  }
  
  # Validations
  validates :transaction_hash, presence: true
  validates :status, presence: true
  
  # Scopes
  scope :recent, -> { order(created_at: :desc) }
  scope :by_transaction, ->(hash) { where(transaction_hash: hash) }
  scope :by_wallet, ->(address) { where("user_address = ? OR proxy_wallet = ?", address, address) }
  scope :buys, -> { where(side: "BUY") }
  scope :sells, -> { where(side: "SELL") }
  
  # Event timing scopes
  scope :with_start_time, -> { where.not(event_start_time: nil) }
  scope :missing_start_time, -> { 
    where(event_start_time: nil)
      .where(category: ['NFL', 'NBA', 'MLB', 'NHL', 'Soccer', 'UFC', 'Tennis', 'Boxing'])
  }
  scope :upcoming_events, -> { 
    where('event_start_time > ?', Time.current).order(event_start_time: :asc)
  }
  scope :orders_expiring_soon, -> {
    where('event_start_time IS NOT NULL')
      .where('event_start_time > ?', Time.current)
      .where('event_start_time < ?', 1.hour.from_now)
  }
  
  # Callbacks
  before_create :set_enriched_at
  after_commit :enqueue_copybot_watchers, on: :create
  before_validation :assign_admin_user_from_sources, on: :create
  
  # Class methods
  def self.create_from_enriched_data(enriched_data, api_request_log: nil)
    trade_data = enriched_data[:trade_data]&.first
    return nil unless trade_data
    
    # Extract timing information
    transaction_occurred_at = if trade_data[:timestamp]
      Time.at(trade_data[:timestamp])
    elsif trade_data[:block_number]
      # Fallback to created_at if we can't get timestamp
      api_request_log&.created_at
    end
    
    webhook_received_at = api_request_log&.created_at
    
    # Find wallet - CRITICAL: Must scope to api_request_log's admin_user to prevent data leak!
    wallet = if trade_data[:user] || trade_data[:proxy_wallet]
      address = (trade_data[:user] || trade_data[:proxy_wallet]).downcase
      
      # If we have api_request_log with admin_user, scope the wallet lookup
      if api_request_log&.admin_user_id
        Wallet.find_by(address: address, admin_user_id: api_request_log.admin_user_id)
      else
        # Fallback to unscoped lookup (for backwards compatibility)
        Wallet.find_by(address: address)
      end
    end

    if wallet.blank?
      Rails.logger.error("Wallet not found for trade: #{trade_data[:transaction_hash]}")
      return nil
    end
    
    create!(
      api_request_log: api_request_log,
      wallet: wallet,
      
      # Transaction identifiers
      transaction_hash: trade_data[:transaction_hash],
      block_number: trade_data[:block_number],
      
      # Trade details
      trade_type: trade_data[:type],
      side: trade_data[:side],
      amount_usdc: trade_data[:amount_usdc],
      price: trade_data[:price],
      size: trade_data[:size],
      timestamp: trade_data[:timestamp],
      
      # Market information
      market_title: trade_data[:market],
      outcome: trade_data[:outcome],
      slug: trade_data[:slug],
      event_slug: trade_data[:event_slug],
      outcome_index: trade_data[:outcome_index],
      
      # Token/Asset details
      condition_id: trade_data[:condition_id],
      asset: trade_data[:asset],
      token_id: trade_data[:token_id],
      token_amount_hex: trade_data[:token_amount_hex],
      shares: trade_data[:shares],
      
      # User information
      user_address: trade_data[:user],
      proxy_wallet: trade_data[:proxy_wallet] || trade_data[:user],
      
      # Event timing data
      event_title: trade_data[:event_title],
      event_start_time: trade_data[:event_start_time],
      event_end_time: trade_data[:event_end_time],
      game_id: trade_data[:game_id],
      
      # Additional metadata
      category: trade_data[:category],
      description: trade_data[:description],
      icon_url: trade_data[:icon],
      raw_data: trade_data,
      raw_json: trade_data[:raw_json],
      
      # Timing tracking
      transaction_occurred_at: transaction_occurred_at,
      webhook_received_at: webhook_received_at,
      
      # Status
      status: :enriched
    )
  end
  
  # Instance methods
  def transaction_url
    "https://polygonscan.com/tx/#{transaction_hash}" if transaction_hash
  end
  
  def market_url
    "https://polymarket.com/event/#{event_slug}" if event_slug
  end
  
  def time_to_enrich
    return nil unless webhook_received_at && enriched_at
    enriched_at - webhook_received_at
  end
  
  def time_from_transaction
    return nil unless transaction_occurred_at && webhook_received_at
    webhook_received_at - transaction_occurred_at
  end
  
  # Trading details for copying the trade
  def trading_details
    {
      market_title: market_title,
      outcome: outcome,
      side: side,
      price: price,
      shares: shares,
      size: size,
      amount_usdc: amount_usdc,
      condition_id: condition_id,
      token_id: token_id,
      slug: slug,
      market_url: market_url
    }
  end
  
  # Human-readable summary
  def summary
    "#{side} #{shares} shares of '#{outcome}' in '#{market_title}' at $#{price} (Total: $#{amount_usdc})"
  end
  
  # Event timing methods
  def event_has_start_time?
    event_start_time.present?
  end

  def time_until_event
    return nil unless event_start_time
    if event_start_time > Time.current
      "in #{distance_of_time_in_words(Time.current, event_start_time)}"
    else
      "started #{distance_of_time_in_words(event_start_time, Time.current)} ago"
    end
  end

  # Order expiry (10 minutes before event start)
  def default_expiry_time
    return nil unless event_start_time
    event_start_time - 10.minutes
  end

  def expiry_passed?
    return false unless default_expiry_time
    Time.current > default_expiry_time
  end

  def time_until_expiry
    return nil unless default_expiry_time
    return "expired" if expiry_passed?
    "#{distance_of_time_in_words_to_now(default_expiry_time)}"
  end

  # Status indicators
  def timing_status
    return :no_time unless event_has_start_time?
    return :expired if expiry_passed?
    
    time_left = event_start_time - Time.current
    if time_left < 10.minutes
      :critical  # Red - order expiry imminent
    elsif time_left < 1.hour
      :warning   # Yellow - approaching
    else
      :ok        # Green - plenty of time
    end
  end

  # Check if this is a sports market that should have timing
  def sports_market?
    ['NFL', 'NBA', 'MLB', 'NHL', 'Soccer', 'UFC', 'Tennis', 'Boxing'].include?(category)
  end

  def missing_start_time?
    sports_market? && !event_has_start_time?
  end
  
  private
  
  def set_enriched_at
    self.enriched_at ||= Time.current if enriched? || copied?
  end

  def enqueue_copybot_watchers
    CopybotWatcherJob.perform_later(id)
  end

  def assign_admin_user_from_sources
    # CRITICAL: Prioritize api_request_log's admin_user to prevent data leak
    # The api_request_log represents the webhook owner (who should own this trade)
    self.admin_user ||= api_request_log&.admin_user || wallet&.admin_user
  end
end

