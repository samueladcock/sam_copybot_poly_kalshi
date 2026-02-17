# DEPRECATED: This model is no longer used. It was part of the old PolymarketTrade
# enrichment pipeline. Do not add new features, references, or logic here.
# This file is kept only for existing data and migrations.
class EnrichmentLog < ApplicationRecord
  # Associations
  belongs_to :admin_user, optional: true
  belongs_to :api_request_log
  belongs_to :polymarket_trade, optional: true
  
  # Enums
  enum status: {
    processing: 0,
    success: 1,
    failed: 2,
    skipped: 3
  }
  
  # Validations
  validates :api_request_log, presence: true
  validates :status, presence: true
  
  # Scopes
  scope :recent, -> { order(created_at: :desc) }
  scope :successful, -> { where(status: :success) }
  scope :failed_attempts, -> { where(status: :failed) }
  scope :skipped_attempts, -> { where(status: :skipped) }
  
  # Callbacks
  before_create :set_started_at
  before_create :assign_admin_user_from_sources
  before_save :calculate_duration
  
  # Class methods
  def self.log_enrichment(api_request_log, &block)
    log = create!(
      api_request_log: api_request_log,
      status: :processing,
      started_at: Time.current
    )
    
    begin
      result = yield
      log.handle_result(result)
      log
    rescue => e
      log.handle_error(e)
      log
    end
  end
  
  # Instance methods
  def handle_result(result)
    self.completed_at = Time.current
    
    if result.nil?
      # No enrichment data returned
      self.status = :skipped
      self.result_type = "no_polymarket_activity"
      self.reason = "ApiRequestLog does not contain Polymarket activity"
    elsif result.is_a?(Hash) && result[:trade_data].nil?
      # Enrichment ran but no trade data extracted
      self.status = :skipped
      self.result_type = "no_trade_data"
      self.reason = result[:reason] || "No trade data could be extracted"
      self.raw_enrichment_data = result
    elsif result.is_a?(PolymarketTrade)
      # Trade was created - don't store extracted_data to prevent TOAST bloat
      # The data is already in PolymarketTrade.raw_data, no need to duplicate
      self.status = :success
      self.result_type = "trade_created"
      self.reason = "Successfully created PolymarketTrade ##{result.id}"
      self.polymarket_trade = result
      # self.extracted_data = result.raw_data  # Removed to prevent TOAST bloat
    elsif result == :already_exists
      # Trade already exists
      self.status = :skipped
      self.result_type = "already_exists"
      self.reason = "PolymarketTrade already exists for this transaction"
    else
      # Unknown result
      self.status = :skipped
      self.result_type = "unknown"
      self.reason = "Enrichment completed with unknown result type"
    end
    
    save!
  end
  
  def handle_error(error)
    self.status = :failed
    self.result_type = "error"
    self.reason = "Enrichment failed with error"
    self.error_message = "#{error.class}: #{error.message}\n#{error.backtrace.first(5).join("\n")}"
    self.completed_at = Time.current
    save!
  end
  
  def success?
    status == "success"
  end
  
  def failed?
    status == "failed"
  end
  
  def skipped?
    status == "skipped"
  end
  
  def summary
    case status
    when "success"
      "✅ #{reason}"
    when "failed"
      "❌ #{reason}: #{error_message&.lines&.first}"
    when "skipped"
      "⏭️  #{reason}"
    else
      "⏳ Processing..."
    end
  end
  
  private
  
  def set_started_at
    self.started_at ||= Time.current
  end
  
  def calculate_duration
    if started_at && completed_at
      self.duration_seconds = completed_at - started_at
    end
  end

  def assign_admin_user_from_sources
    # CRITICAL: Prioritize api_request_log's admin_user to prevent data leak
    # The api_request_log represents the webhook owner (who should own this enrichment)
    self.admin_user ||= api_request_log&.admin_user || polymarket_trade&.admin_user
  end
end

