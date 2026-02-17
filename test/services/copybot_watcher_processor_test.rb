require "test_helper"

class CopybotWatcherProcessorTest < ActiveSupport::TestCase
  setup do
    @processor = CopybotWatcherProcessor.new
  end

  # Helper to build a watcher-like object with only the fields we need
  def build_watcher(attrs = {})
    defaults = {
      id: 1,
      expire_minutes_before_event_start: nil,
      fallback_expire_minutes_when_event_past: nil,
      fallback_ttl_minutes: nil,
      skip_if_event_live: false,
      skip_if_event_upcoming: false,
      skip_if_event_start_time_unknown: false,
      max_days_until_event_start: nil,
      skip_if_event_starts_within_minutes: nil,
      max_slippage_cents_buy: nil,
      max_slippage_cents_sell: nil,
      copy_size_mode: "percent",
      copy_size_value: 100.0,
      max_position_value: nil,
      trade_type_filter: "both",
      enabled: true,
    }

    watcher = OpenStruct.new(defaults.merge(attrs))

    # Define predicate methods that ActiveRecord would auto-generate
    watcher.define_singleton_method(:skip_if_event_live?) { skip_if_event_live }
    watcher.define_singleton_method(:skip_if_event_upcoming?) { skip_if_event_upcoming }
    watcher.define_singleton_method(:skip_if_event_start_time_unknown?) { skip_if_event_start_time_unknown }
    watcher.define_singleton_method(:taker_only?) { trade_type_filter == "taker_only" }
    watcher.define_singleton_method(:maker_only?) { trade_type_filter == "maker_only" }
    watcher.define_singleton_method(:percent?) { copy_size_mode == "percent" }
    watcher.define_singleton_method(:fixed_usdc?) { copy_size_mode == "fixed_usdc" }
    watcher
  end

  # Helper to build a trade-like object
  def build_trade(attrs = {})
    defaults = {
      id: 1,
      event_start_time: nil,
      price: 0.55,
      side: "BUY",
      shares: 100.0,
      size: 100.0,
      token_id: "token_123",
      condition_id: "cond_123",
      outcome: "Yes",
      raw_data: {},
      raw_json: {},
      admin_user_id: 1,
      proxy_wallet: "0x" + "a" * 40,
      user_address: "0x" + "a" * 40,
    }
    OpenStruct.new(defaults.merge(attrs))
  end

  # =========================================================================
  # compute_expiration_epoch tests
  # =========================================================================

  test "returns default 90s when no expiration settings configured" do
    watcher = build_watcher
    trade = build_trade

    result = @processor.send(:compute_expiration_epoch, watcher, trade)

    expected_min = (Time.current + 90.seconds).to_i - 2
    expected_max = (Time.current + 90.seconds).to_i + 2
    assert_includes (expected_min..expected_max), result
  end

  test "returns default 90s when expire_minutes_before_event_start set but no event_start_time" do
    watcher = build_watcher(expire_minutes_before_event_start: 10)
    trade = build_trade(event_start_time: nil)

    result = @processor.send(:compute_expiration_epoch, watcher, trade)

    expected_min = (Time.current + 90.seconds).to_i - 2
    expected_max = (Time.current + 90.seconds).to_i + 2
    assert_includes (expected_min..expected_max), result
  end

  test "computes expiry based on event start time minus configured minutes" do
    event_start = 2.hours.from_now
    watcher = build_watcher(expire_minutes_before_event_start: 10)
    trade = build_trade(event_start_time: event_start)

    result = @processor.send(:compute_expiration_epoch, watcher, trade)
    expected = (event_start - 10.minutes).to_i

    assert_equal expected, result
  end

  test "uses fallback_expire_minutes_when_event_past when calculated expiry is in the past" do
    event_start = 30.minutes.ago
    watcher = build_watcher(
      expire_minutes_before_event_start: 10,
      fallback_expire_minutes_when_event_past: 5
    )
    trade = build_trade(event_start_time: event_start)

    result = @processor.send(:compute_expiration_epoch, watcher, trade)

    # Should be approximately now + 5 minutes
    expected_min = (Time.current + 5.minutes).to_i - 2
    expected_max = (Time.current + 5.minutes).to_i + 2
    assert_includes (expected_min..expected_max), result
  end

  test "enforces minimum 2 minutes for fallback_expire_minutes_when_event_past" do
    event_start = 30.minutes.ago
    watcher = build_watcher(
      expire_minutes_before_event_start: 10,
      fallback_expire_minutes_when_event_past: 1  # below minimum of 2
    )
    trade = build_trade(event_start_time: event_start)

    result = @processor.send(:compute_expiration_epoch, watcher, trade)

    # Should use 2 minutes (the minimum), not 1
    expected_min = (Time.current + 2.minutes).to_i - 2
    expected_max = (Time.current + 2.minutes).to_i + 2
    assert_includes (expected_min..expected_max), result
  end

  test "uses default 90 seconds when event past and no fallback configured" do
    event_start = 30.minutes.ago
    watcher = build_watcher(
      expire_minutes_before_event_start: 10,
      fallback_expire_minutes_when_event_past: nil
    )
    trade = build_trade(event_start_time: event_start)

    result = @processor.send(:compute_expiration_epoch, watcher, trade)

    expected_min = (Time.current + 90.seconds).to_i - 2
    expected_max = (Time.current + 90.seconds).to_i + 2
    assert_includes (expected_min..expected_max), result
  end

  test "uses fallback_ttl_minutes when event start time is unknown" do
    watcher = build_watcher(fallback_ttl_minutes: 15)
    trade = build_trade(event_start_time: nil)

    result = @processor.send(:compute_expiration_epoch, watcher, trade)

    expected_min = (Time.current + 15.minutes).to_i - 2
    expected_max = (Time.current + 15.minutes).to_i + 2
    assert_includes (expected_min..expected_max), result
  end

  test "enforces minimum 2 minutes for fallback_ttl_minutes" do
    watcher = build_watcher(fallback_ttl_minutes: 1)
    trade = build_trade(event_start_time: nil)

    result = @processor.send(:compute_expiration_epoch, watcher, trade)

    # Should use 2 minutes (the minimum), not 1
    expected_min = (Time.current + 2.minutes).to_i - 2
    expected_max = (Time.current + 2.minutes).to_i + 2
    assert_includes (expected_min..expected_max), result
  end

  test "does not use fallback_ttl_minutes when event start time IS known" do
    watcher = build_watcher(fallback_ttl_minutes: 15)
    trade = build_trade(event_start_time: 2.hours.from_now)

    result = @processor.send(:compute_expiration_epoch, watcher, trade)

    # fallback_ttl_minutes should NOT apply when event_start_time is present
    # and expire_minutes_before_event_start is nil — should get default 90s instead
    expected_min = (Time.current + 90.seconds).to_i - 2
    expected_max = (Time.current + 90.seconds).to_i + 2
    assert_includes (expected_min..expected_max), result
  end

  test "expire_minutes_before_event_start takes priority over fallback_ttl_minutes" do
    event_start = 2.hours.from_now
    watcher = build_watcher(
      expire_minutes_before_event_start: 10,
      fallback_ttl_minutes: 15
    )
    trade = build_trade(event_start_time: event_start)

    result = @processor.send(:compute_expiration_epoch, watcher, trade)
    expected = (event_start - 10.minutes).to_i

    assert_equal expected, result
  end

  test "expire_minutes_before_event_start of 0 means expire at event start time" do
    event_start = 2.hours.from_now
    watcher = build_watcher(expire_minutes_before_event_start: 0)
    trade = build_trade(event_start_time: event_start)

    result = @processor.send(:compute_expiration_epoch, watcher, trade)
    expected = event_start.to_i

    assert_equal expected, result
  end

  test "large expire_minutes_before_event_start triggers past-event fallback" do
    event_start = 30.minutes.from_now
    watcher = build_watcher(
      expire_minutes_before_event_start: 60,  # 60 min before, but event is only 30 min away
      fallback_expire_minutes_when_event_past: 10
    )
    trade = build_trade(event_start_time: event_start)

    result = @processor.send(:compute_expiration_epoch, watcher, trade)

    # calculated_expiry = 30.minutes.from_now - 60.minutes = 30.minutes.ago (in the past)
    # So fallback of 10 minutes should be used
    expected_min = (Time.current + 10.minutes).to_i - 2
    expected_max = (Time.current + 10.minutes).to_i + 2
    assert_includes (expected_min..expected_max), result
  end

  # =========================================================================
  # Real-world expiration scenarios
  # =========================================================================

  # --- NBA game tips off in 3 hours, watcher wants orders to cancel 10 min before tip ---
  # Source trader buys "Celtics to win" at $0.62.
  # Watcher: expire_minutes_before_event_start=10
  # Expected: order expires at (tip_off - 10 min) = 2h50m from now.
  test "scenario: NBA pre-game trade, order expires 10 min before tip-off" do
    tip_off = 3.hours.from_now
    watcher = build_watcher(expire_minutes_before_event_start: 10)
    trade = build_trade(side: "BUY", price: 0.62, event_start_time: tip_off)

    result = @processor.send(:compute_expiration_epoch, watcher, trade)

    expected = (tip_off - 10.minutes).to_i
    assert_equal expected, result
    # Verify it's roughly 2h50m from now
    assert_in_delta 170 * 60, (result - Time.current.to_i), 5
  end

  # --- MLB game already started 2 hours ago, source trader is betting live ---
  # Watcher: expire_minutes_before_event_start=10, fallback_expire_minutes_when_event_past=15
  # The calculated expiry (game_start - 10min) is 2h10m in the past.
  # Expected: use fallback, order expires 15 min from now.
  test "scenario: live MLB game, fallback expiry of 15 min from now" do
    first_pitch = 2.hours.ago
    watcher = build_watcher(
      expire_minutes_before_event_start: 10,
      fallback_expire_minutes_when_event_past: 15
    )
    trade = build_trade(side: "BUY", price: 0.45, event_start_time: first_pitch)

    result = @processor.send(:compute_expiration_epoch, watcher, trade)

    expected_min = (Time.current + 15.minutes).to_i - 2
    expected_max = (Time.current + 15.minutes).to_i + 2
    assert_includes (expected_min..expected_max), result
  end

  # --- NHL game started 30 min ago, no fallback configured ---
  # Watcher: expire_minutes_before_event_start=10, no fallback_expire_minutes_when_event_past
  # Expected: default 90s expiration (short-lived order for a live game).
  test "scenario: live NHL game, no fallback, gets default 90s expiry" do
    puck_drop = 30.minutes.ago
    watcher = build_watcher(
      expire_minutes_before_event_start: 10,
      fallback_expire_minutes_when_event_past: nil
    )
    trade = build_trade(side: "BUY", price: 0.58, event_start_time: puck_drop)

    result = @processor.send(:compute_expiration_epoch, watcher, trade)

    expected_min = (Time.current + 90.seconds).to_i - 2
    expected_max = (Time.current + 90.seconds).to_i + 2
    assert_includes (expected_min..expected_max), result
  end

  # --- Political market (e.g., "Will the bill pass?") — no event start time ---
  # Watcher: fallback_ttl_minutes=30 (keep order open for 30 min since no game timing)
  # Expected: order expires 30 min from now.
  test "scenario: political market, no start time, fallback TTL of 30 min" do
    watcher = build_watcher(fallback_ttl_minutes: 30)
    trade = build_trade(side: "BUY", price: 0.35, event_start_time: nil)

    result = @processor.send(:compute_expiration_epoch, watcher, trade)

    expected_min = (Time.current + 30.minutes).to_i - 2
    expected_max = (Time.current + 30.minutes).to_i + 2
    assert_includes (expected_min..expected_max), result
  end

  # --- Crypto market (e.g., "BTC above $100k?") — no event start time, no TTL configured ---
  # Watcher: no expiration settings at all
  # Expected: default 90s (never GTC).
  test "scenario: crypto market, no settings at all, gets default 90s not GTC" do
    watcher = build_watcher
    trade = build_trade(side: "BUY", price: 0.72, event_start_time: nil)

    result = @processor.send(:compute_expiration_epoch, watcher, trade)

    expected_min = (Time.current + 90.seconds).to_i - 2
    expected_max = (Time.current + 90.seconds).to_i + 2
    assert_includes (expected_min..expected_max), result
  end

  # --- Soccer match kicks off in 20 min, watcher wants expire 30 min before ---
  # expire_minutes_before_event_start=30, but the game is only 20 min away.
  # calculated_expiry = kick_off - 30min = 10 min AGO (past).
  # Watcher: fallback_expire_minutes_when_event_past=5
  # Expected: use fallback, order expires 5 min from now.
  test "scenario: soccer match close to kickoff, expire offset exceeds time remaining" do
    kick_off = 20.minutes.from_now
    watcher = build_watcher(
      expire_minutes_before_event_start: 30,
      fallback_expire_minutes_when_event_past: 5
    )
    trade = build_trade(side: "BUY", price: 0.50, event_start_time: kick_off)

    result = @processor.send(:compute_expiration_epoch, watcher, trade)

    expected_min = (Time.current + 5.minutes).to_i - 2
    expected_max = (Time.current + 5.minutes).to_i + 2
    assert_includes (expected_min..expected_max), result
  end

  # --- Tennis match, watcher wants order to expire exactly at match start ---
  # expire_minutes_before_event_start=0
  # Expected: order expires exactly at event start time.
  test "scenario: tennis match, expire_minutes=0, order expires at match start" do
    match_start = 4.hours.from_now
    watcher = build_watcher(expire_minutes_before_event_start: 0)
    trade = build_trade(side: "BUY", price: 0.55, event_start_time: match_start)

    result = @processor.send(:compute_expiration_epoch, watcher, trade)

    assert_equal match_start.to_i, result
  end

  # --- UFC fight tomorrow, watcher has expire + TTL configured ---
  # Both expire_minutes_before_event_start=10 and fallback_ttl_minutes=30.
  # Since event_start_time IS known, expire_minutes takes priority.
  # Expected: order expires at (fight_start - 10min).
  test "scenario: UFC fight with both expire and TTL, expire_minutes wins when start time known" do
    fight_time = 1.day.from_now
    watcher = build_watcher(
      expire_minutes_before_event_start: 10,
      fallback_ttl_minutes: 30
    )
    trade = build_trade(side: "BUY", price: 0.42, event_start_time: fight_time)

    result = @processor.send(:compute_expiration_epoch, watcher, trade)

    expected = (fight_time - 10.minutes).to_i
    assert_equal expected, result
  end

  # --- Source trader sells during a live boxing match ---
  # Same expiration logic applies to SELL trades, not just BUY.
  # Game started 1 hour ago, fallback of 10 min configured.
  # Expected: 10 min from now (same as BUY).
  test "scenario: live boxing match SELL trade gets same expiration as BUY" do
    bell = 1.hour.ago
    watcher = build_watcher(
      expire_minutes_before_event_start: 10,
      fallback_expire_minutes_when_event_past: 10
    )
    buy_trade = build_trade(side: "BUY", price: 0.60, event_start_time: bell)
    sell_trade = build_trade(side: "SELL", price: 0.60, event_start_time: bell)

    buy_result = @processor.send(:compute_expiration_epoch, watcher, buy_trade)
    sell_result = @processor.send(:compute_expiration_epoch, watcher, sell_trade)

    assert_equal buy_result, sell_result
  end
end
