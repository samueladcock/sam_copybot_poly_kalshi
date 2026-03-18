class KalshiAccount < ApplicationRecord
  belongs_to :admin_user

  # Encrypt the RSA private key (needed for RSA-PSS API authentication)
  encrypts :encrypted_private_key

  enum status: { pending: 0, active: 1, error: 2 }

  validates :name, :api_key, presence: true

  def ready_to_trade?
    active? && api_key.present? && encrypted_private_key.present?
  end

  # Return an authenticated Kalshi::Client for this account
  def client
    @client ||= Kalshi::Client.new(
      api_key: api_key,
      private_key_pem: encrypted_private_key,
      environment: environment || "production",
      debug: false
    )
  end

  def test_connection
    return { success: false, error: "Account not ready to trade" } unless ready_to_trade?

    begin
      balance = client.get_balance
      if balance
        update(last_connected_at: Time.current, status: :active)
        # Kalshi returns balance in cents
        dollars = (balance.to_f / 100.0).round(2)
        { success: true, balance: balance, balance_dollars: dollars, message: "Connected! Balance: $#{dollars}" }
      else
        { success: false, error: "No response from API" }
      end
    rescue => e
      { success: false, error: e.message }
    end
  end
end
