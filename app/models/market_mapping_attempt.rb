class MarketMappingAttempt < ApplicationRecord
  belongs_to :admin_user, optional: true
  belongs_to :simple_trade, optional: true

  scope :matched, -> { where(matched: true) }
  scope :unmatched, -> { where(matched: false) }
  scope :by_method, ->(method) { where(match_method: method) }
  scope :high_confidence, -> { where("confidence >= ?", 0.8) }
  scope :recent, -> { order(created_at: :desc) }
end
