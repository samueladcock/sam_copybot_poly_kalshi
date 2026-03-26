class SimpleTradeOrderPollJob < ApplicationJob
  queue_as :default

  def perform(simple_trade_id)
    trade = SimpleTrade.find_by(id: simple_trade_id)
    return unless trade
    return unless trade.order_id.present?

    # Need copybot_watcher to get account
    unless trade.copybot_watcher
      Rails.logger.error("SimpleTrade ##{trade.id} has no copybot_watcher, cannot poll")
      trade.update(error: "Cannot poll: no copybot_watcher", last_checked_at: Time.current)
      return
    end

    # Route to platform-specific polling
    if trade.copybot_watcher.platform_kalshi?
      poll_kalshi_order(trade)
      return
    end

    account = trade.copybot_watcher.polymarket_account
    client = PolymarketClobClient.new(account: account)

    raw_order_resp = client.get_order(trade.order_id)
    # API may return an Array wrapping the order — unwrap to Hash
    resp = raw_order_resp
    resp = resp.first if resp.is_a?(Array)
    resp = nil unless resp.is_a?(Hash)

    # If direct fetch failed, check if order was filled or expired
    if resp.nil?
      begin
        # Grace period: if order was just created, wait before checking
        if trade.placed_at && trade.placed_at > 30.seconds.ago
          Rails.logger.info("SimpleTrade ##{trade.id} order was just placed (#{((Time.current - trade.placed_at).round)}s ago), waiting")
          trade.update(last_checked_at: Time.current)
          safe_enqueue(10.seconds, trade.id)
          return
        end

        # Check if order has transaction hashes (indicating fill)
        # POST /order response: takingAmount = shares filled, makingAmount = USDC value
        if trade.last_response.is_a?(Hash) && trade.last_response['transactionsHashes'].present?
          Rails.logger.info("SimpleTrade ##{trade.id} order appears filled (has transaction hashes)")
          filled = trade.last_response['takingAmount'].to_f
          filled_usdc = trade.last_response['makingAmount'].to_f
          filled = trade.filled_size.to_f if filled == 0
          filled_usdc = calculate_filled_value(filled, trade.price) if filled_usdc == 0
          trade.update!(
            status: :filled,
            filled_size: filled,
            filled_usdc: filled_usdc&.round(6),
            last_checked_at: Time.current,
            error: nil
          )
          return
        end

        # Check open orders list (endpoint returns active orders by default)
        # API returns { "data" => [...], "next_cursor" => ..., "limit" => ... }
        open_orders_resp = client.get_orders
        open_orders = open_orders_resp.is_a?(Hash) ? (open_orders_resp['data'] || []) : Array(open_orders_resp)
        still_open = open_orders.any? { |o| o.is_a?(Hash) && o['id'] == trade.order_id }

        if !still_open && (trade.open? || trade.partially_filled?)
          # Check expiration
          expiration_time = nil
          if trade.expiration_epoch && trade.expiration_epoch > 0
            expiration_time = Time.at(trade.expiration_epoch)
          end

          if expiration_time && Time.current < expiration_time
            seconds_until_expiry = (expiration_time - Time.current).round
            Rails.logger.info("SimpleTrade ##{trade.id} order not in open list but expiration in #{seconds_until_expiry}s")
            trade.update(last_checked_at: Time.current)
            wait_time = [seconds_until_expiry - 10, 30].min
            wait_time = [wait_time, 10].max
            safe_enqueue(wait_time.seconds, trade.id)
            return
          elsif expiration_time && Time.current >= expiration_time
            # Fetch latest fill data before marking terminal status
            filled = trade.filled_size.to_f
            original = trade.size.to_f

            # Try to get latest fill info from trades endpoint
            begin
              trades_resp = client.get_trades(asset_id: trade.clob_token_id)
              trades_data = trades_resp.is_a?(Hash) ? (trades_resp['data'] || []) : Array(trades_resp)
              matching_trades = trades_data.select do |t|
                t['taker_order_id'] == trade.order_id ||
                  (t['maker_orders'] || []).any? { |m| m['order_id'] == trade.order_id }
              end

              if matching_trades.any?
                total_filled = matching_trades.sum { |t| t['size'].to_f }
                filled = total_filled if total_filled > filled
              end
            rescue => e
              Rails.logger.warn("SimpleTrade ##{trade.id} failed to fetch trades for fill data: #{e.message}")
            end

            status = determine_terminal_status(filled, original, expired_by_epoch: true, api_status: :expired)
            error_msg = "Order expired at #{expiration_time}"
            error_msg += " (partial fill: #{filled}/#{original})" if filled > 0 && filled < original

            Rails.logger.info("SimpleTrade ##{trade.id} #{error_msg} - status: #{status}")
            trade.update!(
              status: status,
              filled_size: filled,
              filled_usdc: calculate_filled_value(filled, trade.price),
              last_checked_at: Time.current,
              last_response: { 'poll_source' => 'expiration', 'get_order' => raw_order_resp, 'matching_trades' => matching_trades.presence || [] },
              error: error_msg
            )
            return
          end

          # Check if we have evidence of fill (success response with amounts)
          # POST /order response: takingAmount = shares filled, makingAmount = USDC value
          if trade.last_response.is_a?(Hash) && trade.last_response['success'] &&
             (trade.last_response['makingAmount'].present? || trade.last_response['takingAmount'].present?)
            Rails.logger.info("SimpleTrade ##{trade.id} order likely filled (success with amounts)")
            filled = trade.last_response['takingAmount'].to_f
            filled_usdc = trade.last_response['makingAmount'].to_f
            filled = trade.filled_size.to_f if filled == 0
            filled_usdc = calculate_filled_value(filled, trade.price) if filled_usdc == 0
            trade.update!(
              status: :filled,
              filled_size: filled,
              filled_usdc: filled_usdc&.round(6),
              last_checked_at: Time.current,
              error: nil
            )
          else
            # Before marking as expired, check if the order was actually filled via trades endpoint
            trades_resp = client.get_trades(asset_id: trade.clob_token_id)
            trades_data = trades_resp.is_a?(Hash) ? (trades_resp['data'] || []) : Array(trades_resp)
            matching_trades = trades_data.select do |t|
              t['taker_order_id'] == trade.order_id ||
                (t['maker_orders'] || []).any? { |m| m['order_id'] == trade.order_id }
            end

            if matching_trades.any?
              total_filled = matching_trades.sum { |t| t['size'].to_f }
              original = trade.size.to_f

              status = determine_terminal_status(total_filled, original, expired_by_epoch: false, api_status: :filled)
              Rails.logger.info("SimpleTrade ##{trade.id} found matching trades - filled: #{total_filled}/#{original}, status: #{status}")
              trade.update!(
                status: status,
                filled_size: total_filled,
                filled_usdc: calculate_filled_value(total_filled, trade.price),
                last_checked_at: Time.current,
                last_response: { 'poll_source' => 'trades_endpoint', 'get_order' => raw_order_resp, 'matching_trades' => matching_trades },
                error: nil
              )
            elsif trade.placed_at && trade.placed_at < 2.minutes.ago && !expiration_time
              # No fills found, mark as expired
              filled = trade.filled_size.to_f
              original = trade.size.to_f
              status = determine_terminal_status(filled, original, expired_by_epoch: false, api_status: :expired)
              error_msg = 'Not found in open orders or trades'
              error_msg += " (filled: #{filled}/#{original})" if filled > 0
              trade.update!(
                status: status,
                last_checked_at: Time.current,
                last_response: { 'poll_source' => 'fallback', 'get_order' => raw_order_resp, 'open_orders_match' => false, 'trades_match' => false },
                error: error_msg
              )
            else
              Rails.logger.info("SimpleTrade ##{trade.id} order not found yet, will re-check (placed #{((Time.current - trade.placed_at).round)}s ago)")
              trade.update(last_checked_at: Time.current)
              safe_enqueue(15.seconds, trade.id)
            end
          end
          return
        end
      rescue => e
        trade.update(error: "poll error: #{e.message}", last_checked_at: Time.current)
      end
      safe_enqueue(30.seconds, trade.id)
      return
    end

    # Normalize status from CLOB to our enum
    # API response format (from /data/order/:id):
    # - status: "LIVE", "MATCHED", "CANCELED", etc.
    # - size_matched: amount filled (string)
    # - original_size: total order size (string)
    # - price: order price (string)
    raw_status = (resp['status'] || trade.status).to_s.downcase
    status_map = {
      'live' => :open,
      'open' => :open,
      'delayed' => :open,  # Order accepted but not yet on the book
      'partially_filled' => :partially_filled,
      'partial' => :partially_filled,
      'filled' => :filled,
      'matched' => :filled,
      'cancelled' => :expired,
      'canceled' => :expired,
      'expired' => :expired
    }

    # Detect partial fills by comparing size_matched vs original_size
    size_matched = (resp['size_matched'] || 0).to_f
    original_size = (resp['original_size'] || trade.size || 0).to_f
    filled = size_matched > 0 ? size_matched : trade.filled_size.to_f

    # Map API status, but we'll override based on fill data for terminal states
    api_status = status_map[raw_status] || trade.status

    # For active orders, use API status directly
    # For terminal expired states, determine based on fill data
    status = if raw_status == 'live' && filled > 0 && filled < original_size
      :partially_filled
    elsif raw_status == 'live'
      :open
    elsif api_status == :expired
      # API says expired — determine actual status based on fills and our expiration
      determine_terminal_status(filled, original_size, expired_by_epoch: expired_by_epoch?(trade), api_status: api_status)
    else
      api_status
    end

    # Log if order reached terminal state
    error_field = nil
    if [:expired, :partially_filled].include?(status) && api_status == :expired
      error_msg = resp['errorMsg'] || resp['error'] || resp['reason'] || 'No error message provided'
      Rails.logger.warn("SimpleTrade ##{trade.id} order #{status} (API: #{api_status}): #{error_msg}")
      Rails.logger.warn("Order response: #{resp.inspect}")
      error_field = "#{api_status}: #{error_msg}"
      error_field += " (filled: #{filled}/#{original_size})" if filled > 0
    end

    update_attrs = {
      status: status,
      filled_size: filled,
      last_response: resp,
      last_checked_at: Time.current,
      error: error_field
    }
    filled_value = calculate_filled_value(filled, trade.price)
    update_attrs[:filled_usdc] = filled_value if filled_value
    trade.update!(update_attrs)

    # Re-enqueue while order is still active
    # Don't re-enqueue if:
    # 1. Trade is in a terminal state (filled, expired, failed, skipped)
    # 2. API says order is expired (no more fills possible, even if partially_filled)
    order_still_active = !trade.terminal? && api_status != :expired
    if order_still_active
      safe_enqueue(15.seconds, trade.id)
    end
  rescue => e
    if trade
      trade.update(error: "poll error: #{e.message}", last_checked_at: Time.current)
      # Re-enqueue so polling doesn't die on transient errors
      safe_enqueue(30.seconds, trade.id) unless trade.terminal?
    end
  end

  private

  # Poll a Kalshi order for status updates.
  # Kalshi statuses: "resting" (open), "canceled", "executed" (filled)
  # Fill fields: fill_count_fp, remaining_count_fp, initial_count_fp (fixed-point strings like "10.00")
  def poll_kalshi_order(trade)
    kalshi_account = trade.copybot_watcher.kalshi_account
    unless kalshi_account&.ready_to_trade?
      trade.update(error: "Cannot poll: Kalshi account not ready", last_checked_at: Time.current)
      return
    end

    client = kalshi_account.client
    order = client.get_order(trade.order_id)

    unless order
      # Grace period for recently placed orders
      if trade.placed_at && trade.placed_at > 30.seconds.ago
        Rails.logger.info("SimpleTrade ##{trade.id} Kalshi order just placed, waiting")
        trade.update(last_checked_at: Time.current)
        safe_enqueue(10.seconds, trade.id)
        return
      end

      # Order not found after grace period
      if trade.placed_at && trade.placed_at < 2.minutes.ago
        trade.update!(status: :expired, last_checked_at: Time.current, error: "Kalshi order not found")
      else
        trade.update(last_checked_at: Time.current)
        safe_enqueue(15.seconds, trade.id)
      end
      return
    end

    raw_status = order["status"].to_s.downcase
    filled = order["fill_count_fp"].to_f
    remaining = order["remaining_count_fp"].to_f
    initial = order["initial_count_fp"].to_f
    original_size = initial > 0 ? initial : trade.size.to_f

    # Map Kalshi status to our enum
    status = case raw_status
    when "resting"
      filled > 0 && filled < original_size ? :partially_filled : :open
    when "executed"
      :filled
    when "canceled"
      determine_terminal_status(filled, original_size, expired_by_epoch: false, api_status: :expired)
    else
      trade.status.to_sym
    end

    # Build cost info from Kalshi response (dollar strings)
    taker_cost = order["taker_fill_cost_dollars"].to_f
    maker_cost = order["maker_fill_cost_dollars"].to_f
    fill_cost = [taker_cost, maker_cost].max
    avg_price = filled > 0 ? (fill_cost / filled).round(6) : nil

    error_field = nil
    if status == :expired || (status == :partially_filled && raw_status == "canceled")
      error_field = "Kalshi order #{raw_status}"
      error_field += " (filled: #{filled}/#{original_size})" if filled > 0
    end

    update_attrs = {
      status: status,
      filled_size: filled,
      last_response: order,
      last_checked_at: Time.current,
      error: error_field
    }
    update_attrs[:avg_fill_price] = avg_price if avg_price
    update_attrs[:filled_usdc] = fill_cost.round(6) if fill_cost > 0
    trade.update!(update_attrs)

    # Re-enqueue while order is still active (resting on the book)
    if raw_status == "resting"
      safe_enqueue(15.seconds, trade.id)
    end

    Rails.logger.info("SimpleTrade ##{trade.id} Kalshi poll: #{raw_status} → #{status} (filled: #{filled}/#{original_size})")
  rescue => e
    Rails.logger.error("SimpleTrade ##{trade.id} Kalshi poll error: #{e.message}")
    trade.update(error: "Kalshi poll error: #{e.message}", last_checked_at: Time.current)
  end

  def safe_enqueue(wait_time, simple_trade_id)
    self.class.set(wait: wait_time).perform_later(simple_trade_id)
  rescue => e
    Rails.logger.error("Failed to enqueue SimpleTradeOrderPollJob for SimpleTrade #{simple_trade_id}: #{e.message}")
    Rails.logger.error("This usually means the delayed_jobs table doesn't exist. Run: rails db:migrate")
  end

  # Determine the correct terminal status based on fill data
  # Priority: partially_filled > filled > expired
  def determine_terminal_status(filled_size, original_size, expired_by_epoch:, api_status:)
    filled_size = filled_size.to_f
    original_size = original_size.to_f

    if filled_size > 0 && filled_size < original_size
      :partially_filled
    elsif filled_size > 0 && filled_size >= original_size
      :filled
    elsif expired_by_epoch
      :expired
    else
      api_status || :expired
    end
  end

  # Calculate filled dollar value: filled_size * price
  def calculate_filled_value(filled_size, price)
    return nil unless filled_size && filled_size > 0 && price && price > 0
    (filled_size.to_f * price.to_f).round(6)
  end

  # Check if order expired based on our expiration_epoch
  def expired_by_epoch?(trade)
    trade.expiration_epoch &&
      trade.expiration_epoch > 0 &&
      Time.current >= Time.at(trade.expiration_epoch)
  end

end
