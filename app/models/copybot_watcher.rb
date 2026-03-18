class CopybotWatcher < ApplicationRecord
  # Virtual attribute used only by the admin form to pick an existing Wallet
  attr_accessor :selected_wallet_id
  belongs_to :polymarket_account, optional: true
  belongs_to :kalshi_account, optional: true

  enum trade_type_filter: {
    both: 'both',
    taker_only: 'taker_only',
    maker_only: 'maker_only'
  }

  enum copy_size_mode: {
    percent: 'percent',
    fixed_usdc: 'fixed_usdc'
  }

  enum order_execution_type: {
    limit: 'limit',
    market: 'market'
  }, _prefix: :order_execution

  enum execution_platform: {
    polymarket: 'polymarket',
    kalshi: 'kalshi'
  }, _prefix: :platform

  before_validation :normalize_addresses

  # validates :polymarket_account_id, presence: true, uniqueness: true
  validates :source_wallet_address, presence: true, format: { with: /\A0x[0-9a-fA-F]{40}\z/ }
  validates :copy_size_mode, presence: true
  validates :copy_size_value, presence: true, numericality: true

  validate :validate_platform_account
  validate :validate_copy_size_bounds
  validate :validate_non_negative_integers
  validate :validate_max_days_until_event_start
  validate :validate_market_order_retry

  # Clear the non-matching account when switching platforms
  before_validation :clear_mismatched_account

  scope :enabled, -> { where(enabled: true) }

  # Return the trading account for the current execution platform
  def trading_account
    platform_kalshi? ? kalshi_account : polymarket_account
  end

  private

  def validate_platform_account
    if platform_polymarket? && polymarket_account_id.blank?
      errors.add(:polymarket_account, "is required when execution platform is Polymarket")
    end
    if platform_kalshi? && kalshi_account_id.blank?
      errors.add(:kalshi_account, "is required when execution platform is Kalshi")
    end
  end

  def clear_mismatched_account
    if platform_polymarket?
      self.kalshi_account_id = nil
    elsif platform_kalshi?
      self.polymarket_account_id = nil
    end
  end

  def normalize_addresses
    self.source_wallet_address = source_wallet_address.to_s.downcase
  end

  def validate_copy_size_bounds
    return unless copy_size_value
    if percent?
      errors.add(:copy_size_value, 'must be between 0 and 100 for percent mode') unless copy_size_value.to_f > 0 && copy_size_value.to_f <= 100
    elsif fixed_usdc?
      errors.add(:copy_size_value, 'must be greater than 0') unless copy_size_value.to_f > 0
    end
  end

  def validate_non_negative_integers
    [:max_slippage_cents_buy, :max_slippage_cents_sell, :expire_minutes_before_event_start, :fallback_ttl_minutes, :fallback_expire_minutes_when_event_past].each do |attr|
      val = self.send(attr)
      next if val.nil?
      errors.add(attr, 'must be >= 0') unless val.is_a?(Integer) && val >= 0
    end
    
    # skip_if_event_starts_within_minutes can be negative (allows betting on started games within tolerance)
    val = self.skip_if_event_starts_within_minutes
    if val.present? && !val.is_a?(Integer)
      errors.add(:skip_if_event_starts_within_minutes, 'must be an integer')
    end
  end

  def validate_max_days_until_event_start
    val = self.max_days_until_event_start
    return if val.nil?
    errors.add(:max_days_until_event_start, 'must be a positive integer') unless val.is_a?(Integer) && val > 0
  end

  def validate_market_order_retry
    interval = market_order_retry_interval_seconds
    max_attempts = market_order_max_retry_attempts

    # Both must be set together or both nil
    if interval.present? ^ max_attempts.present?
      errors.add(:base, 'Market order retry requires both interval and max attempts to be set')
      return
    end

    return if interval.nil? && max_attempts.nil?

    errors.add(:market_order_retry_interval_seconds, 'must be >= 1') unless interval.is_a?(Integer) && interval >= 1
    errors.add(:market_order_max_retry_attempts, 'must be >= 1') unless max_attempts.is_a?(Integer) && max_attempts >= 1
    errors.add(:order_execution_type, 'must be market to use retry') unless order_execution_market?
  end
end


