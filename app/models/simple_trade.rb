class SimpleTrade < ApplicationRecord
  belongs_to :api_request_log

  belongs_to :copybot_watcher, optional: true
  belongs_to :admin_user
  belongs_to :parent_trade, class_name: 'SimpleTrade', optional: true
  has_many :retry_trades, class_name: 'SimpleTrade', foreign_key: :parent_trade_id

  # Status enum: expanded for full order lifecycle tracking
  # 0=pending, 1=open (was 'placed'), 2=partially_filled, 3=filled, 5=expired, 6=failed, 7=skipped
  # Note: 4 was 'cancelled' but has been merged into 'expired' (we don't manually cancel trades)
  enum status: {
    pending: 0,
    open: 1,              # Was 'placed' - semantically same
    partially_filled: 2,  # NEW - order partially executed
    filled: 3,            # NEW - order fully executed
    expired: 5,           # Order expired or not found (was also 'cancelled')
    failed: 6,            # Changed from 2 - bet placement failed
    skipped: 7            # Changed from 3 - bet skipped due to filters
  }

  # Validation: order_id requires copybot_watcher for API polling
  validate :order_id_requires_watcher

  attribute :order_type, :string
  enum order_type: { limit: 'limit', market: 'market' }, _prefix: :order_type

  # Convenience: true when this trade should be submitted as FAK (Fill-And-Kill)
  def market_order_execution?
    order_type == 'market'
  end

  after_create_commit :place_bet!, if: :pending?
  after_update_commit :enqueue_poll_if_needed
  after_update_commit :enqueue_retry_if_needed

  # Check if order is in terminal state (no more polling needed)
  # For market (FAK) orders, partially_filled is also terminal — the unfilled
  # remainder is killed immediately, so no further fills are possible.
  def terminal?
    filled? || expired? || failed? || skipped? ||
      (partially_filled? && market_order_execution?)
  end

  # The root trade in a retry chain (the original trade)
  def root_trade
    parent_trade || self
  end

  # The specific FAK error that indicates no liquidity — the only error worth retrying
  FAK_NO_MATCH_ERROR = "no orders found to match with fak order".freeze
  # Kalshi IOC orders that get canceled with no fill indicate no liquidity
  KALSHI_IOC_NO_FILL_ERROR = "kalshi order canceled".freeze
  SIMULATED_RETRY_MARKER = "[SIMULATED]".freeze

  # True when this trade was created by the test_retry admin action (no real order placed)
  def simulated_retry?
    error.to_s.include?(SIMULATED_RETRY_MARKER)
  end

  # Check if this trade is eligible for a retry attempt
  def retry_eligible?
    return false unless market_order_execution?
    return false unless copybot_watcher

    # Platform-specific retry eligibility:
    # - Partially filled market orders on any platform (retry the unfilled remainder)
    # - Polymarket: failed with FAK no-match error (no fill at all)
    # - Kalshi: expired with IOC canceled (no fill at all)
    unless partially_filled?
      if copybot_watcher.platform_kalshi?
        return false unless expired?
        return false unless error.to_s.downcase.include?(KALSHI_IOC_NO_FILL_ERROR)
      else
        return false unless failed?
        return false unless error.to_s.downcase.include?(FAK_NO_MATCH_ERROR)
      end
    end

    watcher = copybot_watcher
    max_attempts = watcher.market_order_max_retry_attempts
    interval = watcher.market_order_retry_interval_seconds
    return false unless max_attempts.to_i > 0 && interval.to_i > 0

    # Must not have exhausted retry attempts
    return false if retry_attempt >= max_attempts

    # Only retry for non-live markets (event hasn't started or no start time)
    if game_start_time.present? && game_start_time <= Time.current
      Rails.logger.info("SimpleTrade ##{id}: skipping retry - event is live (started #{((Time.current - game_start_time) / 60.0).round(1)} min ago)")
      return false
    end

    # Don't retry if the unfilled portion is below minimum
    remaining = size.to_f - filled_size.to_f
    return false if remaining < MINIMUM_SHARES

    true
  end

  # Attempt to sync order_id from CLOB API by matching order attributes
  # Checks active orders by asset_id
  # Returns true if order_id was found and synced, false otherwise
  def sync_order_id_from_api
    return false unless copybot_watcher
    return true if order_id.present? # Already have order_id

    account = copybot_watcher.polymarket_account
    client = PolymarketClobClient.new(account: account)

    # Get orders filtered by asset_id (token_id) for efficiency
    orders = client.get_orders(asset_id: clob_token_id) || []
    matched_order = orders.find { |order| matches_order?(order) }

    # If not found with asset_id filter, try all orders
    if !matched_order
      Rails.logger.info("Order not found with asset_id filter, checking all orders...")
      all_orders = client.get_orders || []
      matched_order = all_orders.find { |order| matches_order?(order) }
    end

    if matched_order
      order_id_value = matched_order['id'] || matched_order['orderID'] || matched_order['orderId']

      # Determine status from matched order
      # API response uses: LIVE, MATCHED, CANCELED, etc.
      raw_status = (matched_order['status'] || '').to_s.downcase
      size_matched = (matched_order['size_matched'] || matched_order['sizeMatched'] || 0).to_f
      original_size_val = (matched_order['original_size'] || matched_order['originalSize'] || size).to_f

      synced_status = case raw_status
        when 'live', 'open'
          size_matched > 0 && size_matched < original_size_val ? :partially_filled : :open
        when 'filled', 'matched' then :filled
        when 'cancelled', 'canceled' then :expired
        when 'expired' then :expired
        else self.status # Keep current status if unclear
      end

      Rails.logger.info("✓ Synced order_id for SimpleTrade ##{id}: #{order_id_value} (status: #{synced_status}, filled: #{size_matched}/#{original_size_val})")

      # Update with order_id and status
      synced_filled_usdc = size_matched > 0 && price ? (size_matched * price.to_f).round(6) : nil
      update!(
        order_id: order_id_value,
        status: synced_status,
        last_response: matched_order,
        last_checked_at: Time.current,
        filled_size: size_matched,
        filled_usdc: synced_filled_usdc,
        avg_fill_price: (matched_order['price'] || 0).to_f
      )

      # Enqueue polling job only if not terminal
      enqueue_poll_if_needed unless terminal?
      true
    else
      Rails.logger.warn("✗ Could not find matching order for SimpleTrade ##{id}")
      false
    end
  rescue => e
    Rails.logger.error("✗ Error syncing order_id for SimpleTrade ##{id}: #{e.message}")
    false
  end

  # Debug method to show why orders aren't matching
  def debug_order_matching
    return { error: 'No copybot_watcher' } unless copybot_watcher

    account = copybot_watcher.polymarket_account
    client = PolymarketClobClient.new(account: account)

    # Fetch orders - first filtered by asset_id, then all
    filtered_orders = client.get_orders(asset_id: clob_token_id) || []
    all_orders = client.get_orders || []

    format_order = lambda do |order|
      # API response uses 'asset_id' for token ID
      order_token_id = order['asset_id']&.to_s || order['tokenId']&.to_s || order['token_id']&.to_s
      order_side = order['side']&.to_s&.upcase
      order_price = order['price']&.to_f || extract_price_from_order(order)
      order_size = order['original_size']&.to_f || extract_size_from_order(order)
      size_matched = order['size_matched']&.to_f || 0

      match_results = {
        token_id: order_token_id == clob_token_id.to_s,
        side: order_side == side.to_s.upcase,
        price: order_price && (order_price - price.to_f).abs < 0.05,
        size: order_size && (order_size - size.to_f).abs / size.to_f < 0.10
      }

      {
        order_id: order['id'] || order['orderID'] || order['orderId'],
        status: order['status'],
        asset_id: order_token_id,
        side: order_side,
        price: order_price&.round(4),
        original_size: order_size&.round(2),
        size_matched: size_matched.round(2),
        created_at: order['created_at'] || order['createdAt'],
        match_results: match_results,
        matches: match_results.values.all?
      }
    end

    {
      simple_trade: {
        id: id,
        clob_token_id: clob_token_id,
        side: side,
        price: price.to_f,
        size: size.to_f,
        placed_at: placed_at
      },
      filtered_orders_count: filtered_orders.count,
      filtered_orders: filtered_orders.map(&format_order),
      all_orders_count: all_orders.count,
      all_orders: all_orders.take(20).map(&format_order) # Limit to 20 to avoid huge responses
    }
  rescue => e
    { error: e.message, backtrace: e.backtrace.first(3) }
  end

  private

  # Check if a CLOB API order matches this SimpleTrade
  def matches_order?(order)
    # Must match token_id (asset_id in API response) exactly
    order_token_id = order['asset_id']&.to_s || order['tokenId']&.to_s || order['token_id']&.to_s
    return false unless order_token_id == clob_token_id.to_s

    # Must match side exactly
    order_side = order['side']&.to_s&.upcase
    return false unless order_side == side.to_s.upcase

    # Price should be close (within 5 cents for slippage)
    # API response has 'price' field directly
    order_price = order['price']&.to_f || extract_price_from_order(order)
    return false unless order_price && (order_price - price.to_f).abs < 0.05

    # Size should be close (within 10%)
    # API response has 'original_size' field
    order_size = order['original_size']&.to_f || extract_size_from_order(order)
    return false unless order_size && (order_size - size.to_f).abs / size.to_f < 0.10

    # If we have placed_at, check timestamp is close (within 5 minutes)
    created_at_field = order['created_at'] || order['createdAt']
    if placed_at && created_at_field
      begin
        # created_at may be unix timestamp (string) or ISO date
        order_created_at = if created_at_field.to_s =~ /^\d+$/
          Time.at(created_at_field.to_i)
        else
          Time.parse(created_at_field.to_s)
        end
        return false unless (order_created_at - placed_at).abs < 300 # 5 minutes
      rescue
        # If we can't parse timestamp, skip this check
      end
    end

    true
  end

  # Extract price from CLOB order response
  def extract_price_from_order(order)
    maker_amount = order['makerAmount']&.to_f || 0
    taker_amount = order['takerAmount']&.to_f || 0
    return nil if taker_amount.zero?

    # For BUY orders: price = makerAmount / takerAmount (USDC / tokens)
    # For SELL orders: price = takerAmount / makerAmount (USDC / tokens)
    if side.to_s.upcase == 'BUY'
      (maker_amount / 1_000_000.0) / (taker_amount / 1_000_000.0)
    else
      (taker_amount / 1_000_000.0) / (maker_amount / 1_000_000.0)
    end
  rescue
    nil
  end

  # Extract size from CLOB order response
  def extract_size_from_order(order)
    taker_amount = order['takerAmount']&.to_f || 0
    maker_amount = order['makerAmount']&.to_f || 0

    # For BUY orders: size = takerAmount (tokens we're buying)
    # For SELL orders: size = makerAmount (tokens we're selling)
    if side.to_s.upcase == 'BUY'
      taker_amount / 1_000_000.0
    else
      maker_amount / 1_000_000.0
    end
  rescue
    nil
  end

  public

  def place_bet!
    unless copybot_watcher
      update!(status: :failed, error: "Cannot place bet: copybot_watcher is missing")
      Rails.logger.error("✗ Cannot place bet for SimpleTrade ##{id}: copybot_watcher is missing")
      return
    end

    # Kalshi trades: run mapping + execution synchronously (same as Polymarket's direct placement).
    # Runs in after_create_commit so the transaction is already committed.
    if copybot_watcher.platform_kalshi?
      market_data = api_request_log&.extract_market_data!&.first
      unless market_data
        update!(status: :failed, error: "Kalshi trade failed: no market data available from webhook")
        Rails.logger.error("SimpleTrade ##{id}: Kalshi — no market data for mapping")
        return
      end
      Rails.logger.info("SimpleTrade ##{id}: Kalshi platform — running mapping + execution")
      KalshiMappingJob.perform_now(id, market_data.to_json)
      return
    end

    account = copybot_watcher.polymarket_account
    client = PolymarketClobClient.new(account: account)

    Rails.logger.info("Placing bet for SimpleTrade ##{id}")

    begin
      response = client.place_bet_simple(
        token_id: clob_token_id,
        side: side,
        price: price,
        size: size,
        neg_risk: neg_risk,
        expiration_epoch: expiration_epoch,
        order_type: market_order_execution? ? 'FAK' : nil
      )

      # Extract order_id from response
      order_id_value = response['orderID'] || response['orderId']

      # Determine initial status and fill data from response
      raw_status = (response['status'] || '').to_s.downcase
      initial_filled = (response['filledSize'] || response['filled'] || response['size_matched'] || 0).to_f
      initial_filled_usdc = nil

      # POST /order responses use makingAmount/takingAmount instead of filledSize:
      #   takingAmount = shares filled, makingAmount = USDC value
      if initial_filled == 0 && response['transactionsHashes'].present?
        initial_filled = response['takingAmount'].to_f
        initial_filled_usdc = response['makingAmount'].to_f
      end

      initial_status = case raw_status
        when 'filled', 'matched' then :filled
        when 'live', 'open'
          initial_filled > 0 ? :partially_filled : :open
        else
          # For unrecognized statuses (e.g. "delayed"), set to :open so the
          # poll job picks it up. The poll job handles resolving the actual
          # status from the exchange.
          :open
        end

      # Calculate filled_usdc from fill price if not already derived from response amounts
      if initial_filled > 0 && initial_filled_usdc.nil?
        initial_avg_price = (response['avgFillPrice'] || 0).to_f
        fill_price = initial_avg_price > 0 ? initial_avg_price : price.to_f
        initial_filled_usdc = (initial_filled * fill_price).round(6)
      end

      update!(
        status: initial_status,
        order_id: order_id_value,
        placed_at: Time.current,
        last_response: response,
        order_payload: client.last_order_payload,
        last_checked_at: Time.current,
        filled_size: initial_filled,
        filled_usdc: initial_filled_usdc,
        avg_fill_price: (response['avgFillPrice'] || 0).to_f,
        error: nil
      )

      Rails.logger.info("✓ Successfully placed bet for SimpleTrade ##{id} - Order ID: #{order_id_value}, Status: #{initial_status}")
      response
    rescue => e
      # Update SimpleTrade with failure — status and error first (must not fail)
      update!(status: :failed, error: e.message)

      # Try to save debugging data separately so it never blocks the status update
      begin
        debug_attrs = {}
        debug_attrs[:order_payload] = client.last_order_payload if client.last_order_payload
        debug_attrs[:last_response] = client.last_error_response if client.last_error_response
        update_columns(debug_attrs) if debug_attrs.any?
      rescue => debug_err
        Rails.logger.warn("SimpleTrade ##{id} failed to save debug data: #{debug_err.message}")
      end

      Rails.logger.error("✗ Failed to place bet for SimpleTrade ##{id}: #{e.message}")
      raise
    end
  end

  # Create SimpleTrade from extracted trade_data and market_data
  # Applies watcher settings: slippage, size computation, filtering
  def self.create_from_trade_and_market_data(api_request_log:, trade_data:, market_data:, copybot_watcher:, admin_user:)
    return nil unless trade_data && market_data

    return nil unless copybot_watcher

    Rails.logger.info("Creating SimpleTrade for tx: #{trade_data[:transaction_hash]}")

    event_slug = extract_event_slug(market_data, trade_data)
    game_start_time = extract_game_start_time(market_data, event_slug)
    neg_risk = market_data["negRisk"] || false
    expiration_epoch = compute_expiration_epoch(copybot_watcher, game_start_time)

    # Apply event timing filter (skip live/upcoming or threshold)
    if game_start_time
      minutes_until_start = ((game_start_time - Time.current) / 60.0).round(2)

      if copybot_watcher.skip_if_event_live? && minutes_until_start <= 0
        Rails.logger.info("Skip if event live")
        reason = "Event already started #{minutes_until_start.abs} minutes ago"
        Rails.logger.info("SimpleTrade: skipping trade - #{reason}")
        return create_skipped_trade(
          api_request_log: api_request_log,
          trade_data: trade_data,
          market_data: market_data,
          game_start_time: game_start_time,
          neg_risk: neg_risk,
          expiration_epoch: expiration_epoch,
          event_slug: event_slug,
          copybot_watcher: copybot_watcher,
          admin_user: admin_user,
          reason: reason,
          price: trade_data[:price].to_f,
          size: fallback_size(trade_data)
        )
      end

      if copybot_watcher.skip_if_event_upcoming? && minutes_until_start > 0
        Rails.logger.info("Skip if event upcoming")
        reason = "Event is upcoming (starts in #{minutes_until_start} minutes)"
        Rails.logger.info("SimpleTrade: skipping trade - #{reason}")
        return create_skipped_trade(
          api_request_log: api_request_log,
          trade_data: trade_data,
          market_data: market_data,
          game_start_time: game_start_time,
          neg_risk: neg_risk,
          expiration_epoch: expiration_epoch,
          event_slug: event_slug,
          copybot_watcher: copybot_watcher,
          admin_user: admin_user,
          reason: reason,
          price: trade_data[:price].to_f,
          size: fallback_size(trade_data)
        )
      end

      # Skip if event start time is too far in the future
      if copybot_watcher.max_days_until_event_start.present? && minutes_until_start > 0
        max_minutes = copybot_watcher.max_days_until_event_start * 24 * 60
        if minutes_until_start > max_minutes
          days_until = (minutes_until_start / (24 * 60.0)).round(1)
          reason = "Event starts in #{days_until} days, exceeds maximum of #{copybot_watcher.max_days_until_event_start} days"
          Rails.logger.info("SimpleTrade: skipping trade - #{reason}")
          return create_skipped_trade(
            api_request_log: api_request_log,
            trade_data: trade_data,
            market_data: market_data,
            game_start_time: game_start_time,
            neg_risk: neg_risk,
            expiration_epoch: expiration_epoch,
            event_slug: event_slug,
            copybot_watcher: copybot_watcher,
            admin_user: admin_user,
            reason: reason,
            price: trade_data[:price].to_f,
            size: fallback_size(trade_data)
          )
        end
      end

      if copybot_watcher.skip_if_event_starts_within_minutes.present?
        threshold = copybot_watcher.skip_if_event_starts_within_minutes
        should_skip = false

        if threshold >= 0
          # Positive threshold: skip if too close or already started
          if minutes_until_start <= threshold
            should_skip = true
            reason = if minutes_until_start <= 0
              "Event already started #{minutes_until_start.abs} minutes ago (threshold: #{threshold} min)"
            else
              "Event starts in #{minutes_until_start} minutes, below threshold of #{threshold} minutes"
            end
          end
        else
          # Negative threshold: skip only if started AND past the tolerance window
          if minutes_until_start < threshold
            should_skip = true
            reason = "Event started #{minutes_until_start.abs} minutes ago, exceeds tolerance of #{threshold.abs} minutes"
          end
        end

        if should_skip
          Rails.logger.info("SimpleTrade: skipping trade - #{reason}")
          return create_skipped_trade(
            api_request_log: api_request_log,
            trade_data: trade_data,
            market_data: market_data,
            game_start_time: game_start_time,
            neg_risk: neg_risk,
            expiration_epoch: expiration_epoch,
            event_slug: event_slug,
            copybot_watcher: copybot_watcher,
            admin_user: admin_user,
            reason: reason,
            price: trade_data[:price].to_f,
            size: fallback_size(trade_data)
          )
        end
      end
    else
      # Event start time is unknown
      if copybot_watcher.skip_if_event_start_time_unknown?
        reason = "Event start time is unknown"
        Rails.logger.info("SimpleTrade: skipping trade - #{reason}")
        return create_skipped_trade(
          api_request_log: api_request_log,
          trade_data: trade_data,
          market_data: market_data,
          game_start_time: game_start_time,
          neg_risk: neg_risk,
          expiration_epoch: expiration_epoch,
          event_slug: event_slug,
          copybot_watcher: copybot_watcher,
          admin_user: admin_user,
          reason: reason,
          price: trade_data[:price].to_f,
          size: fallback_size(trade_data)
        )
      end
    end

    # Compute target price with slippage (same logic as CopybotWatcherProcessor)
    source_price = trade_data[:price].to_f
    computed_price = if trade_data[:side].to_s.upcase == 'BUY'
      apply_buy_slippage(source_price, copybot_watcher.max_slippage_cents_buy)
    else
      apply_sell_slippage(source_price, copybot_watcher.max_slippage_cents_sell)
    end

    # Validate computed price
    unless computed_price && computed_price > 0 && computed_price < 1
      reason = "Invalid computed price after slippage: #{computed_price.inspect}"
      Rails.logger.warn("SimpleTrade: #{reason}")
      return create_skipped_trade(
        api_request_log: api_request_log,
        trade_data: trade_data,
        market_data: market_data,
        game_start_time: game_start_time,
        neg_risk: neg_risk,
        expiration_epoch: expiration_epoch,
        event_slug: event_slug,
        copybot_watcher: copybot_watcher,
        admin_user: admin_user,
        reason: reason,
        price: trade_data[:price].to_f,
        size: fallback_size(trade_data)
      )
    end

    # Compute size from watcher settings (same logic as CopybotWatcherProcessor)
    source_shares = trade_data[:shares] || trade_data[:size] || 0
    computed_size = compute_size(copybot_watcher, source_shares, computed_price, trade_data[:side])

    # For FAK market BUY with percent sizing: the share count doesn't account for
    # the inflated slippage price. Without correction, USDC committed = shares * slippage_price
    # which overshoots the intended value (shares * source_price). Rebase so the USDC
    # commitment matches the original trade value.
    if copybot_watcher.order_execution_market? && copybot_watcher.percent? &&
       trade_data[:side].to_s.upcase == 'BUY' && computed_size && computed_size > 0 &&
       computed_price != source_price
      intended_usdc = computed_size * source_price
      original_size = computed_size
      computed_size = (intended_usdc / computed_price).round(6)
      Rails.logger.info("SimpleTrade: FAK percent BUY rebase: #{original_size.round(4)} shares @ $#{source_price} = $#{intended_usdc.round(4)} → #{computed_size.round(4)} shares at slippage price $#{computed_price}")
    end

    if computed_size.nil? || computed_size <= 0
      reason = computed_size.nil? ? "Computed size is nil (below minimum for SELL orders)" : "Invalid computed size: #{computed_size}"
      Rails.logger.warn("SimpleTrade: skipping trade - #{reason}")
      return create_skipped_trade(
        api_request_log: api_request_log,
        trade_data: trade_data,
        market_data: market_data,
        game_start_time: game_start_time,
        neg_risk: neg_risk,
        expiration_epoch: expiration_epoch,
        event_slug: event_slug,
        copybot_watcher: copybot_watcher,
        admin_user: admin_user,
        reason: reason,
        price: computed_price,
        size: fallback_size(trade_data)
      )
    end

    # Check max position value for BUY trades — resize to fit if needed
    if trade_data[:side].to_s.upcase == 'BUY' && copybot_watcher.max_position_value.present?
      max_position = copybot_watcher.max_position_value.to_f
      if max_position >= 1.0
        current_position_value = compute_current_position_value(
          copybot_watcher, market_data, trade_data
        )

        if current_position_value
          Rails.logger.info("SimpleTrade: max position check - current: $#{current_position_value.round(2)}, max: $#{max_position.round(2)}")
          remaining_capacity = (max_position - current_position_value).round(2)

          if remaining_capacity <= 0
            reason = "Position value $#{current_position_value.round(2)} already at or above max of $#{max_position.round(2)}"
            Rails.logger.info("SimpleTrade: skipping trade - #{reason}")
            return create_skipped_trade(
              api_request_log: api_request_log,
              trade_data: trade_data,
              market_data: market_data,
              game_start_time: game_start_time,
              neg_risk: neg_risk,
              expiration_epoch: expiration_epoch,
              event_slug: event_slug,
              copybot_watcher: copybot_watcher,
              admin_user: admin_user,
              reason: reason,
              price: computed_price,
              size: computed_size
            )
          end

          # Use CLOB-normalized price (2 decimals) so resize matches the actual submitted order
          normalized_price = computed_price.round(2)
          trade_notional = (computed_size * normalized_price).round(2)
          if trade_notional > remaining_capacity
            # Resize: reduce shares to fit remaining capacity
            original_size = computed_size
            computed_size = (remaining_capacity / normalized_price).round(2)

            # Skip if resized below minimum shares
            if computed_size < MINIMUM_SHARES
              reason = "Resized from #{original_size.round(2)} to #{computed_size.round(2)} shares to fit max position, but below minimum of #{MINIMUM_SHARES} shares"
              Rails.logger.info("SimpleTrade: skipping trade - #{reason}")
              return create_skipped_trade(
                api_request_log: api_request_log,
                trade_data: trade_data,
                market_data: market_data,
                game_start_time: game_start_time,
                neg_risk: neg_risk,
                expiration_epoch: expiration_epoch,
                event_slug: event_slug,
                copybot_watcher: copybot_watcher,
                admin_user: admin_user,
                reason: reason,
                price: computed_price,
                size: computed_size
              )
            end

            new_notional = (computed_size * normalized_price).round(2)
            Rails.logger.info("SimpleTrade: resized trade from #{original_size.round(2)} to #{computed_size.round(2)} shares ($#{trade_notional} -> $#{new_notional}) to fit max position $#{max_position.round(2)} (current: $#{current_position_value.round(2)}, remaining: $#{remaining_capacity})")
          else
            Rails.logger.info("SimpleTrade: max position check passed - current: $#{current_position_value.round(2)}, trade: $#{trade_notional}, max: $#{max_position.round(2)}")
          end
        end
      end
    end

    # Determine order type from watcher setting
    resolved_order_type = if copybot_watcher.order_execution_market?
      'market'
    else
      'limit'
    end

    # Market orders (FAK) have no expiry — they fill immediately then cancel remainder
    if resolved_order_type == 'market'
      expiration_epoch = nil
    end

    # Create SimpleTrade record with computed values
    simple_trade = create!(
      build_common_attributes(
        api_request_log: api_request_log,
        trade_data: trade_data,
        market_data: market_data,
        copybot_watcher: copybot_watcher,
        admin_user: admin_user,
        game_start_time: game_start_time,
        neg_risk: neg_risk,
        expiration_epoch: expiration_epoch,
        event_slug: event_slug
      ).merge(
        price: computed_price,
        size: computed_size,
        amount_usdc: (computed_size * computed_price).round(6),
        order_type: resolved_order_type,
        status: :pending
      )
    )

    Rails.logger.info("✓ Created SimpleTrade ##{simple_trade.id} - #{trade_data[:side]} #{computed_size} shares at $#{computed_price} ($#{(computed_size * computed_price).round(2)}) (source: #{source_shares} @ $#{source_price})")
    simple_trade
  rescue => e
    Rails.logger.error("Failed to create SimpleTrade: #{e.message}")
    Rails.logger.error(e.backtrace.first(5).join("\n"))
    nil
  end

  private

  # Enqueue polling job for order status tracking
  # Only poll orders that are open/partially_filled and have order_id
  def enqueue_poll_if_needed
    return unless open? || partially_filled?
    return unless order_id.present?
    return unless copybot_watcher.present? # Need account to poll

    begin
      SimpleTradeOrderPollJob.perform_later(id)
    rescue => e
      Rails.logger.error("Failed to enqueue SimpleTradeOrderPollJob for SimpleTrade #{id}: #{e.message}")
      Rails.logger.error("This usually means the delayed_jobs table doesn't exist. Run: rails db:migrate")
    end
  end

  # Enqueue retry job when a market order reaches terminal non-filled state
  def enqueue_retry_if_needed
    return unless retry_eligible?

    interval = copybot_watcher.market_order_retry_interval_seconds
    Rails.logger.info("SimpleTrade ##{id}: scheduling retry in #{interval}s (attempt #{retry_attempt + 1}/#{copybot_watcher.market_order_max_retry_attempts})")

    begin
      SimpleTradeRetryJob.set(wait: interval.seconds).perform_later(id)
    rescue => e
      Rails.logger.error("Failed to enqueue SimpleTradeRetryJob for SimpleTrade #{id}: #{e.message}")
    end
  end

  # Validation: order_id requires copybot_watcher for API polling
  def order_id_requires_watcher
    if order_id.present? && copybot_watcher.nil?
      errors.add(:order_id, "requires a copybot_watcher to enable polling")
    end
  end

  # Apply buy slippage (same logic as CopybotWatcherProcessor)
  def self.apply_buy_slippage(source_price, slippage_cents)
    return source_price unless slippage_cents.is_a?(Integer)
    (source_price.to_f + (slippage_cents.to_i / 100.0)).clamp(0.01, 0.99)
  end

  # Apply sell slippage (same logic as CopybotWatcherProcessor)
  def self.apply_sell_slippage(source_price, slippage_cents)
    return source_price unless slippage_cents.is_a?(Integer)
    (source_price.to_f - (slippage_cents.to_i / 100.0)).clamp(0.01, 0.99)
  end

  # Compute current position value for max_position_value check.
  # Uses platform-specific API + local DB records, returns the higher value.
  # Returns nil if position can't be determined (skip the check).
  def self.compute_current_position_value(watcher, market_data, trade_data)
    # Local tracking: sum active BUY trades for the same condition+outcome on this watcher
    local_position_value = SimpleTrade
      .where(copybot_watcher: watcher, condition_id: market_data["conditionId"], side: 'BUY', clob_token_id: trade_data[:clob_token_id])
      .where(status: [:pending, :open, :filled, :partially_filled])
      .sum("size * price")
      .to_f
      .round(2)

    if watcher.platform_kalshi?
      # Kalshi: use positions API if available, otherwise local-only
      api_position_value = 0.0
      begin
        kalshi_account = watcher.kalshi_account
        if kalshi_account&.ready_to_trade?
          # Check if there's a mapped ticker for this condition
          mapping = MarketMappingAttempt.where(
            poly_condition_id: market_data["conditionId"],
            matched: true
          ).order(created_at: :desc).first

          if mapping&.kalshi_ticker
            positions = kalshi_account.client.get_positions(ticker: mapping.kalshi_ticker)
            if positions&.dig("market_positions")
              positions["market_positions"].each do |pos|
                # Kalshi position value = count * avg price in dollars
                count = pos["total_traded"].to_f
                # Use market_exposure (total $ at risk) as position value
                api_position_value += pos["market_exposure"].to_f
              end
            end
          end
        end
      rescue => e
        Rails.logger.warn("SimpleTrade: Kalshi position check failed: #{e.message}")
      end

      [api_position_value, local_position_value].max
    else
      # Polymarket: use funder address + Polymarket API
      user_address = watcher.polymarket_account&.funder_address
      return local_position_value unless user_address.present?

      api_position_value = PolymarketClient.new.get_market_position_value(
        user_address, market_data["conditionId"], trade_data[:outcome]
      )

      current = [api_position_value, local_position_value].max
      Rails.logger.info("SimpleTrade: max position check - api: $#{api_position_value.round(2)}, local: $#{local_position_value}, using: $#{current.round(2)}")
      current
    end
  end

  # Compute size from watcher settings (same logic as CopybotWatcherProcessor)
  MINIMUM_SHARES = 5.0

  def self.compute_size(watcher, source_shares, price, side)
    computed = case watcher.copy_size_mode
    when 'percent'
      pct = watcher.copy_size_value.to_f / 100.0
      (source_shares.to_f * pct).round(6)
    when 'fixed_usdc'
      usdc = watcher.copy_size_value.to_f
      if side.to_s.upcase == 'BUY'
        (usdc / price).round(6)
      else
        # For SELL, notional = (1 - price) * shares
        (usdc / (1.0 - price)).round(6)
      end
    else
      nil
    end

    return nil if computed.nil? || computed <= 0

    # For BUY orders: round up to minimum of 5 shares
    # For SELL orders: skip if below minimum
    if side.to_s.upcase == 'BUY'
      if computed < MINIMUM_SHARES
        Rails.logger.info("SimpleTrade: rounding up computed size from #{computed.round(4)} to #{MINIMUM_SHARES} shares for BUY order")
        computed = MINIMUM_SHARES
      end
    else
      # SELL orders: skip if below minimum
      if computed < MINIMUM_SHARES
        Rails.logger.info("SimpleTrade: skipping SELL trade (computed size #{computed.round(4)} shares is below minimum of #{MINIMUM_SHARES})")
        return nil
      end
    end

    computed
  end

  # Build common attribute hash for create calls
  def self.build_common_attributes(api_request_log:, trade_data:, market_data:, copybot_watcher:, admin_user:, game_start_time:, neg_risk:, expiration_epoch:, event_slug:)
    {
      api_request_log: api_request_log,
      transaction_hash: trade_data[:transaction_hash],
      clob_token_id: trade_data[:clob_token_id],
      condition_id: market_data&.dig("conditionId"),
      side: trade_data[:side],
      # Note: amount_usdc is NOT included here - it should be calculated as (size * price)
      # and set explicitly by callers to represent the intended order value
      game_start_time: game_start_time,
      neg_risk: neg_risk,
      expiration_epoch: expiration_epoch,
      event_slug: event_slug,
      user_address: trade_data[:user],
      proxy_wallet: trade_data[:proxy_wallet],
      copybot_watcher: copybot_watcher,
      admin_user: admin_user,
      execution_platform: copybot_watcher&.execution_platform || 'polymarket',
      avg_copy_price: trade_data[:price]&.to_f
    }
  end

  def self.fallback_size(trade_data)
    source = trade_data[:shares] || trade_data[:size]
    size = source.to_f
    size.positive? ? size : MINIMUM_SHARES
  end

  def self.create_skipped_trade(api_request_log:, trade_data:, market_data:, game_start_time:, neg_risk:, expiration_epoch:, event_slug:, copybot_watcher:, admin_user:, reason:, price:, size:)
    attrs = build_common_attributes(
      api_request_log: api_request_log,
      trade_data: trade_data,
      market_data: market_data,
      copybot_watcher: copybot_watcher,
      admin_user: admin_user,
      game_start_time: game_start_time,
      neg_risk: neg_risk,
      expiration_epoch: expiration_epoch,
      event_slug: event_slug
    ).merge(
      price: price,
      size: size,
      amount_usdc: (size * price).round(6),
      status: :skipped,
      error: reason
    )

    create!(attrs)
  end

  # Compute order expiration time based on watcher settings and event timing
  # Uses same logic as CopybotWatcherProcessor.compute_expiration_epoch
  def self.compute_expiration_epoch(watcher, game_start_time)
    # If watcher wants to use game start time directly as expiry
    # Note: max_days_until_event_start skip is already handled upstream before this method is called
    if watcher.use_game_start_as_expiry && game_start_time && game_start_time > Time.current
      Rails.logger.info("SimpleTrade: Using game start time as expiry: #{game_start_time.iso8601}")
      return game_start_time.to_i
    end

    # If watcher has expire_minutes_before_event_start and we have game_start_time
    if watcher.expire_minutes_before_event_start && game_start_time
      # Calculate expiry based on event start time
      calculated_expiry = game_start_time - watcher.expire_minutes_before_event_start.minutes

      # Check if event start time is in the past
      if calculated_expiry <= Time.current
        # Event is in the past, use fallback if configured
        if watcher.fallback_expire_minutes_when_event_past
          # Ensure at least 2 minutes
          minutes = [watcher.fallback_expire_minutes_when_event_past.to_i, 2].max
          Rails.logger.info("SimpleTrade: Event start time is in the past, using fallback expiry of #{minutes} minutes from now")
          (Time.current + minutes.minutes).to_i
        else
          Rails.logger.info("SimpleTrade: Event start time is in the past and no fallback configured, using default 90 seconds (30s effective with 1-min Polymarket buffer)")
          (Time.current + 90.seconds).to_i
        end
      else
        # Event is in the future, use calculated expiry
        calculated_expiry.to_i
      end
    elsif watcher.fallback_ttl_minutes && game_start_time.nil?
      # Only use fallback TTL when event time is unknown
      minutes = [watcher.fallback_ttl_minutes.to_i, 2].max
      (Time.current + minutes.minutes).to_i
    else
      # Default: 90 seconds expiration (30s effective with 1-min Polymarket buffer). Never GTC.
      Rails.logger.info("SimpleTrade: No expiration settings matched, using default 90 seconds")
      (Time.current + 90.seconds).to_i
    end
  end

  def self.extract_event_slug(market_data, trade_data)
    market_data["eventSlug"] ||
    market_data["event_slug"] ||
    market_data["slug"] ||
    trade_data[:event_slug] ||
    trade_data[:slug] ||
    market_data.dig("events", 0, "slug")
  end

  def self.extract_game_start_time(market_data, event_slug)
    candidates = []

    # Primary: gameStartTime is the most reliable for actual game/event start
    candidates << market_data["gameStartTime"]

    # Fallback: endDate (when betting closes, typically same as game start for sports)
    candidates << market_data["endDate"]

    # Additional fallback: check event-specific startTime if available
    events = Array(market_data["events"])

    event_source = if event_slug
      events.find { |evt| evt["slug"] == event_slug }
    else
      events.first
    end

    if event_source
      candidates << event_source["startTime"]
    end

    candidates.compact.each do |value|
      begin
        return Time.parse(value) if value.is_a?(String) && !value.empty?
        return value if value.is_a?(Time)
      rescue ArgumentError
        Rails.logger.warn("SimpleTrade: Failed to parse game start time value #{value.inspect}")
      end
    end

    nil
  end
end