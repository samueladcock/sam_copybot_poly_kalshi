class PasswordResetToken < ApplicationRecord
  belongs_to :admin_user

  before_validation :generate_token, on: :create
  before_validation :set_expiry, on: :create

  validates :token, presence: true, uniqueness: true

  scope :active, -> { where(used_at: nil).where('expires_at > ?', Time.current) }
  scope :expired, -> { where('expires_at <= ?', Time.current) }
  scope :used, -> { where.not(used_at: nil) }

  def active?
    used_at.nil? && expires_at > Time.current
  end

  def expired?
    expires_at <= Time.current
  end

  def used?
    used_at.present?
  end

  def mark_as_used!
    update!(used_at: Time.current)
  end

  private

  def generate_token
    self.token ||= SecureRandom.urlsafe_base64(32)
  end

  def set_expiry
    # Token expires in 24 hours by default
    self.expires_at ||= 24.hours.from_now
  end
end
