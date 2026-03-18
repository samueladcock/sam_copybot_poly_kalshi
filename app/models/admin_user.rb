class AdminUser < ApplicationRecord
  # Include default devise modules. Others available are:
  # :confirmable, :lockable, :timeoutable, :trackable and :omniauthable
  devise :database_authenticatable, 
         :recoverable, :rememberable, :validatable

  has_one_attached :avatar
  has_many :polymarket_accounts, dependent: :destroy
  has_many :kalshi_accounts, dependent: :destroy
  has_many :password_reset_tokens, dependent: :destroy

  enum role: { basic: 0, superadmin: 1 }

  def name 
    "#{first_name} #{last_name}"
  end
end
