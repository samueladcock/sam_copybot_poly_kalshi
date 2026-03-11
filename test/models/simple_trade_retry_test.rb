require "test_helper"
require "minitest/mock"

class SimpleTradeRetryTest < ActiveSupport::TestCase
  setup do
    @admin = AdminUser.create!(email: "st-retry-#{SecureRandom.hex(4)}@example.com", password: "password123456")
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
      max_slippage_cents_buy: 3,
      max_slippage_cents_sell: 3,
      order_execution_type: 'market',
      enabled: true,
    }
    CopybotWatcher.create!(defaults.merge(attrs))
  end

  def build_failed_fak_trade(watcher:, **attrs)
    defaults = {
      api_request_log: @api_log,
      transaction_hash: "0x#{SecureRandom.hex(32)}",
      clob_token_id: "token_123",
      condition_id: "cond_123",
      side: "BUY",
      price: 0.50,
      size: 40.0,
      amount_usdc: 20.0,
      game_start_time: 2.hours.from_now,
      neg_risk: false,
      expiration_epoch: nil,
      event_slug: "test-event",
      user_address: "0x" + "d" * 40,
      proxy_wallet: "0x" + "e" * 40,
      copybot_watcher: watcher,
      admin_user: @admin,
      order_type: 'market',
      status: :failed,
      error: "Order placement failed: no orders found to match with FAK order. FAK orders are partially filled or killed if no match is found.",
      retry_attempt: 0,
      parent_trade: nil,
    }
    trade = SimpleTrade.new(defaults.merge(attrs))
    trade.save!(validate: false)
    trade
  end

  # =========================================================================
  # retry_eligible? tests
  # =========================================================================

  test "retry_eligible? returns true for FAK no-match failure with retry configured" do
    watcher = build_watcher(market_order_retry_interval_seconds: 10, market_order_max_retry_attempts: 3)
    trade = build_failed_fak_trade(watcher: watcher)

    assert trade.retry_eligible?
  end

  test "retry_eligible? returns false for limit orders" do
    watcher = build_watcher(order_execution_type: 'limit')
    # Can't set retry config on limit watcher via validations, so set directly
    watcher.update_columns(market_order_retry_interval_seconds: 10, market_order_max_retry_attempts: 3)
    trade = build_failed_fak_trade(watcher: watcher, order_type: 'limit')

    refute trade.retry_eligible?
  end

  test "retry_eligible? returns false for non-FAK errors" do
    watcher = build_watcher(market_order_retry_interval_seconds: 10, market_order_max_retry_attempts: 3)
    trade = build_failed_fak_trade(watcher: watcher, error: "Insufficient balance")

    refute trade.retry_eligible?
  end

  test "retry_eligible? returns false when retry not configured on watcher" do
    watcher = build_watcher # no retry config
    trade = build_failed_fak_trade(watcher: watcher)

    refute trade.retry_eligible?
  end

  test "retry_eligible? returns false when max attempts exhausted" do
    watcher = build_watcher(market_order_retry_interval_seconds: 10, market_order_max_retry_attempts: 3)
    trade = build_failed_fak_trade(watcher: watcher, retry_attempt: 3)

    refute trade.retry_eligible?
  end

  test "retry_eligible? returns false when event is live" do
    watcher = build_watcher(market_order_retry_interval_seconds: 10, market_order_max_retry_attempts: 3)
    trade = build_failed_fak_trade(watcher: watcher, game_start_time: 30.minutes.ago)

    refute trade.retry_eligible?
  end

  test "retry_eligible? returns true when event start time is nil" do
    watcher = build_watcher(market_order_retry_interval_seconds: 10, market_order_max_retry_attempts: 3)
    trade = build_failed_fak_trade(watcher: watcher, game_start_time: nil)

    assert trade.retry_eligible?
  end

  test "retry_eligible? returns true when event is in the future" do
    watcher = build_watcher(market_order_retry_interval_seconds: 10, market_order_max_retry_attempts: 3)
    trade = build_failed_fak_trade(watcher: watcher, game_start_time: 1.hour.from_now)

    assert trade.retry_eligible?
  end

  test "retry_eligible? returns false for filled trades" do
    watcher = build_watcher(market_order_retry_interval_seconds: 10, market_order_max_retry_attempts: 3)
    trade = build_failed_fak_trade(watcher: watcher)
    trade.update_columns(status: SimpleTrade.statuses[:filled])

    refute trade.reload.retry_eligible?
  end

  test "retry_eligible? returns false for skipped trades" do
    watcher = build_watcher(market_order_retry_interval_seconds: 10, market_order_max_retry_attempts: 3)
    trade = build_failed_fak_trade(watcher: watcher)
    trade.update_columns(status: SimpleTrade.statuses[:skipped])

    refute trade.reload.retry_eligible?
  end

  test "retry_eligible? returns false when remaining size below minimum" do
    watcher = build_watcher(market_order_retry_interval_seconds: 10, market_order_max_retry_attempts: 3)
    trade = build_failed_fak_trade(watcher: watcher, size: 2.0, filled_size: 1.5)

    refute trade.retry_eligible?
  end

  test "retry_eligible? returns false without copybot_watcher" do
    watcher = build_watcher(market_order_retry_interval_seconds: 10, market_order_max_retry_attempts: 3)
    trade = build_failed_fak_trade(watcher: watcher)
    trade.update_columns(copybot_watcher_id: nil)

    refute trade.reload.retry_eligible?
  end

  # =========================================================================
  # simulated_retry? tests
  # =========================================================================

  test "simulated_retry? returns true when error contains SIMULATED marker" do
    trade = SimpleTrade.new(error: "#{SimpleTrade::SIMULATED_RETRY_MARKER} some error")
    assert trade.simulated_retry?
  end

  test "simulated_retry? returns false for regular errors" do
    trade = SimpleTrade.new(error: "Order placement failed: no orders found to match with FAK order.")
    refute trade.simulated_retry?
  end

  test "simulated_retry? returns false for nil error" do
    trade = SimpleTrade.new(error: nil)
    refute trade.simulated_retry?
  end

  # =========================================================================
  # root_trade tests
  # =========================================================================

  test "root_trade returns self when no parent" do
    watcher = build_watcher
    trade = build_failed_fak_trade(watcher: watcher)

    assert_equal trade, trade.root_trade
  end

  test "root_trade returns parent when parent exists" do
    watcher = build_watcher
    parent = build_failed_fak_trade(watcher: watcher)
    child = build_failed_fak_trade(watcher: watcher, parent_trade: parent, retry_attempt: 1)

    assert_equal parent, child.root_trade
  end

  # =========================================================================
  # enqueue_retry_if_needed callback tests
  # =========================================================================

  test "enqueue_retry_if_needed schedules retry job when trade becomes failed with FAK error" do
    watcher = build_watcher(market_order_retry_interval_seconds: 15, market_order_max_retry_attempts: 3)

    # Create a trade in pending state first (skip place_bet! callback)
    trade = SimpleTrade.new(
      api_request_log: @api_log,
      transaction_hash: "0x#{SecureRandom.hex(32)}",
      clob_token_id: "token_123",
      condition_id: "cond_123",
      side: "BUY",
      price: 0.50,
      size: 40.0,
      amount_usdc: 20.0,
      game_start_time: 2.hours.from_now,
      neg_risk: false,
      expiration_epoch: nil,
      copybot_watcher: watcher,
      admin_user: @admin,
      order_type: 'market',
      status: :open,
      retry_attempt: 0,
    )
    trade.save!(validate: false)

    retry_enqueued = false
    SimpleTradeRetryJob.stub(:set, ->(**_opts) {
      obj = Object.new
      obj.define_singleton_method(:perform_later) { |*_| retry_enqueued = true }
      obj
    }) do
      trade.update!(
        status: :failed,
        error: "Order placement failed: no orders found to match with FAK order. FAK orders are partially filled or killed if no match is found."
      )
    end

    assert retry_enqueued, "SimpleTradeRetryJob should be enqueued when trade fails with FAK error"
  end

  test "enqueue_retry_if_needed does NOT schedule retry for non-FAK errors" do
    watcher = build_watcher(market_order_retry_interval_seconds: 15, market_order_max_retry_attempts: 3)

    trade = SimpleTrade.new(
      api_request_log: @api_log,
      transaction_hash: "0x#{SecureRandom.hex(32)}",
      clob_token_id: "token_123",
      condition_id: "cond_123",
      side: "BUY",
      price: 0.50,
      size: 40.0,
      amount_usdc: 20.0,
      game_start_time: 2.hours.from_now,
      neg_risk: false,
      expiration_epoch: nil,
      copybot_watcher: watcher,
      admin_user: @admin,
      order_type: 'market',
      status: :open,
      retry_attempt: 0,
    )
    trade.save!(validate: false)

    retry_enqueued = false
    SimpleTradeRetryJob.stub(:set, ->(**_opts) {
      obj = Object.new
      obj.define_singleton_method(:perform_later) { |*_| retry_enqueued = true }
      obj
    }) do
      trade.update!(status: :failed, error: "Insufficient USDC balance")
    end

    refute retry_enqueued, "SimpleTradeRetryJob should NOT be enqueued for non-FAK errors"
  end

  # =========================================================================
  # SimpleTradeRetryJob tests
  # =========================================================================

  test "retry job creates a new trade with incremented attempt and parent link" do
    watcher = build_watcher(market_order_retry_interval_seconds: 5, market_order_max_retry_attempts: 3)
    original = build_failed_fak_trade(watcher: watcher)

    # Stub place_bet! and poll job on the new trade that will be created
    mock_clob = Object.new
    mock_clob.define_singleton_method(:place_bet_simple) { |**_| { "status" => "live", "orderID" => "order_retry_1" } }
    mock_clob.define_singleton_method(:last_order_payload) { nil }

    PolymarketClobClient.stub(:new, mock_clob) do
      SimpleTradeOrderPollJob.stub(:perform_later, nil) do
        SimpleTradeRetryJob.perform_now(original.id)
      end
    end

    retry_trade = SimpleTrade.where(parent_trade_id: original.id).first
    assert retry_trade.present?, "Retry trade should be created"
    assert_equal 1, retry_trade.retry_attempt
    assert_equal original.id, retry_trade.parent_trade_id
    assert_equal original.clob_token_id, retry_trade.clob_token_id
    assert_equal original.side, retry_trade.side
    assert_equal original.price, retry_trade.price
    assert_equal 'market', retry_trade.order_type
  end

  test "retry job reduces size by filled amount for partial fills" do
    watcher = build_watcher(market_order_retry_interval_seconds: 5, market_order_max_retry_attempts: 3)
    original = build_failed_fak_trade(watcher: watcher, size: 40.0, filled_size: 15.0)

    mock_clob = Object.new
    mock_clob.define_singleton_method(:place_bet_simple) { |**_| { "status" => "live", "orderID" => "order_retry_2" } }
    mock_clob.define_singleton_method(:last_order_payload) { nil }

    PolymarketClobClient.stub(:new, mock_clob) do
      SimpleTradeOrderPollJob.stub(:perform_later, nil) do
        SimpleTradeRetryJob.perform_now(original.id)
      end
    end

    retry_trade = SimpleTrade.where(parent_trade_id: original.id).first
    assert retry_trade.present?
    assert_equal 25.0, retry_trade.size.to_f
  end

  test "retry job does nothing when trade is no longer eligible" do
    watcher = build_watcher(market_order_retry_interval_seconds: 5, market_order_max_retry_attempts: 3)
    original = build_failed_fak_trade(watcher: watcher, retry_attempt: 3) # exhausted

    before_count = SimpleTrade.count
    SimpleTradeRetryJob.perform_now(original.id)
    assert_equal before_count, SimpleTrade.count, "No new trade should be created"
  end

  test "retry job does nothing when remaining size below minimum" do
    watcher = build_watcher(market_order_retry_interval_seconds: 5, market_order_max_retry_attempts: 3)
    original = build_failed_fak_trade(watcher: watcher, size: 2.0, filled_size: 1.5)

    before_count = SimpleTrade.count
    SimpleTradeRetryJob.perform_now(original.id)
    assert_equal before_count, SimpleTrade.count
  end

  test "retry job does nothing for missing trade" do
    before_count = SimpleTrade.count
    SimpleTradeRetryJob.perform_now(-1)
    assert_equal before_count, SimpleTrade.count
  end

  # =========================================================================
  # Simulated retry chain tests
  # =========================================================================

  test "simulated retry creates fake failed trade instead of placing real order" do
    watcher = build_watcher(market_order_retry_interval_seconds: 1, market_order_max_retry_attempts: 3)
    original = build_failed_fak_trade(
      watcher: watcher,
      error: "#{SimpleTrade::SIMULATED_RETRY_MARKER} Order placement failed: no orders found to match with FAK order. FAK orders are partially filled or killed if no match is found."
    )

    # Stub the retry job enqueue so the chain doesn't keep going
    SimpleTradeRetryJob.stub(:set, ->(**_opts) {
      obj = Object.new
      obj.define_singleton_method(:perform_later) { |*_| nil }
      obj
    }) do
      SimpleTradeRetryJob.perform_now(original.id)
    end

    retry_trade = SimpleTrade.where(parent_trade_id: original.id).first
    assert retry_trade.present?, "Simulated retry trade should be created"
    assert_equal 1, retry_trade.retry_attempt
    assert retry_trade.failed?, "Simulated retry should be in failed state"
    assert retry_trade.simulated_retry?, "Simulated retry should have SIMULATED marker"
    assert retry_trade.error.downcase.include?(SimpleTrade::FAK_NO_MATCH_ERROR), "Should still contain the FAK error for retry_eligible? matching"
  end

  test "simulated retry chain stops at max attempts" do
    watcher = build_watcher(market_order_retry_interval_seconds: 1, market_order_max_retry_attempts: 3)
    original = build_failed_fak_trade(
      watcher: watcher,
      error: "#{SimpleTrade::SIMULATED_RETRY_MARKER} Order placement failed: no orders found to match with FAK order. FAK orders are partially filled or killed if no match is found."
    )

    # Run the full chain synchronously (stub set to execute immediately)
    SimpleTradeRetryJob.stub(:set, ->(**_opts) {
      obj = Object.new
      obj.define_singleton_method(:perform_later) { |id| SimpleTradeRetryJob.perform_now(id) }
      obj
    }) do
      SimpleTradeRetryJob.perform_now(original.id)
    end

    # Should have original + 3 retries = 4 total trades for this chain
    chain = SimpleTrade.where(parent_trade_id: original.id).order(:retry_attempt)
    assert_equal 3, chain.count, "Should have exactly 3 retry trades (max_attempts=3)"
    assert_equal [1, 2, 3], chain.pluck(:retry_attempt)
    assert chain.all?(&:failed?), "All simulated retries should be failed"
    assert chain.all?(&:simulated_retry?), "All simulated retries should have SIMULATED marker"
  end

  test "simulated retry chain does not exceed max attempts" do
    watcher = build_watcher(market_order_retry_interval_seconds: 1, market_order_max_retry_attempts: 2)
    original = build_failed_fak_trade(
      watcher: watcher,
      error: "#{SimpleTrade::SIMULATED_RETRY_MARKER} Order placement failed: no orders found to match with FAK order. FAK orders are partially filled or killed if no match is found."
    )

    SimpleTradeRetryJob.stub(:set, ->(**_opts) {
      obj = Object.new
      obj.define_singleton_method(:perform_later) { |id| SimpleTradeRetryJob.perform_now(id) }
      obj
    }) do
      SimpleTradeRetryJob.perform_now(original.id)
    end

    chain = SimpleTrade.where(parent_trade_id: original.id).order(:retry_attempt)
    assert_equal 2, chain.count, "Should have exactly 2 retry trades (max_attempts=2)"
    assert_equal [1, 2], chain.pluck(:retry_attempt)
  end

  # =========================================================================
  # CopybotWatcher retry validation tests
  # =========================================================================

  test "watcher validates retry fields must be set together" do
    watcher = build_watcher
    watcher.market_order_retry_interval_seconds = 10
    watcher.market_order_max_retry_attempts = nil

    refute watcher.valid?
    assert watcher.errors[:base].any? { |e| e.include?("both") }
  end

  test "watcher validates retry only for market execution type" do
    watcher = CopybotWatcher.new(
      polymarket_account: @account,
      source_wallet_address: "0x" + "f" * 40,
      copy_size_mode: "fixed_usdc",
      copy_size_value: 20.0,
      order_execution_type: 'limit',
      market_order_retry_interval_seconds: 10,
      market_order_max_retry_attempts: 3,
    )

    refute watcher.valid?
    assert watcher.errors[:order_execution_type].any? { |e| e.include?("market") }
  end

  test "watcher validates retry interval must be >= 1" do
    watcher = build_watcher
    watcher.market_order_retry_interval_seconds = 0
    watcher.market_order_max_retry_attempts = 3

    refute watcher.valid?
    assert watcher.errors[:market_order_retry_interval_seconds].any?
  end

  test "watcher validates max attempts must be >= 1" do
    watcher = build_watcher
    watcher.market_order_retry_interval_seconds = 10
    watcher.market_order_max_retry_attempts = 0

    refute watcher.valid?
    assert watcher.errors[:market_order_max_retry_attempts].any?
  end

  test "watcher allows nil retry fields (retry disabled)" do
    watcher = build_watcher
    watcher.market_order_retry_interval_seconds = nil
    watcher.market_order_max_retry_attempts = nil

    assert watcher.valid?
  end

  test "watcher allows valid retry config for market execution type" do
    watcher = build_watcher(
      market_order_retry_interval_seconds: 30,
      market_order_max_retry_attempts: 5,
    )

    assert watcher.valid?
  end
end
