class CopybotWatcherProcessor
  MINIMUM_SHARES = 5.0
  def process_trade(trade, dry_run: false)
    origin_addr = (trade.proxy_wallet || trade.user_address).to_s.downcase
    return if origin_addr.blank?

    watchers = CopybotWatcher.enabled
      .where(source_wallet_address: origin_addr)
      .joins(:polymarket_account)
      .where(polymarket_accounts: { admin_user_id: trade.admin_user_id })
    return if watchers.empty?

    watchers.find_each do |watcher|
      Rails.logger.info("Watcher #{watcher.id}: processing trade #{trade.id}")
      handle_watcher_for_trade(watcher, trade, dry_run: dry_run)
    end
  end

  # Test a single watcher using the most recent trade from its source wallet
  # If trade_id is provided, use that specific trade; otherwise auto-select
  def test_watcher(watcher, trade_id: nil)
    if trade_id
      trade = PolymarketTrade.find_by(id: trade_id)
      return { ok: false, error: "Trade ##{trade_id} not found." } unless trade
      # Verify trade belongs to the watcher's source wallet
      trade_addr = (trade.proxy_wallet || trade.user_address).to_s.downcase
      watcher_addr = watcher.source_wallet_address.to_s.downcase
      return { ok: false, error: "Trade does not belong to watcher's source wallet." } unless trade_addr == watcher_addr
    else
      addr = watcher.source_wallet_address.to_s.downcase
      trade = select_test_trade(watcher, addr)
      return { ok: false, error: 'No recent trade found for this wallet.' } unless trade
    end

    # Per request: a test triggers a real order placement
    handle_watcher_for_trade(watcher, trade, dry_run: false)
  end

  private

  def handle_watcher_for_trade(watcher, trade, dry_run: false)
    # Maker/Taker filtering
    maker_or_taker = trade.raw_data.is_a?(Hash) ? (trade.raw_data[:maker_or_taker] || trade.raw_data['maker_or_taker']) : nil
    Rails.logger.info("Watcher #{watcher.id}: maker_or_taker: #{maker_or_taker}")
    if watcher.taker_only? && maker_or_taker && maker_or_taker.to_s.upcase != 'TAKER'
      reason = "Trade filtered out: watcher requires TAKER orders but this trade is #{maker_or_taker.upcase}"
      Rails.logger.info("Watcher #{watcher.id}: skipping trade #{trade.id} (not TAKER)")
      create_skipped_order(watcher, trade, reason, details: { filter: 'taker_only', actual_type: maker_or_taker })
      return { ok: false, skipped: true, reason: 'not_taker' } if dry_run
      return
    end
    if watcher.maker_only? && maker_or_taker && maker_or_taker.to_s.upcase != 'MAKER'
      reason = "Trade filtered out: watcher requires MAKER orders but this trade is #{maker_or_taker.upcase}"
      Rails.logger.info("Watcher #{watcher.id}: skipping trade #{trade.id} (not MAKER)")
      create_skipped_order(watcher, trade, reason, details: { filter: 'maker_only', actual_type: maker_or_taker })
      return { ok: false, skipped: true, reason: 'not_maker' } if dry_run
      return
    end

    # Skip based on event timing
    if trade.event_start_time.present?
      minutes_until_start = ((trade.event_start_time - Time.current) / 60.0).round(2)

      if watcher.skip_if_event_live? && minutes_until_start <= 0
        reason = "Event is live (started #{minutes_until_start.abs} minutes ago)"
        Rails.logger.info("Watcher #{watcher.id}: skipping trade #{trade.id} - #{reason}")
        create_skipped_order(watcher, trade, reason, details: {
          minutes_until_start: minutes_until_start,
          event_start_time: trade.event_start_time.iso8601
        })
        return { ok: false, skipped: true, reason: 'event_live', minutes_until_start: minutes_until_start } if dry_run
        return
      end

      if watcher.skip_if_event_upcoming? && minutes_until_start > 0
        reason = "Event is upcoming (starts in #{minutes_until_start} minutes)"
        Rails.logger.info("Watcher #{watcher.id}: skipping trade #{trade.id} - #{reason}")
        create_skipped_order(watcher, trade, reason, details: {
          minutes_until_start: minutes_until_start,
          event_start_time: trade.event_start_time.iso8601
        })
        return { ok: false, skipped: true, reason: 'event_upcoming', minutes_until_start: minutes_until_start } if dry_run
        return
      end

      # Skip if event start time is too far in the future
      if watcher.max_days_until_event_start.present? && minutes_until_start > 0
        max_minutes = watcher.max_days_until_event_start * 24 * 60
        if minutes_until_start > max_minutes
          days_until = (minutes_until_start / (24 * 60.0)).round(1)
          reason = "Event starts in #{days_until} days, exceeds maximum of #{watcher.max_days_until_event_start} days"
          Rails.logger.info("Watcher #{watcher.id}: skipping trade #{trade.id} - #{reason}")
          create_skipped_order(watcher, trade, reason, details: {
            minutes_until_start: minutes_until_start,
            days_until_start: days_until,
            max_days_until_event_start: watcher.max_days_until_event_start,
            event_start_time: trade.event_start_time.iso8601
          })
          return { ok: false, skipped: true, reason: 'event_too_far', days_until_start: days_until } if dry_run
          return
        end
      end

      # Backward-compatible: threshold-based skipping
      # Positive threshold: skip if event starts within X minutes OR already started
      # Negative threshold: skip only if event already started MORE than X minutes ago
      if watcher.skip_if_event_starts_within_minutes.present?
        threshold = watcher.skip_if_event_starts_within_minutes
        should_skip = false
        reason = nil

        if threshold >= 0
          # Positive threshold: skip if too close or already started
          if minutes_until_start <= threshold
            should_skip = true
            reason = if minutes_until_start <= 0
              "Event already started #{minutes_until_start.abs} minutes ago (positive threshold: #{threshold} min before start, skips all started events)"
            else
              "Event starts in #{minutes_until_start} minutes, below threshold of #{threshold} minutes before start"
            end
          end
        else
          # Negative threshold: skip only if started AND past the tolerance window
          # e.g., threshold=-5 means skip if started more than 5 minutes ago
          if minutes_until_start < threshold
            should_skip = true
            reason = "Event started #{minutes_until_start.abs} minutes ago, exceeds negative threshold tolerance of #{threshold.abs} minutes after start"
          end
        end

        if should_skip
          Rails.logger.info("Watcher #{watcher.id}: skipping trade #{trade.id} - #{reason}")
          create_skipped_order(watcher, trade, reason, details: {
            minutes_until_start: minutes_until_start,
            threshold: threshold,
            event_start_time: trade.event_start_time.iso8601
          })
          return { ok: false, skipped: true, reason: 'event_timing', minutes_until_start: minutes_until_start } if dry_run
          return
        end
      end
    else
      # Event start time is unknown
      if watcher.skip_if_event_start_time_unknown?
        reason = "Event start time is unknown"
        Rails.logger.info("Watcher #{watcher.id}: skipping trade #{trade.id} - #{reason}")
        create_skipped_order(watcher, trade, reason, details: { filter: 'skip_if_event_start_time_unknown' })
        return { ok: false, skipped: true, reason: 'event_start_time_unknown' } if dry_run
        return
      end
    end

    # Compute target price with slippage
    source_price = trade.price.to_f
    if trade.side.to_s.upcase == 'BUY'
      price = apply_buy_slippage(source_price, watcher.max_slippage_cents_buy)
    else
      price = apply_sell_slippage(source_price, watcher.max_slippage_cents_sell)
    end
    Rails.logger.info("Watcher #{watcher.id}: price: #{price}")
    return ({ ok: false, error: 'Invalid computed price' }) if dry_run && !(price && price > 0 && price < 1)
    return unless price && price > 0 && price < 1

    # Compute size from mode
    size = compute_size(watcher, trade, price, trade.side)
    if size.nil? || size <= 0
      reason = if size.nil?
        "Computed size is nil (invalid copy_size_mode or below minimum for SELL orders)"
      else
        "Invalid computed size: #{size}"
      end
      Rails.logger.info("Watcher #{watcher.id}: skipping trade #{trade.id} (#{reason})")
      create_skipped_order(watcher, trade, reason, details: {
        computed_size: size,
        copy_size_mode: watcher.copy_size_mode,
        copy_size_value: watcher.copy_size_value,
        price: price,
        side: trade.side
      })
      return { ok: false, skipped: true, reason: 'invalid_size', error: reason } if dry_run
      return
    end

    # Check max position value for BUY trades — resize to fit if needed
    if trade.side.to_s.upcase == 'BUY' && watcher.max_position_value.present?
      max_position = watcher.max_position_value.to_f
      if max_position >= 1.0
        user_address = watcher.polymarket_account&.funder_address
        if user_address.present?
          # Hybrid position check: query both external API and local records, use the higher value
          client = PolymarketClient.new
          api_position_value = client.get_market_position_value(user_address, trade.condition_id, trade.outcome)

          # Local tracking: sum active BUY trades for the same condition on this watcher
          local_position_value = SimpleTrade
            .where(copybot_watcher: watcher, condition_id: trade.condition_id, side: 'BUY')
            .where(status: [:pending, :open, :filled, :partially_filled])
            .sum("size * price")
            .to_f
            .round(2)

          current_position_value = [api_position_value, local_position_value].max
          Rails.logger.info("Watcher #{watcher.id}: max position check - api: $#{api_position_value.round(2)}, local: $#{local_position_value}, using: $#{current_position_value.round(2)}")
          remaining_capacity = (max_position - current_position_value).round(2)

          if remaining_capacity <= 0
            reason = "Position value $#{current_position_value.round(2)} already at or above max of $#{max_position.round(2)}"
            Rails.logger.info("Watcher #{watcher.id}: skipping trade #{trade.id} - #{reason}")
            create_skipped_order(watcher, trade, reason, details: {
              current_position_value: current_position_value.round(2),
              remaining_capacity: 0,
              max_position_value: max_position.round(2),
              price: price,
              size: size
            })
            return { ok: false, skipped: true, reason: 'exceeds_max_position', error: reason } if dry_run
            return
          end

          # Use CLOB-normalized price (2 decimals) so resize matches the actual submitted order
          normalized_price = price.round(2)
          trade_notional = (size * normalized_price).round(2)
          if trade_notional > remaining_capacity
            # Resize: reduce shares to fit remaining capacity
            original_size = size
            size = (remaining_capacity / normalized_price).round(2)

            # Skip if resized below minimum shares
            if size < MINIMUM_SHARES
              reason = "Resized from #{original_size.round(2)} to #{size.round(2)} shares to fit max position, but below minimum of #{MINIMUM_SHARES} shares"
              Rails.logger.info("Watcher #{watcher.id}: skipping trade #{trade.id} - #{reason}")
              create_skipped_order(watcher, trade, reason, details: {
                current_position_value: current_position_value.round(2),
                remaining_capacity: remaining_capacity,
                original_size: original_size.round(2),
                resized_to: size.round(2),
                min_shares: MINIMUM_SHARES,
                max_position_value: max_position.round(2),
                price: price
              })
              return { ok: false, skipped: true, reason: 'exceeds_max_position', error: reason } if dry_run
              return
            end

            new_notional = (size * normalized_price).round(2)
            Rails.logger.info("Watcher #{watcher.id}: resized trade from #{original_size.round(2)} to #{size.round(2)} shares ($#{trade_notional} -> $#{new_notional}) to fit max position $#{max_position.round(2)} (current: $#{current_position_value.round(2)}, remaining: $#{remaining_capacity})")
          else
            Rails.logger.info("Watcher #{watcher.id}: max position check passed - current: $#{current_position_value.round(2)}, trade: $#{trade_notional}, max: $#{max_position.round(2)}")
          end
        end
      end
    end

    # Compute expiry timestamp (if any)
    expiration_epoch = compute_expiration_epoch(watcher, trade)

    # Continue to place a real order even during tests

    # Place order via CLOB client
    account = watcher.polymarket_account
    client = PolymarketClobClient.new(account: account)

    # Pass expiration timestamp to set order expiry
    response = client.place_bet(
      token_id: trade.token_id,
      side: trade.side,
      price: price,
      size: size,
      neg_risk: (trade.raw_json && (trade.raw_json['market'] || {})['negRisk']) || false,
      trade: trade,
      expiration_epoch: expiration_epoch
    )

    Rails.logger.info("Watcher #{watcher.id}: placed order for trade #{trade.id} at price=#{price} size=#{size} exp=#{expiration_epoch ? Time.at(expiration_epoch) : 'none'}")
    return {
      ok: true,
      watcher_id: watcher.id,
      trade_id: trade.id,
      side: trade.side,
      computed_price: price,
      computed_size: size,
      expiration_epoch: expiration_epoch,
      response: response
    }
  rescue => e
    Rails.logger.error("Watcher #{watcher.id}: failed to process trade #{trade.id} - #{e.message}")
    return ({ ok: false, error: e.message })
  end

  # Pick a recent trade with computed notional closest to $1 (>= $1 if possible)
  def select_test_trade(watcher, wallet_addr)
    candidates = PolymarketTrade.by_wallet(wallet_addr).recent.limit(50)
    return nil if candidates.empty?

    best = nil
    best_score = nil

    candidates.each do |t|
      # Compute price with slippage
      src_price = t.price.to_f
      price = if t.side.to_s.upcase == 'BUY'
        apply_buy_slippage(src_price, watcher.max_slippage_cents_buy)
      else
        apply_sell_slippage(src_price, watcher.max_slippage_cents_sell)
      end
      next unless price && price > 0 && price < 1

      # Compute size per watcher
      size = compute_size(watcher, t, price, t.side)
      next unless size && size > 0

      # Approximate post-precision notional like the CLOB does
      if t.side.to_s.upcase == 'BUY'
        size_tokens = size.round(2)       # BUY taker=tokens 2dp
        notional = (size_tokens * price).round(4) # maker=USDC 4dp
      else
        size_tokens = size.round(2)       # SELL maker=tokens 2dp
        notional = (size_tokens * price).round(4) # taker=USDC 4dp
      end

      # Score: prefer >= $1 with minimal overage; else closest under
      if notional >= 1.0
        score = notional - 1.0
        key = [0, score]  # 0 indicates meets threshold
      else
        score = 1.0 - notional
        key = [1, score]  # 1 indicates below threshold
      end

      if best.nil? || better_key?(key, best_score)
        best = t
        best_score = key
      end
    end

    best || candidates.first
  end

  def better_key?(a, b)
    return true if b.nil?
    # a and b are [priorityFlag, distance]
    return true if a[0] < b[0]
    return false if a[0] > b[0]
    a[1] < b[1]
  end

  def apply_buy_slippage(source_price, slippage_cents)
    return source_price unless slippage_cents.is_a?(Integer)
    (source_price.to_f + (slippage_cents.to_i / 100.0)).clamp(0.01, 0.99)
  end

  def apply_sell_slippage(source_price, slippage_cents)
    return source_price unless slippage_cents.is_a?(Integer)
    (source_price.to_f - (slippage_cents.to_i / 100.0)).clamp(0.01, 0.99)
  end

  def compute_size(watcher, trade, price, side)

    Rails.logger.info("Watcher #{watcher.id}: computing size for trade #{trade.id} with price #{price} and side #{side}")
    computed = case watcher.copy_size_mode
    when 'percent'
      pct = watcher.copy_size_value.to_f / 100.0
      base_shares = trade.shares.to_f.presence || trade.size.to_f
      (base_shares * pct).round(6)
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
    
    # Return nil if computation failed
    return nil if computed.nil? || computed <= 0
    
    # For BUY orders: round up to minimum of 5 shares instead of skipping
    # For SELL orders: skip if below minimum (to avoid unexpected larger sells)
    if side.to_s.upcase == 'BUY'
      if computed < MINIMUM_SHARES
        Rails.logger.info("Watcher #{watcher.id}: rounding up computed size from #{computed.round(4)} to #{MINIMUM_SHARES} shares for BUY order")
        computed = MINIMUM_SHARES
      end
    else
      # SELL orders: skip if below minimum
      if computed < MINIMUM_SHARES
        Rails.logger.info("Watcher #{watcher.id}: skipping SELL trade (computed size #{computed.round(4)} shares is below minimum of #{MINIMUM_SHARES})")
        return nil
      end
    end
    
    computed
  end

  def compute_expiration_epoch(watcher, trade)
    # Compute order expiration time based on event timing
    # This works independently of skip_if_event_starts_within_minutes (which filters trades before order placement)

    # If watcher wants to use game start time directly as expiry
    # Note: max_days_until_event_start skip is already handled upstream before this method is called
    if watcher.use_game_start_as_expiry && trade.event_start_time && trade.event_start_time > Time.current
      Rails.logger.info("Watcher #{watcher.id}: Using game start time as expiry: #{trade.event_start_time.iso8601}")
      return trade.event_start_time.to_i
    end

    if watcher.expire_minutes_before_event_start && trade.event_start_time
      # Calculate expiry based on event start time
      calculated_expiry = trade.event_start_time - watcher.expire_minutes_before_event_start.minutes
      
      # Check if event start time is in the past
      if calculated_expiry <= Time.current
        # Event is in the past, use fallback if configured
        if watcher.fallback_expire_minutes_when_event_past
          # Ensure at least 2 minutes
          minutes = [watcher.fallback_expire_minutes_when_event_past.to_i, 2].max
          Rails.logger.info("Watcher #{watcher.id}: Event start time is in the past, using fallback expiry of #{minutes} minutes from now")
          (Time.current + minutes.minutes).to_i
        else
          Rails.logger.info("Watcher #{watcher.id}: Event start time is in the past and no fallback configured, using default 90 seconds (30s effective with 1-min Polymarket buffer)")
          (Time.current + 90.seconds).to_i
        end
      else
        # Event is in the future, use calculated expiry
        calculated_expiry.to_i
      end
    elsif watcher.fallback_ttl_minutes && trade.event_start_time.nil?
      # Only use fallback TTL when event time is unknown
      minutes = [watcher.fallback_ttl_minutes.to_i, 2].max
      (Time.current + minutes.minutes).to_i
    else
      # Default: 90 seconds expiration (30s effective with 1-min Polymarket buffer). Never GTC.
      Rails.logger.info("Watcher #{watcher.id}: No expiration settings matched, using default 90 seconds")
      (Time.current + 90.seconds).to_i
    end
  end

  def create_skipped_order(watcher, trade, reason, details: {})
    # Create a skipped order record to track why this trade wasn't copied
    PolymarketOrder.create!(
      admin_user: watcher.polymarket_account&.admin_user,
      polymarket_account: watcher.polymarket_account,
      polymarket_trade: trade,
      order_id: "skipped_#{SecureRandom.hex(8)}",
      status: 'SKIPPED',
      side: trade.side,
      token_id: trade.token_id,
      price: trade.price,
      size: trade.size,
      payload: {
        watcher_id: watcher.id,
        skip_reason: reason,
        skip_details: details,
        skipped_at: Time.current.iso8601
      },
      last_response: {},
      placed_at: Time.current,
      last_checked_at: Time.current,
      error: reason
    )
    Rails.logger.info("Watcher #{watcher.id}: created SKIPPED order record for trade #{trade.id}: #{reason}")
  rescue => e
    Rails.logger.error("Failed to create SKIPPED order record: #{e.message}")
  end
end


