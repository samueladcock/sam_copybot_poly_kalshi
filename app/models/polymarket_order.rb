# DEPRECATED: This model is no longer used. All order tracking now goes through SimpleTrade.
# Do not add new features, references, or logic here. This file is kept only for
# existing data and migrations. Use SimpleTrade instead.
class PolymarketOrder < ApplicationRecord
  belongs_to :admin_user, optional: true
  belongs_to :polymarket_account
  belongs_to :polymarket_trade, optional: true

  validates :order_id, presence: true, unless: -> { status_failed? || status_skipped? }

  enum status: {
    open: 'OPEN',
    partially_filled: 'PARTIALLY_FILLED',
    filled: 'FILLED',
    cancelled: 'CANCELLED',
    expired: 'EXPIRED',
    failed: 'FAILED',
    skipped: 'SKIPPED'
  }, _prefix: :status

  def terminal?
    status_filled? || status_cancelled? || status_expired? || status_failed? || status_skipped?
  end

  after_create_commit :enqueue_poll
  after_create_commit :clear_trade_json
  before_validation :assign_admin_user_from_sources, on: :create

  private

  def enqueue_poll
    return if status_failed? || status_filled? || status_skipped?
    begin
    PolymarketOrderPollJob.perform_later(id)
    rescue => e
      # If enqueueing fails (e.g., delayed_jobs table doesn't exist), log the error
      # but don't prevent the order from being created
      Rails.logger.error("Failed to enqueue PolymarketOrderPollJob for order #{id}: #{e.message}")
      Rails.logger.error("This usually means the delayed_jobs table doesn't exist. Run: rails db:migrate")
      # The order can still be polled manually or when the table is created
    end
  end

  def assign_admin_user_from_sources
    self.admin_user ||= polymarket_account&.admin_user || polymarket_trade&.admin_user
  end

  def clear_trade_json
    # Clear JSON from trade after order is placed to prevent TOAST bloat
    # We don't retry orders, so we don't need the JSON anymore
    # All critical fields (price, size, token_id, etc) are in trade columns
    return unless polymarket_trade
    
    polymarket_trade.update_columns(
      raw_data: nil,
      raw_json: nil
    )
  rescue => e
    # Don't fail order creation if JSON clearing fails
    Rails.logger.error("Failed to clear JSON from trade #{polymarket_trade.id}: #{e.message}")
  end
end


