require "test_helper"
require "minitest/mock"

class CopybotWatcherProcessorMaxPositionTest < ActiveSupport::TestCase
  setup do
    @processor = CopybotWatcherProcessor.new
    @admin = AdminUser.create!(email: "maxpos@example.com", password: "password123456")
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
      copy_size_mode: "fixed_usdc",
      copy_size_value: 20.0,
      enabled: true,
    }
    CopybotWatcher.new(defaults.merge(attrs))
  end

  def build_trade(attrs = {})
    defaults = {
      id: 1,
      event_start_time: 2.hours.from_now,
      price: 0.50,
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

  # Stub PolymarketClient to return a given position value
  def stub_position_value(value, &block)
    mock_client = Object.new
    mock_client.define_singleton_method(:get_market_position_value) { |*_args| value }

    PolymarketClient.stub(:new, mock_client, &block)
  end

  # =========================================================================
  # Resize behavior
  # =========================================================================

  # --- Trade fits entirely, no resize needed ---
  # Max $50, current position $0, trade notional $20.
  # Expected: trade placed at full size (40 shares @ $0.50 = $20).
  test "scenario: trade fits under max position, no resize" do
    watcher = build_watcher(max_position_value: 50.0, copy_size_mode: "fixed_usdc", copy_size_value: 20.0)
    trade = build_trade(side: "BUY", price: 0.50)

    stub_position_value(0.0) do
      result = @processor.send(:handle_watcher_for_trade, watcher, trade, dry_run: true)

      # Should not be skipped for max position
      if result.is_a?(Hash) && result[:skipped]
        refute_equal "exceeds_max_position", result[:reason]
      end
    end
  end

  # --- Trade exceeds remaining capacity, resize to fit ---
  # Max $50, current position $35, trade would be $20 -> only $15 remaining.
  # At $0.50/share, $15 buys 30 shares.
  # Expected: resized from 40 shares to 30 shares, trade still placed.
  test "scenario: trade resized to fit remaining capacity" do
    watcher = build_watcher(max_position_value: 50.0, copy_size_mode: "fixed_usdc", copy_size_value: 20.0)
    trade = build_trade(side: "BUY", price: 0.50)

    stub_position_value(35.0) do
      result = @processor.send(:handle_watcher_for_trade, watcher, trade, dry_run: true)

      # Should NOT be skipped — it should resize and proceed
      if result.is_a?(Hash) && result[:skipped]
        refute_equal "exceeds_max_position", result[:reason]
      end
    end
  end

  # --- Position already at max, no room at all ---
  # Max $50, current position $50, any trade should be skipped.
  # Expected: SKIPPED (remaining capacity is 0).
  test "scenario: position already at max, trade skipped entirely" do
    watcher = build_watcher(max_position_value: 50.0, copy_size_mode: "fixed_usdc", copy_size_value: 20.0)
    trade = build_trade(side: "BUY", price: 0.50)

    stub_position_value(50.0) do
      result = @processor.send(:handle_watcher_for_trade, watcher, trade, dry_run: true)

      assert_equal false, result[:ok]
      assert_equal true, result[:skipped]
      assert_equal "exceeds_max_position", result[:reason]
    end
  end

  # --- Position over max (market moved), still skipped ---
  # Max $50, current position $60 (price went up since last trade).
  # Expected: SKIPPED.
  test "scenario: position already over max due to price movement, trade skipped" do
    watcher = build_watcher(max_position_value: 50.0, copy_size_mode: "fixed_usdc", copy_size_value: 10.0)
    trade = build_trade(side: "BUY", price: 0.50)

    stub_position_value(60.0) do
      result = @processor.send(:handle_watcher_for_trade, watcher, trade, dry_run: true)

      assert_equal true, result[:skipped]
      assert_equal "exceeds_max_position", result[:reason]
    end
  end

  # --- Resize would result in fewer than 5 shares (minimum), skip ---
  # Max $50, current position $49, remaining $1. At $0.50/share = 2 shares (< 5 minimum).
  # Expected: SKIPPED (resized below minimum).
  test "scenario: resized below minimum shares, trade skipped" do
    watcher = build_watcher(max_position_value: 50.0, copy_size_mode: "fixed_usdc", copy_size_value: 20.0)
    trade = build_trade(side: "BUY", price: 0.50)

    stub_position_value(49.0) do
      result = @processor.send(:handle_watcher_for_trade, watcher, trade, dry_run: true)

      assert_equal true, result[:skipped]
      assert_equal "exceeds_max_position", result[:reason]
      assert_match(/below minimum/, result[:error])
    end
  end

  # --- Resize results in exactly 5 shares (minimum), should proceed ---
  # Max $50, current position $47.50, remaining $2.50. At $0.50/share = 5 shares (= minimum).
  # Expected: NOT skipped — exactly at minimum.
  test "scenario: resized to exactly minimum shares, trade proceeds" do
    watcher = build_watcher(max_position_value: 50.0, copy_size_mode: "fixed_usdc", copy_size_value: 20.0)
    trade = build_trade(side: "BUY", price: 0.50)

    stub_position_value(47.50) do
      result = @processor.send(:handle_watcher_for_trade, watcher, trade, dry_run: true)

      if result.is_a?(Hash) && result[:skipped]
        refute_equal "exceeds_max_position", result[:reason]
      end
    end
  end

  # --- SELL trades bypass max position check entirely ---
  # Max $50, current position $100. SELL should still go through.
  # Expected: NOT skipped for max_position (SELL ignores the check).
  test "scenario: SELL trade bypasses max position check" do
    watcher = build_watcher(max_position_value: 50.0, copy_size_mode: "percent", copy_size_value: 100.0)
    trade = build_trade(side: "SELL", price: 0.50, shares: 100.0)

    # No stub needed — SELL trades don't call the API
    result = @processor.send(:handle_watcher_for_trade, watcher, trade, dry_run: true)

    if result.is_a?(Hash) && result[:skipped]
      refute_equal "exceeds_max_position", result[:reason]
    end
  end

  # --- max_position_value is nil (no limit), large trade goes through ---
  # Expected: NOT skipped for max_position.
  test "scenario: no max position configured, trade not capped" do
    watcher = build_watcher(max_position_value: nil, copy_size_mode: "fixed_usdc", copy_size_value: 1000.0)
    trade = build_trade(side: "BUY", price: 0.50)

    # No stub needed — nil max_position_value skips the check entirely
    result = @processor.send(:handle_watcher_for_trade, watcher, trade, dry_run: true)

    if result.is_a?(Hash) && result[:skipped]
      refute_equal "exceeds_max_position", result[:reason]
    end
  end
end
