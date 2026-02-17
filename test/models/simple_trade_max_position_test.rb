require "test_helper"
require "minitest/mock"

class SimpleTradeMaxPositionTest < ActiveSupport::TestCase
  setup do
    @admin = AdminUser.create!(email: "st-maxpos@example.com", password: "password123456")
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
    # Skip the generate_simple_trade! callback that fires on ApiRequestLog creation
    ApiRequestLog.skip_callback(:create, :after, :generate_simple_trade!)
    @api_log = ApiRequestLog.create!(kind: "test", url: "https://example.com", content: {}, admin_user: @admin)
  end

  teardown do
    ApiRequestLog.set_callback(:create, :after, :generate_simple_trade!)
  end

  def build_watcher(attrs = {})
    defaults = {
      polymarket_account: @account,
      source_wallet_address: "0x" + "c" * 40,
      trade_type_filter: "both",
      copy_size_mode: "fixed_usdc",
      copy_size_value: 20.0,
      enabled: true,
    }
    CopybotWatcher.create!(defaults.merge(attrs))
  end

  def trade_data(attrs = {})
    {
      transaction_hash: "0x#{SecureRandom.hex(32)}",
      clob_token_id: "token_123",
      side: "BUY",
      price: 0.50,
      shares: 100.0,
      size: 100.0,
      outcome: "Yes",
      user: "0x" + "d" * 40,
      proxy_wallet: "0x" + "e" * 40,
    }.merge(attrs)
  end

  def market_data(attrs = {})
    {
      "conditionId" => "cond_123",
      "negRisk" => false,
      "gameStartTime" => 2.hours.from_now.iso8601,
    }.merge(attrs)
  end

  # Stub PolymarketClient to return a given position value
  def stub_position_value(value, &block)
    mock_client = Object.new
    mock_client.define_singleton_method(:get_market_position_value) { |*_args| value }
    PolymarketClient.stub(:new, mock_client, &block)
  end

  # Stub PolymarketClobClient to prevent real API calls from place_bet!
  # Returns no orderID so the poll job doesn't try to poll
  def stub_clob_client(&block)
    mock_clob = Object.new
    mock_clob.define_singleton_method(:place_bet_simple) do |**_args|
      { "status" => "live" }
    end
    PolymarketClobClient.stub(:new, mock_clob) do
      # Also stub the poll job to prevent async API calls
      SimpleTradeOrderPollJob.stub(:perform_later, nil, &block)
    end
  end

  # Helper: call create_from_trade_and_market_data with stubs
  def create_simple_trade(watcher:, td: trade_data, md: market_data, position_value: 0.0)
    result = nil
    stub_position_value(position_value) do
      stub_clob_client do
        result = SimpleTrade.create_from_trade_and_market_data(
          api_request_log: @api_log,
          trade_data: td,
          market_data: md,
          copybot_watcher: watcher,
          admin_user: @admin
        )
      end
    end
    result
  end

  # =========================================================================
  # Max position resize tests
  # =========================================================================

  # --- Trade fits entirely, no resize needed ---
  # Max $50, current position $0, trade notional = 40 shares @ $0.50 = $20.
  # Expected: trade placed at full size (40 shares).
  test "trade fits under max position, no resize needed" do
    watcher = build_watcher(max_position_value: 50.0, copy_size_mode: "fixed_usdc", copy_size_value: 20.0)

    result = create_simple_trade(watcher: watcher, position_value: 0.0)

    assert result.present?, "SimpleTrade should be created"
    refute result.skipped?, "Trade should not be skipped"
    assert_equal 40.0, result.size.to_f  # $20 / $0.50 = 40 shares
  end

  # --- Trade exceeds remaining capacity, resize to fit ---
  # Max $50, current position $35, trade would be $20 -> only $15 remaining.
  # At $0.50/share, $15 buys 30 shares.
  # Expected: resized from 40 shares to 30 shares.
  test "trade resized to fit remaining capacity" do
    watcher = build_watcher(max_position_value: 50.0, copy_size_mode: "fixed_usdc", copy_size_value: 20.0)

    result = create_simple_trade(watcher: watcher, position_value: 35.0)

    assert result.present?, "SimpleTrade should be created"
    refute result.skipped?, "Trade should not be skipped"
    assert_equal 30.0, result.size.to_f  # $15 remaining / $0.50 = 30 shares
  end

  # --- Position already at max, no room at all ---
  # Max $50, current position $50, any trade should be skipped.
  # Expected: SKIPPED (remaining capacity is 0).
  test "position already at max, trade skipped entirely" do
    watcher = build_watcher(max_position_value: 50.0, copy_size_mode: "fixed_usdc", copy_size_value: 20.0)

    result = create_simple_trade(watcher: watcher, position_value: 50.0)

    assert result.present?, "SimpleTrade should be created (as skipped record)"
    assert result.skipped?, "Trade should be skipped"
    assert_match(/already at or above max/, result.error)
  end

  # --- Position over max (market moved), still skipped ---
  # Max $50, current position $60 (price went up since last trade).
  # Expected: SKIPPED.
  test "position over max due to price movement, trade skipped" do
    watcher = build_watcher(max_position_value: 50.0, copy_size_mode: "fixed_usdc", copy_size_value: 10.0)

    result = create_simple_trade(watcher: watcher, position_value: 60.0)

    assert result.present?, "SimpleTrade should be created (as skipped record)"
    assert result.skipped?, "Trade should be skipped"
    assert_match(/already at or above max/, result.error)
  end

  # --- Resize would result in fewer than 5 shares (minimum), skip ---
  # Max $50, current position $49, remaining $1. At $0.50/share = 2 shares (< 5 minimum).
  # Expected: SKIPPED (resized below minimum).
  test "resized below minimum shares, trade skipped" do
    watcher = build_watcher(max_position_value: 50.0, copy_size_mode: "fixed_usdc", copy_size_value: 20.0)

    result = create_simple_trade(watcher: watcher, position_value: 49.0)

    assert result.present?, "SimpleTrade should be created (as skipped record)"
    assert result.skipped?, "Trade should be skipped"
    assert_match(/below minimum/, result.error)
  end

  # --- Resize results in exactly 5 shares (minimum), should proceed ---
  # Max $50, current position $47.50, remaining $2.50. At $0.50/share = 5 shares (= minimum).
  # Expected: NOT skipped — exactly at minimum.
  test "resized to exactly minimum shares, trade proceeds" do
    watcher = build_watcher(max_position_value: 50.0, copy_size_mode: "fixed_usdc", copy_size_value: 20.0)

    result = create_simple_trade(watcher: watcher, position_value: 47.50)

    assert result.present?, "SimpleTrade should be created"
    refute result.skipped?, "Trade should not be skipped"
    assert_equal 5.0, result.size.to_f  # $2.50 remaining / $0.50 = 5 shares (exactly minimum)
  end

  # --- SELL trades bypass max position check entirely ---
  # Max $50, current position $100. SELL should still go through.
  # Expected: NOT skipped for max_position (SELL ignores the check).
  test "SELL trade bypasses max position check" do
    watcher = build_watcher(max_position_value: 50.0, copy_size_mode: "percent", copy_size_value: 100.0)
    td = trade_data(side: "SELL", shares: 100.0)

    # No position stub needed — SELL trades don't check max position
    result = nil
    stub_clob_client do
      result = SimpleTrade.create_from_trade_and_market_data(
        api_request_log: @api_log,
        trade_data: td,
        market_data: market_data,
        copybot_watcher: watcher,
        admin_user: @admin
      )
    end

    assert result.present?, "SimpleTrade should be created"
    refute result.skipped?, "SELL trade should not be skipped for max position"
  end

  # --- max_position_value is nil (no limit), large trade goes through ---
  # Expected: NOT skipped for max_position.
  test "no max position configured, trade not capped" do
    watcher = build_watcher(max_position_value: nil, copy_size_mode: "fixed_usdc", copy_size_value: 1000.0)

    # No position stub needed — nil max_position_value skips the check
    result = nil
    stub_clob_client do
      result = SimpleTrade.create_from_trade_and_market_data(
        api_request_log: @api_log,
        trade_data: trade_data,
        market_data: market_data,
        copybot_watcher: watcher,
        admin_user: @admin
      )
    end

    assert result.present?, "SimpleTrade should be created"
    refute result.skipped?, "Trade should not be skipped"
    assert_equal 2000.0, result.size.to_f  # $1000 / $0.50 = 2000 shares
  end
end
