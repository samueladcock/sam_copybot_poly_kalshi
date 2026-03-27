namespace :simple_trades do
  desc "Sync trade statuses: re-poll recent stuck trades, backfill last_response, and settle stale open trades (48h+). Env: LOOKBACK_HOURS (default: 1), SETTLE_AFTER_HOURS (default: 48), SETTLE_BATCH_SIZE (default: 500)."
  task sync: :environment do
    lookback_hours = (ENV['LOOKBACK_HOURS'] || 1).to_f
    settle_hours = (ENV['SETTLE_AFTER_HOURS'] || 48).to_f
    settle_batch = (ENV['SETTLE_BATCH_SIZE'] || 500).to_i

    puts("[TradeSync] Starting sync (lookback: #{lookback_hours}h, settle after: #{settle_hours}h, batch: #{settle_batch})...")

    # 1. Recent stuck trades: open for 5min–48h — re-enqueue poll job to resume monitoring.
    #    Excludes trades older than settle_hours (section 2 handles those directly).
    stuck = SimpleTrade
      .joins(:copybot_watcher)
      .where(status: :open)
      .where.not(order_id: nil)
      .where("simple_trades.created_at < ?", 5.minutes.ago)
      .where("simple_trades.created_at >= ?", settle_hours.hours.ago)

    puts("[TradeSync] Re-polling #{stuck.count} stuck trade(s)")
    stuck.find_each do |trade|
      SimpleTradeOrderPollJob.perform_later(trade.id)
    end

    # 2. Backfill last_response for recently filled trades (Polymarket only).
    #    Some filled trades still have the POST /order response instead of the
    #    richer GET /data/order format needed for reporting.
    recent_filled = SimpleTrade
      .joins(:copybot_watcher)
      .where(copybot_watchers: { execution_platform: 'polymarket' })
      .where(status: [:filled, :partially_filled])
      .where.not(order_id: nil)
      .where("simple_trades.updated_at > ?", lookback_hours.hours.ago)

    needs_update = recent_filled.select do |trade|
      resp = trade.last_response
      resp.is_a?(Hash) && resp['size_matched'].nil?
    end

    puts("[TradeSync] Re-polling #{needs_update.count} filled trade(s) needing last_response update")
    needs_update.each do |trade|
      SimpleTradeOrderPollJob.perform_later(trade.id)
    end

    puts("[TradeSync] Enqueued #{stuck.count + needs_update.count} poll job(s)")

    # 3. Stale open trades (48h+ old) — check API and force-settle to terminal status.
    #    These are trades the poll job failed to resolve (e.g. due to API errors or crashes).
    #    Market (FAK) orders should never be open this long; limit orders open 48h+
    #    with no fills are effectively dead.
    #    Processes in batches to avoid API rate limits and long runtimes.
    stale = SimpleTrade
      .where(status: :open)
      .where("simple_trades.created_at < ?", settle_hours.hours.ago)
      .order(created_at: :asc)
      .limit(settle_batch)

    stale_total = SimpleTrade.where(status: :open).where("simple_trades.created_at < ?", settle_hours.hours.ago).count
    puts("[TradeSync] Settling #{stale.count} of #{stale_total} stale trade(s) (open > #{settle_hours}h)")
    settled_count = 0

    stale.find_each do |trade|
      watcher = trade.copybot_watcher

      # Trades without a watcher or order_id can't be polled — mark as expired.
      # Use update_columns to skip validations (orphaned trades fail the
      # order_id_requires_watcher validation).
      unless watcher && trade.order_id.present?
        reason = watcher ? "no order_id" : "no copybot_watcher"
        trade.update_columns(status: SimpleTrade.statuses[:expired], last_checked_at: Time.current, error: "Settled by sync: #{reason}")
        settled_count += 1
        puts("[TradeSync] Settled ##{trade.id} → expired (#{reason})")
        next
      end

      original_size = trade.size.to_f
      filled = trade.filled_size.to_f
      new_status = nil
      api_resp = nil
      error_msg = nil
      filled_usdc_from_api = nil

      if watcher.platform_kalshi?
        kalshi_account = watcher.kalshi_account
        unless kalshi_account&.ready_to_trade?
          trade.update!(status: :expired, last_checked_at: Time.current, error: "Settled by sync: Kalshi account not ready")
          settled_count += 1
          puts("[TradeSync] Settled ##{trade.id} → expired (Kalshi account not ready)")
          next
        end

        order = kalshi_account.client.get_order(trade.order_id)
        api_resp = order

        if order
          raw = order["status"].to_s.downcase
          api_filled = order["fill_count_fp"].to_f
          initial = order["initial_count_fp"].to_f
          original_size = initial if initial > 0
          filled = api_filled if api_filled > filled

          new_status = case raw
          when "executed" then :filled
          when "canceled"
            filled > 0 && filled < original_size ? :partially_filled : :expired
          when "resting"
            # Still active on Kalshi — re-enqueue poll job, don't force-settle
            SimpleTradeOrderPollJob.perform_later(trade.id)
            puts("[TradeSync] Trade ##{trade.id} still resting on Kalshi, re-enqueued poll")
            next
          else
            :expired
          end

          taker_cost = order["taker_fill_cost_dollars"].to_f
          maker_cost = order["maker_fill_cost_dollars"].to_f
          fill_cost = [taker_cost, maker_cost].max
          error_msg = "Settled by sync: Kalshi status=#{raw}, filled=#{filled}/#{original_size}"
        else
          new_status = filled > 0 ? :partially_filled : :expired
          error_msg = "Settled by sync: Kalshi order not found"
        end
      else
        # Polymarket
        account = watcher.polymarket_account
        unless account
          trade.update!(status: :expired, last_checked_at: Time.current, error: "Settled by sync: Polymarket account not found")
          settled_count += 1
          puts("[TradeSync] Settled ##{trade.id} → expired (Polymarket account not found)")
          next
        end

        client = PolymarketClobClient.new(account: account)
        resp = client.get_order(trade.order_id)
        api_resp = resp

        if resp
          raw = (resp['status'] || '').to_s.downcase

          # Handle both response formats:
          # GET /data/order: size_matched, original_size
          # POST /order:     takingAmount (shares), makingAmount (USDC)
          size_matched = (resp['size_matched'] || 0).to_f
          taking_amount = (resp['takingAmount'] || 0).to_f
          api_filled = [size_matched, taking_amount].max
          filled = api_filled if api_filled > filled

          api_original = (resp['original_size'] || 0).to_f
          original_size = api_original if api_original > 0

          # Capture USDC value from POST response if available
          making_amount = (resp['makingAmount'] || 0).to_f
          filled_usdc_from_api = making_amount if making_amount > 0

          new_status = case raw
          when 'matched', 'filled' then :filled
          when 'cancelled', 'canceled', 'expired'
            if filled >= original_size && filled > 0 then :filled
            elsif filled > 0 then :partially_filled
            else :expired
            end
          when 'live', 'open'
            # Still active on Polymarket — re-enqueue poll job, don't force-settle
            SimpleTradeOrderPollJob.perform_later(trade.id)
            puts("[TradeSync] Trade ##{trade.id} still live on Polymarket (API: #{raw}), re-enqueued poll")
            next
          else
            :expired
          end
          error_msg = "Settled by sync: API status=#{raw}, filled=#{filled}/#{original_size}"
        else
          # Order not found — check trades endpoint for fill evidence
          begin
            trades_resp = client.get_trades(asset_id: trade.clob_token_id)
            trades_data = trades_resp.is_a?(Hash) ? (trades_resp['data'] || []) : Array(trades_resp)
            matching = trades_data.select do |t|
              t['taker_order_id'] == trade.order_id ||
                (t['maker_orders'] || []).any? { |m| m['order_id'] == trade.order_id }
            end

            if matching.any?
              total_filled = matching.sum { |t| t['size'].to_f }
              filled = total_filled if total_filled > filled
            end
          rescue => e
            puts("[TradeSync] Failed trades lookup for ##{trade.id}: #{e.message}")
          end

          # Also check last_response for transaction evidence (POST /order format)
          if filled == 0 && trade.last_response.is_a?(Hash) && trade.last_response['transactionsHashes'].present?
            filled = trade.last_response['takingAmount'].to_f
            filled = trade.filled_size.to_f if filled == 0
            making = trade.last_response['makingAmount'].to_f
            filled_usdc_from_api = making if making > 0
          end

          new_status = if filled >= original_size && filled > 0 then :filled
          elsif filled > 0 then :partially_filled
          else :expired
          end
          error_msg = "Settled by sync: order not found, filled=#{filled}/#{original_size}"
        end
      end

      # Only update if we determined a new terminal status
      next unless new_status

      update_attrs = {
        status: new_status,
        last_checked_at: Time.current,
        error: error_msg
      }
      update_attrs[:last_response] = api_resp if api_resp
      update_attrs[:filled_size] = filled if filled > trade.filled_size.to_f
      # Prefer actual USDC from API (makingAmount) over calculated estimate
      if filled_usdc_from_api && filled_usdc_from_api > 0
        update_attrs[:filled_usdc] = filled_usdc_from_api.round(6)
      elsif filled > 0 && trade.price.to_f > 0
        update_attrs[:filled_usdc] = (filled * trade.price.to_f).round(6)
      end

      trade.update!(update_attrs)
      settled_count += 1
      puts("[TradeSync] Settled ##{trade.id} → #{new_status} (#{error_msg})")

      # Small delay between API calls to avoid rate limiting
      sleep(0.2)
    rescue => e
      puts("[TradeSync] Error settling ##{trade.id}: #{e.message}")
    end

    remaining = stale_total - settled_count

    # 4. Orphaned pending trades — pending with no order_id means the order was never placed
    #    (e.g., mapping failed, API error before submission, or job crashed mid-execution).
    #    These will never progress, so delete them to keep the queue clean.
    orphaned_pending = SimpleTrade
      .where(status: :pending)
      .where(order_id: nil)
      .where("simple_trades.created_at < ?", 5.minutes.ago)

    orphaned_count = orphaned_pending.count
    if orphaned_count > 0
      puts("[TradeSync] Cleaning up #{orphaned_count} orphaned pending trade(s) (no order_id)")
      orphaned_pending.find_each do |trade|
        puts("[TradeSync] Deleting pending trade ##{trade.id} (created #{trade.created_at}, no order placed)")
        trade.destroy
      end
    end

    puts("[TradeSync] Done — settled #{settled_count} stale trade(s), #{remaining > 0 ? "#{remaining} remaining" : 'all caught up'}, deleted #{orphaned_count} orphaned pending, enqueued #{stuck.count + needs_update.count} poll job(s)")
  end
end
