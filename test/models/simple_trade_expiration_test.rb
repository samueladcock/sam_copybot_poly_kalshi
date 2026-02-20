require "test_helper"

class SimpleTradeExpirationTest < ActiveSupport::TestCase
  # Helper to build a watcher-like object
  def build_watcher(attrs = {})
    defaults = {
      id: 1,
      expire_minutes_before_event_start: nil,
      fallback_expire_minutes_when_event_past: nil,
      fallback_ttl_minutes: nil,
      use_game_start_as_expiry: false,
    }

    OpenStruct.new(defaults.merge(attrs))
  end

  # =========================================================================
  # SimpleTrade.compute_expiration_epoch tests
  # =========================================================================

  test "returns default 90s when no expiration settings configured" do
    watcher = build_watcher
    result = SimpleTrade.send(:compute_expiration_epoch, watcher, nil)

    expected_min = (Time.current + 90.seconds).to_i - 2
    expected_max = (Time.current + 90.seconds).to_i + 2
    assert_includes (expected_min..expected_max), result
  end

  test "returns default 90s when expire_minutes_before_event_start set but no game_start_time" do
    watcher = build_watcher(expire_minutes_before_event_start: 10)
    result = SimpleTrade.send(:compute_expiration_epoch, watcher, nil)

    expected_min = (Time.current + 90.seconds).to_i - 2
    expected_max = (Time.current + 90.seconds).to_i + 2
    assert_includes (expected_min..expected_max), result
  end

  test "computes expiry based on game start time minus configured minutes" do
    game_start = 2.hours.from_now
    watcher = build_watcher(expire_minutes_before_event_start: 10)

    result = SimpleTrade.send(:compute_expiration_epoch, watcher, game_start)
    expected = (game_start - 10.minutes).to_i

    assert_equal expected, result
  end

  test "uses fallback_expire_minutes_when_event_past when calculated expiry is in the past" do
    game_start = 30.minutes.ago
    watcher = build_watcher(
      expire_minutes_before_event_start: 10,
      fallback_expire_minutes_when_event_past: 5
    )

    result = SimpleTrade.send(:compute_expiration_epoch, watcher, game_start)

    expected_min = (Time.current + 5.minutes).to_i - 2
    expected_max = (Time.current + 5.minutes).to_i + 2
    assert_includes (expected_min..expected_max), result
  end

  test "enforces minimum 2 minutes for fallback_expire_minutes_when_event_past" do
    game_start = 30.minutes.ago
    watcher = build_watcher(
      expire_minutes_before_event_start: 10,
      fallback_expire_minutes_when_event_past: 1
    )

    result = SimpleTrade.send(:compute_expiration_epoch, watcher, game_start)

    expected_min = (Time.current + 2.minutes).to_i - 2
    expected_max = (Time.current + 2.minutes).to_i + 2
    assert_includes (expected_min..expected_max), result
  end

  test "uses default 90 seconds when event past and no fallback configured" do
    game_start = 30.minutes.ago
    watcher = build_watcher(
      expire_minutes_before_event_start: 10,
      fallback_expire_minutes_when_event_past: nil
    )

    result = SimpleTrade.send(:compute_expiration_epoch, watcher, game_start)

    expected_min = (Time.current + 90.seconds).to_i - 2
    expected_max = (Time.current + 90.seconds).to_i + 2
    assert_includes (expected_min..expected_max), result
  end

  test "uses fallback_ttl_minutes when game start time is nil" do
    watcher = build_watcher(fallback_ttl_minutes: 15)

    result = SimpleTrade.send(:compute_expiration_epoch, watcher, nil)

    expected_min = (Time.current + 15.minutes).to_i - 2
    expected_max = (Time.current + 15.minutes).to_i + 2
    assert_includes (expected_min..expected_max), result
  end

  test "enforces minimum 2 minutes for fallback_ttl_minutes" do
    watcher = build_watcher(fallback_ttl_minutes: 1)

    result = SimpleTrade.send(:compute_expiration_epoch, watcher, nil)

    expected_min = (Time.current + 2.minutes).to_i - 2
    expected_max = (Time.current + 2.minutes).to_i + 2
    assert_includes (expected_min..expected_max), result
  end

  test "does not use fallback_ttl_minutes when game start time IS known" do
    watcher = build_watcher(fallback_ttl_minutes: 15)
    game_start = 2.hours.from_now

    result = SimpleTrade.send(:compute_expiration_epoch, watcher, game_start)

    # fallback_ttl_minutes should NOT apply when game_start_time is present
    # and expire_minutes_before_event_start is nil — should get default 90s instead
    expected_min = (Time.current + 90.seconds).to_i - 2
    expected_max = (Time.current + 90.seconds).to_i + 2
    assert_includes (expected_min..expected_max), result
  end

  test "expire_minutes_before_event_start takes priority over fallback_ttl_minutes" do
    game_start = 2.hours.from_now
    watcher = build_watcher(
      expire_minutes_before_event_start: 10,
      fallback_ttl_minutes: 15
    )

    result = SimpleTrade.send(:compute_expiration_epoch, watcher, game_start)
    expected = (game_start - 10.minutes).to_i

    assert_equal expected, result
  end

  test "expire_minutes_before_event_start of 0 means expire at game start time" do
    game_start = 2.hours.from_now
    watcher = build_watcher(expire_minutes_before_event_start: 0)

    result = SimpleTrade.send(:compute_expiration_epoch, watcher, game_start)
    expected = game_start.to_i

    assert_equal expected, result
  end

  test "large expire_minutes_before_event_start triggers past-event fallback" do
    game_start = 30.minutes.from_now
    watcher = build_watcher(
      expire_minutes_before_event_start: 60,
      fallback_expire_minutes_when_event_past: 10
    )

    result = SimpleTrade.send(:compute_expiration_epoch, watcher, game_start)

    # calculated_expiry = 30.minutes.from_now - 60.minutes = 30.minutes.ago (in the past)
    expected_min = (Time.current + 10.minutes).to_i - 2
    expected_max = (Time.current + 10.minutes).to_i + 2
    assert_includes (expected_min..expected_max), result
  end

  # =========================================================================
  # use_game_start_as_expiry tests
  # =========================================================================

  test "use_game_start_as_expiry uses game start time directly when in the future" do
    game_start = 3.hours.from_now
    watcher = build_watcher(use_game_start_as_expiry: true)

    result = SimpleTrade.send(:compute_expiration_epoch, watcher, game_start)

    assert_equal game_start.to_i, result
  end

  test "use_game_start_as_expiry falls back to default when game_start_time is nil" do
    watcher = build_watcher(use_game_start_as_expiry: true)

    result = SimpleTrade.send(:compute_expiration_epoch, watcher, nil)

    # Should fall through to default 90s
    expected_min = (Time.current + 90.seconds).to_i - 2
    expected_max = (Time.current + 90.seconds).to_i + 2
    assert_includes (expected_min..expected_max), result
  end

  test "use_game_start_as_expiry falls back to default when game_start_time is in the past" do
    game_start = 30.minutes.ago
    watcher = build_watcher(use_game_start_as_expiry: true)

    result = SimpleTrade.send(:compute_expiration_epoch, watcher, game_start)

    # Should fall through to default 90s (no other settings configured)
    expected_min = (Time.current + 90.seconds).to_i - 2
    expected_max = (Time.current + 90.seconds).to_i + 2
    assert_includes (expected_min..expected_max), result
  end

  test "use_game_start_as_expiry takes priority over expire_minutes_before_event_start" do
    game_start = 2.hours.from_now
    watcher = build_watcher(
      use_game_start_as_expiry: true,
      expire_minutes_before_event_start: 10
    )

    result = SimpleTrade.send(:compute_expiration_epoch, watcher, game_start)

    # Should use game_start_time directly, NOT game_start - 10 minutes
    assert_equal game_start.to_i, result
  end

  # Note: max_days_until_event_start skip is handled upstream in create_from_trade_and_market_data,
  # so trades that are too far out never reach compute_expiration_epoch

  test "use_game_start_as_expiry falls back to fallback_ttl_minutes when game_start is nil" do
    watcher = build_watcher(
      use_game_start_as_expiry: true,
      fallback_ttl_minutes: 15
    )

    result = SimpleTrade.send(:compute_expiration_epoch, watcher, nil)

    expected_min = (Time.current + 15.minutes).to_i - 2
    expected_max = (Time.current + 15.minutes).to_i + 2
    assert_includes (expected_min..expected_max), result
  end

  # =========================================================================
  # Consistency: both implementations should produce identical results
  # =========================================================================

  test "processor and simple_trade produce same result for future event" do
    event_start = 3.hours.from_now
    watcher = build_watcher(expire_minutes_before_event_start: 15)

    processor = CopybotWatcherProcessor.new
    trade = OpenStruct.new(event_start_time: event_start)

    processor_result = processor.send(:compute_expiration_epoch, watcher, trade)
    simple_result = SimpleTrade.send(:compute_expiration_epoch, watcher, event_start)

    assert_equal processor_result, simple_result
  end

  test "processor and simple_trade produce same result for past event with fallback" do
    event_start = 1.hour.ago
    watcher = build_watcher(
      expire_minutes_before_event_start: 10,
      fallback_expire_minutes_when_event_past: 5
    )

    processor = CopybotWatcherProcessor.new
    trade = OpenStruct.new(event_start_time: event_start)

    processor_result = processor.send(:compute_expiration_epoch, watcher, trade)
    simple_result = SimpleTrade.send(:compute_expiration_epoch, watcher, event_start)

    # Both should be within 1 second of each other (timing difference from sequential calls)
    assert_in_delta processor_result, simple_result, 1
  end

  test "processor and simple_trade produce same result for unknown event time with fallback_ttl" do
    watcher = build_watcher(fallback_ttl_minutes: 20)

    processor = CopybotWatcherProcessor.new
    trade = OpenStruct.new(event_start_time: nil)

    processor_result = processor.send(:compute_expiration_epoch, watcher, trade)
    simple_result = SimpleTrade.send(:compute_expiration_epoch, watcher, nil)

    assert_in_delta processor_result, simple_result, 1
  end

  test "processor and simple_trade produce same result for use_game_start_as_expiry" do
    event_start = 3.hours.from_now
    watcher = build_watcher(use_game_start_as_expiry: true)

    processor = CopybotWatcherProcessor.new
    trade = OpenStruct.new(event_start_time: event_start)

    processor_result = processor.send(:compute_expiration_epoch, watcher, trade)
    simple_result = SimpleTrade.send(:compute_expiration_epoch, watcher, event_start)

    assert_equal processor_result, simple_result
  end
end
