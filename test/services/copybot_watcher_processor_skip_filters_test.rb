require "test_helper"

class CopybotWatcherProcessorSkipFiltersTest < ActiveSupport::TestCase
  setup do
    @processor = CopybotWatcherProcessor.new
    @admin = AdminUser.create!(email: "test@example.com", password: "password123456")
    @account = PolymarketAccount.create!(
      admin_user: @admin,
      name: "Test Account",
      funder_address: "0x" + "a" * 40,
      encrypted_funder_key: "0x" + "b" * 64,
      api_key: "test_key",
      api_secret: "test_secret",
      api_passphrase: "test_pass",
      signature_type: 1,
      status: :active
    )
  end

  def build_watcher(attrs = {})
    defaults = {
      polymarket_account: @account,
      source_wallet_address: "0x" + "c" * 40,
      trade_type_filter: "both",
      copy_size_mode: "percent",
      copy_size_value: 100.0,
      enabled: true,
    }
    CopybotWatcher.new(defaults.merge(attrs))
  end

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
      admin_user_id: @admin.id,
      proxy_wallet: "0x" + "c" * 40,
      user_address: "0x" + "c" * 40,
    }
    OpenStruct.new(defaults.merge(attrs))
  end

  # =========================================================================
  # skip_if_event_start_time_unknown
  # =========================================================================

  test "skips trade when event start time is unknown and skip flag is enabled" do
    watcher = build_watcher(skip_if_event_start_time_unknown: true)
    trade = build_trade(event_start_time: nil)

    result = @processor.send(:handle_watcher_for_trade, watcher, trade, dry_run: true)

    assert_equal false, result[:ok]
    assert_equal true, result[:skipped]
    assert_equal "event_start_time_unknown", result[:reason]
  end

  test "does not skip trade when event start time is unknown and skip flag is disabled" do
    watcher = build_watcher(skip_if_event_start_time_unknown: false)
    trade = build_trade(event_start_time: nil)

    # This will proceed past the skip filter and eventually try to place an order.
    # We just need to verify it doesn't return the skip reason.
    # Since we can't mock the CLOB client, we expect it to either succeed or fail
    # for a different reason (not the skip filter).
    result = @processor.send(:handle_watcher_for_trade, watcher, trade, dry_run: true)

    if result.is_a?(Hash) && result[:skipped]
      refute_equal "event_start_time_unknown", result[:reason]
    end
  end

  test "does not skip trade when event start time IS known even if skip flag is enabled" do
    watcher = build_watcher(skip_if_event_start_time_unknown: true)
    trade = build_trade(event_start_time: 2.hours.from_now)

    result = @processor.send(:handle_watcher_for_trade, watcher, trade, dry_run: true)

    if result.is_a?(Hash) && result[:skipped]
      refute_equal "event_start_time_unknown", result[:reason]
    end
  end

  # =========================================================================
  # max_days_until_event_start
  # =========================================================================

  test "skips trade when event is too far in the future" do
    watcher = build_watcher(max_days_until_event_start: 7)
    trade = build_trade(event_start_time: 10.days.from_now)

    result = @processor.send(:handle_watcher_for_trade, watcher, trade, dry_run: true)

    assert_equal false, result[:ok]
    assert_equal true, result[:skipped]
    assert_equal "event_too_far", result[:reason]
  end

  test "does not skip trade when event is within max days" do
    watcher = build_watcher(max_days_until_event_start: 7)
    trade = build_trade(event_start_time: 3.days.from_now)

    result = @processor.send(:handle_watcher_for_trade, watcher, trade, dry_run: true)

    if result.is_a?(Hash) && result[:skipped]
      refute_equal "event_too_far", result[:reason]
    end
  end

  test "does not skip trade when max_days_until_event_start is nil (no limit)" do
    watcher = build_watcher(max_days_until_event_start: nil)
    trade = build_trade(event_start_time: 365.days.from_now)

    result = @processor.send(:handle_watcher_for_trade, watcher, trade, dry_run: true)

    if result.is_a?(Hash) && result[:skipped]
      refute_equal "event_too_far", result[:reason]
    end
  end

  test "does not apply max_days check for past events" do
    watcher = build_watcher(max_days_until_event_start: 7)
    trade = build_trade(event_start_time: 1.hour.ago)

    result = @processor.send(:handle_watcher_for_trade, watcher, trade, dry_run: true)

    if result.is_a?(Hash) && result[:skipped]
      refute_equal "event_too_far", result[:reason]
    end
  end

  test "skips at exact boundary - event at max_days + 1 minute" do
    watcher = build_watcher(max_days_until_event_start: 1)
    trade = build_trade(event_start_time: (1.day + 1.minute).from_now)

    result = @processor.send(:handle_watcher_for_trade, watcher, trade, dry_run: true)

    assert_equal false, result[:ok]
    assert_equal true, result[:skipped]
    assert_equal "event_too_far", result[:reason]
  end

  # =========================================================================
  # skip_if_event_live
  # =========================================================================

  test "skips trade when event is live and skip_if_event_live is enabled" do
    watcher = build_watcher(skip_if_event_live: true)
    trade = build_trade(event_start_time: 30.minutes.ago)

    result = @processor.send(:handle_watcher_for_trade, watcher, trade, dry_run: true)

    assert_equal false, result[:ok]
    assert_equal true, result[:skipped]
    assert_equal "event_live", result[:reason]
  end

  test "does not skip live event when skip_if_event_live is disabled" do
    watcher = build_watcher(skip_if_event_live: false)
    trade = build_trade(event_start_time: 30.minutes.ago)

    result = @processor.send(:handle_watcher_for_trade, watcher, trade, dry_run: true)

    if result.is_a?(Hash) && result[:skipped]
      refute_equal "event_live", result[:reason]
    end
  end

  # =========================================================================
  # skip_if_event_upcoming
  # =========================================================================

  test "skips trade when event is upcoming and skip_if_event_upcoming is enabled" do
    watcher = build_watcher(skip_if_event_upcoming: true)
    trade = build_trade(event_start_time: 2.hours.from_now)

    result = @processor.send(:handle_watcher_for_trade, watcher, trade, dry_run: true)

    assert_equal false, result[:ok]
    assert_equal true, result[:skipped]
    assert_equal "event_upcoming", result[:reason]
  end

  test "does not skip upcoming event when skip_if_event_upcoming is disabled" do
    watcher = build_watcher(skip_if_event_upcoming: false)
    trade = build_trade(event_start_time: 2.hours.from_now)

    result = @processor.send(:handle_watcher_for_trade, watcher, trade, dry_run: true)

    if result.is_a?(Hash) && result[:skipped]
      refute_equal "event_upcoming", result[:reason]
    end
  end

  # =========================================================================
  # Combination scenarios
  # =========================================================================

  test "skip_if_event_live takes priority over max_days_until_event_start for past events" do
    watcher = build_watcher(
      skip_if_event_live: true,
      max_days_until_event_start: 7
    )
    trade = build_trade(event_start_time: 1.hour.ago)

    result = @processor.send(:handle_watcher_for_trade, watcher, trade, dry_run: true)

    assert_equal "event_live", result[:reason]
  end

  test "skip_if_event_upcoming takes priority over max_days_until_event_start" do
    watcher = build_watcher(
      skip_if_event_upcoming: true,
      max_days_until_event_start: 30
    )
    trade = build_trade(event_start_time: 2.days.from_now)

    result = @processor.send(:handle_watcher_for_trade, watcher, trade, dry_run: true)

    assert_equal "event_upcoming", result[:reason]
  end

  test "max_days_until_event_start fires before skip_if_event_starts_within_minutes for far future" do
    watcher = build_watcher(
      max_days_until_event_start: 7,
      skip_if_event_starts_within_minutes: 30
    )
    trade = build_trade(event_start_time: 10.days.from_now)

    result = @processor.send(:handle_watcher_for_trade, watcher, trade, dry_run: true)

    assert_equal "event_too_far", result[:reason]
  end

  # =========================================================================
  # Real-world scenarios
  # =========================================================================

  # --- NBA game already tipped off ---
  # Source trader buys "Lakers to win" during a live NBA game.
  # Watcher has skip_if_event_live=true (only wants pre-game bets).
  # Expected: SKIPPED — game is already live.
  test "scenario: NBA game in progress, skip_if_event_live skips the copy" do
    watcher = build_watcher(skip_if_event_live: true, skip_if_event_upcoming: false)
    trade = build_trade(
      side: "BUY",
      price: 0.65,
      shares: 50.0,
      event_start_time: 45.minutes.ago  # game tipped off 45 min ago
    )

    result = @processor.send(:handle_watcher_for_trade, watcher, trade, dry_run: true)

    assert_equal true, result[:skipped]
    assert_equal "event_live", result[:reason]
  end

  # --- NFL game hasn't kicked off yet ---
  # Source trader buys "Chiefs ML" 2 hours before kickoff.
  # Watcher has skip_if_event_upcoming=true (only wants live/in-play bets).
  # Expected: SKIPPED — game hasn't started yet.
  test "scenario: NFL pre-game trade, skip_if_event_upcoming skips the copy" do
    watcher = build_watcher(skip_if_event_live: false, skip_if_event_upcoming: true)
    trade = build_trade(
      side: "BUY",
      price: 0.52,
      shares: 200.0,
      event_start_time: 2.hours.from_now  # kickoff in 2 hours
    )

    result = @processor.send(:handle_watcher_for_trade, watcher, trade, dry_run: true)

    assert_equal true, result[:skipped]
    assert_equal "event_upcoming", result[:reason]
  end

  # --- Political market with no start time ---
  # Source trader buys "Will X win the election?" — no event_start_time from Polymarket.
  # Watcher has skip_if_event_start_time_unknown=true (only wants events with known timing).
  # Expected: SKIPPED — we don't know when this resolves.
  test "scenario: political market with no start time, skip flag skips the copy" do
    watcher = build_watcher(skip_if_event_start_time_unknown: true)
    trade = build_trade(
      side: "BUY",
      price: 0.40,
      shares: 300.0,
      event_start_time: nil
    )

    result = @processor.send(:handle_watcher_for_trade, watcher, trade, dry_run: true)

    assert_equal true, result[:skipped]
    assert_equal "event_start_time_unknown", result[:reason]
  end

  # --- Political market with no start time, but watcher allows it ---
  # Same political market, but watcher does NOT have the skip flag.
  # Expected: NOT skipped for this reason (may proceed or fail later for other reasons).
  test "scenario: political market with no start time, skip flag disabled, not skipped" do
    watcher = build_watcher(skip_if_event_start_time_unknown: false)
    trade = build_trade(
      side: "BUY",
      price: 0.40,
      shares: 300.0,
      event_start_time: nil
    )

    result = @processor.send(:handle_watcher_for_trade, watcher, trade, dry_run: true)

    if result.is_a?(Hash) && result[:skipped]
      refute_equal "event_start_time_unknown", result[:reason]
    end
  end

  # --- Super Bowl is 3 weeks away, watcher only wants events within 7 days ---
  # Source trader buys a Super Bowl futures bet.
  # Watcher has max_days_until_event_start=7.
  # Expected: SKIPPED — event is 21 days out, exceeds 7-day window.
  test "scenario: Super Bowl futures bet too far out, max_days skips the copy" do
    watcher = build_watcher(max_days_until_event_start: 7)
    trade = build_trade(
      side: "BUY",
      price: 0.30,
      shares: 100.0,
      event_start_time: 21.days.from_now  # Super Bowl 3 weeks away
    )

    result = @processor.send(:handle_watcher_for_trade, watcher, trade, dry_run: true)

    assert_equal true, result[:skipped]
    assert_equal "event_too_far", result[:reason]
  end

  # --- Tomorrow's MLB game, watcher allows up to 7 days ---
  # Source trader buys "Yankees to win" for tomorrow's game.
  # Watcher has max_days_until_event_start=7.
  # Expected: NOT skipped for max_days (1 day < 7 days).
  test "scenario: tomorrow's MLB game within max_days, not skipped for distance" do
    watcher = build_watcher(max_days_until_event_start: 7)
    trade = build_trade(
      side: "BUY",
      price: 0.55,
      shares: 80.0,
      event_start_time: 1.day.from_now  # tomorrow
    )

    result = @processor.send(:handle_watcher_for_trade, watcher, trade, dry_run: true)

    if result.is_a?(Hash) && result[:skipped]
      refute_equal "event_too_far", result[:reason]
    end
  end

  # --- UFC fight is live, watcher only wants pre-event bets ---
  # Source trader sells a position during a live UFC fight.
  # Watcher has skip_if_event_live=true.
  # Expected: SKIPPED — applies to SELL trades too, not just BUY.
  test "scenario: live UFC fight SELL trade, skip_if_event_live still applies" do
    watcher = build_watcher(skip_if_event_live: true)
    trade = build_trade(
      side: "SELL",
      price: 0.70,
      shares: 50.0,
      event_start_time: 20.minutes.ago  # fight started 20 min ago
    )

    result = @processor.send(:handle_watcher_for_trade, watcher, trade, dry_run: true)

    assert_equal true, result[:skipped]
    assert_equal "event_live", result[:reason]
  end

  # --- Both skip_if_event_live and skip_if_event_upcoming enabled ---
  # This config means "skip everything with a known start time" (only allow unknown timing).
  # Source trader trades on a soccer match starting in 1 hour.
  # Expected: SKIPPED — upcoming.
  test "scenario: both live and upcoming skips enabled, upcoming event is skipped" do
    watcher = build_watcher(skip_if_event_live: true, skip_if_event_upcoming: true)
    trade = build_trade(
      side: "BUY",
      price: 0.48,
      shares: 150.0,
      event_start_time: 1.hour.from_now
    )

    result = @processor.send(:handle_watcher_for_trade, watcher, trade, dry_run: true)

    assert_equal true, result[:skipped]
    assert_equal "event_upcoming", result[:reason]
  end

  # --- Both skip_if_event_live and skip_if_event_upcoming enabled ---
  # Same watcher, but source trader trades on a live soccer match.
  # Expected: SKIPPED — live.
  test "scenario: both live and upcoming skips enabled, live event is skipped" do
    watcher = build_watcher(skip_if_event_live: true, skip_if_event_upcoming: true)
    trade = build_trade(
      side: "BUY",
      price: 0.60,
      shares: 150.0,
      event_start_time: 15.minutes.ago
    )

    result = @processor.send(:handle_watcher_for_trade, watcher, trade, dry_run: true)

    assert_equal true, result[:skipped]
    assert_equal "event_live", result[:reason]
  end

  # --- Both live+upcoming skips enabled, political market (no start time) ---
  # This is the only kind of trade that passes through both filters.
  # Expected: NOT skipped by live/upcoming (no start time to evaluate).
  test "scenario: both live and upcoming skips enabled, no start time passes through" do
    watcher = build_watcher(
      skip_if_event_live: true,
      skip_if_event_upcoming: true,
      skip_if_event_start_time_unknown: false
    )
    trade = build_trade(
      side: "BUY",
      price: 0.35,
      shares: 500.0,
      event_start_time: nil  # political/crypto market
    )

    result = @processor.send(:handle_watcher_for_trade, watcher, trade, dry_run: true)

    if result.is_a?(Hash) && result[:skipped]
      refute_equal "event_live", result[:reason]
      refute_equal "event_upcoming", result[:reason]
    end
  end
end
