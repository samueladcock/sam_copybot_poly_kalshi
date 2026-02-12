namespace :auto_redeem do
  desc "Run auto redemption for all enabled accounts (Heroku Scheduler: every 30 minutes)"
  task run: :environment do
    accounts = PolymarketAccount.auto_redeem_enabled
    Rails.logger.info("[AutoRedeem] Processing #{accounts.count} account(s) with auto_redeem enabled")

    accounts.find_each do |account|
      Rails.logger.info("[AutoRedeem] Processing account ##{account.id} (#{account.name})")

      unless account.encrypted_funder_key.present?
        Rails.logger.warn("[AutoRedeem] Account ##{account.id} has no private key, skipping")
        next
      end

      unless account.has_gas_funds?
        Rails.logger.warn("[AutoRedeem] Account ##{account.id} has insufficient POL for gas, skipping")
        next
      end

      result = AutoRedeemService.new(account).call
      account.update(last_auto_redeemed_at: Time.current)

      if result[:results].any?
        Rails.logger.info("[AutoRedeem] Account ##{account.id}: Redeemed #{result[:results].length} position(s)")
        result[:results].each do |r|
          Rails.logger.info("[AutoRedeem]   - #{r[:title]} (TX: #{r[:tx_hash]})")
        end
      end

      if result[:errors].any?
        Rails.logger.error("[AutoRedeem] Account ##{account.id}: #{result[:errors].length} error(s)")
        result[:errors].each { |e| Rails.logger.error("[AutoRedeem]   - #{e}") }
      end
    rescue => e
      Rails.logger.error("[AutoRedeem] Account ##{account.id} failed: #{e.message}")
      Rails.logger.error(e.backtrace.first(5).join("\n"))
    end

    Rails.logger.info("[AutoRedeem] Done")
  end
end
