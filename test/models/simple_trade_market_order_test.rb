require "test_helper"
require "minitest/mock"

class SimpleTradeMarketOrderTest < ActiveSupport::TestCase
  setup do
    @admin = AdminUser.create!(email: "st-market-#{SecureRandom.hex(4)}@example.com", password: "password123456")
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
      order_execution_type: 'limit',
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

  # Stub PolymarketClobClient to prevent real API calls from place_bet!
  def stub_clob_client(capture_args: nil, &block)
    mock_clob = Object.new
    mock_clob.define_singleton_method(:place_bet_simple) do |**args|
      capture_args&.call(args)
      { "status" => "live", "orderID" => "order_#{SecureRandom.hex(8)}" }
    end
    PolymarketClobClient.stub(:new, mock_clob) do
      SimpleTradeOrderPollJob.stub(:perform_later, nil, &block)
    end
  end

  # Helper: call create_from_trade_and_market_data with stubs
  def create_simple_trade(watcher:, td: trade_data, md: market_data, capture_args: nil)
    result = nil
    stub_clob_client(capture_args: capture_args) do
      result = SimpleTrade.create_from_trade_and_market_data(
        api_request_log: @api_log,
        trade_data: td,
        market_data: md,
        copybot_watcher: watcher,
        admin_user: @admin
      )
    end
    result
  end

  # =========================================================================
  # Watcher-driven order execution type tests
  # =========================================================================

  test "market watcher creates market order SimpleTrade with nil expiration" do
    watcher = build_watcher(order_execution_type: 'market')
    td = trade_data

    result = create_simple_trade(watcher: watcher, td: td)

    assert result.present?, "SimpleTrade should be created"
    assert_nil result.expiration_epoch, "expiration_epoch should be nil for market order"
    assert result.market_order_execution?, "market_order_execution? should return true"
    assert_equal 'market', result.order_type
  end

  test "limit watcher creates limit order SimpleTrade with expiration" do
    watcher = build_watcher(order_execution_type: 'limit')
    td = trade_data

    result = create_simple_trade(watcher: watcher, td: td)

    assert result.present?, "SimpleTrade should be created"
    assert result.expiration_epoch.present?, "expiration_epoch should be set for limit order"
    refute result.market_order_execution?, "market_order_execution? should return false"
    assert_equal 'limit', result.order_type
  end

  test "default watcher (no explicit order_execution_type) creates limit order" do
    watcher = build_watcher # defaults to 'limit'
    td = trade_data

    result = create_simple_trade(watcher: watcher, td: td)

    assert result.present?, "SimpleTrade should be created"
    refute result.market_order_execution?, "default should be limit, not market"
    assert_equal 'limit', result.order_type
  end

  # =========================================================================
  # FAK passthrough tests
  # =========================================================================

  test "market watcher place_bet! passes order_type FAK to CLOB client" do
    watcher = build_watcher(order_execution_type: 'market')
    td = trade_data

    captured = nil
    result = create_simple_trade(watcher: watcher, td: td, capture_args: ->(args) { captured = args })

    assert captured.present?, "place_bet_simple should have been called"
    assert_equal 'FAK', captured[:order_type], "order_type should be 'FAK' for market watcher"
    assert_nil captured[:expiration_epoch], "expiration_epoch should be nil for market orders"
  end

  test "limit watcher place_bet! passes nil order_type to CLOB client" do
    watcher = build_watcher(order_execution_type: 'limit')
    td = trade_data

    captured = nil
    result = create_simple_trade(watcher: watcher, td: td, capture_args: ->(args) { captured = args })

    assert captured.present?, "place_bet_simple should have been called"
    assert_nil captured[:order_type], "order_type should be nil for limit watcher (CLOB client falls back to GTD/GTC)"
    assert captured[:expiration_epoch].present?, "expiration_epoch should be set for limit orders"
  end

  # =========================================================================
  # Slippage tests — applied identically for both market and limit
  # =========================================================================

  test "slippage applied for market watcher BUY trade" do
    watcher = build_watcher(order_execution_type: 'market', max_slippage_cents_buy: 3)
    td = trade_data(price: 0.50)

    result = create_simple_trade(watcher: watcher, td: td)

    assert result.present?
    assert_equal 0.53, result.price.to_f.round(2), "Price should include +3 cents slippage for market BUY"
  end

  test "slippage applied for limit watcher BUY trade" do
    watcher = build_watcher(order_execution_type: 'limit', max_slippage_cents_buy: 3)
    td = trade_data(price: 0.50)

    result = create_simple_trade(watcher: watcher, td: td)

    assert result.present?
    assert_equal 0.53, result.price.to_f.round(2), "Price should include +3 cents slippage for limit BUY"
  end

  test "slippage applied for market watcher SELL trade" do
    watcher = build_watcher(order_execution_type: 'market', max_slippage_cents_sell: 3)
    td = trade_data(side: "SELL", price: 0.50)

    result = create_simple_trade(watcher: watcher, td: td)

    assert result.present?
    assert_equal 0.47, result.price.to_f.round(2), "Price should include -3 cents slippage for market SELL"
  end

  test "slippage applied for limit watcher SELL trade" do
    watcher = build_watcher(order_execution_type: 'limit', max_slippage_cents_sell: 3)
    td = trade_data(side: "SELL", price: 0.50)

    result = create_simple_trade(watcher: watcher, td: td)

    assert result.present?
    assert_equal 0.47, result.price.to_f.round(2), "Price should include -3 cents slippage for limit SELL"
  end

  # =========================================================================
  # Polling tests
  # =========================================================================

  test "market order place_bet! enqueues SimpleTradeOrderPollJob" do
    watcher = build_watcher(order_execution_type: 'market')
    td = trade_data

    poll_enqueued = false

    mock_clob = Object.new
    mock_clob.define_singleton_method(:place_bet_simple) do |**_args|
      { "status" => "live", "orderID" => "order_123" }
    end

    PolymarketClobClient.stub(:new, mock_clob) do
      SimpleTradeOrderPollJob.stub(:perform_later, ->(*_) { poll_enqueued = true }) do
        SimpleTrade.create_from_trade_and_market_data(
          api_request_log: @api_log,
          trade_data: td,
          market_data: market_data,
          copybot_watcher: watcher,
          admin_user: @admin
        )
      end
    end

    assert poll_enqueued, "SimpleTradeOrderPollJob should be enqueued for market order trades"
  end

  test "limit order place_bet! enqueues SimpleTradeOrderPollJob" do
    watcher = build_watcher(order_execution_type: 'limit')
    td = trade_data

    poll_enqueued = false

    mock_clob = Object.new
    mock_clob.define_singleton_method(:place_bet_simple) do |**_args|
      { "status" => "live", "orderID" => "order_123" }
    end

    PolymarketClobClient.stub(:new, mock_clob) do
      SimpleTradeOrderPollJob.stub(:perform_later, ->(*_) { poll_enqueued = true }) do
        SimpleTrade.create_from_trade_and_market_data(
          api_request_log: @api_log,
          trade_data: td,
          market_data: market_data,
          copybot_watcher: watcher,
          admin_user: @admin
        )
      end
    end

    assert poll_enqueued, "SimpleTradeOrderPollJob should be enqueued for limit order trades"
  end

  # =========================================================================
  # Backward compatibility tests
  # =========================================================================

  test "existing trades without order_type continue to work as limit orders" do
    watcher = build_watcher

    # Create a SimpleTrade directly (simulating pre-migration data) with no order_type
    trade = nil
    stub_clob_client do
      trade = SimpleTrade.create!(
        api_request_log: @api_log,
        transaction_hash: "0x#{SecureRandom.hex(32)}",
        clob_token_id: "token_123",
        side: "BUY",
        price: 0.50,
        size: 40.0,
        amount_usdc: 20.0,
        neg_risk: false,
        expiration_epoch: (Time.current + 90.seconds).to_i,
        copybot_watcher: watcher,
        admin_user: @admin,
        status: :pending
        # order_type deliberately not set
      )
    end

    assert trade.present?
    refute trade.market_order_execution?, "market_order_execution? should be false for trades without order_type"
  end

  test "nil order_type is not market (backward compat)" do
    trade = SimpleTrade.new(order_type: nil)
    refute trade.market_order_execution?, "nil order_type should not be treated as market"
  end

  # =========================================================================
  # order_type enum unit tests
  # =========================================================================

  test "market_order_execution? returns false for limit order_type" do
    trade = SimpleTrade.new(order_type: :limit)
    refute trade.market_order_execution?
  end

  test "market_order_execution? returns false for nil order_type" do
    trade = SimpleTrade.new(order_type: nil)
    refute trade.market_order_execution?
  end

  test "market_order_execution? returns true for market order_type" do
    trade = SimpleTrade.new(order_type: :market)
    assert trade.market_order_execution?
  end

  # =========================================================================
  # CopybotWatcher order_execution_type enum tests
  # =========================================================================

  test "watcher order_execution_type defaults to limit" do
    watcher = build_watcher
    assert watcher.order_execution_limit?, "Default order_execution_type should be 'limit'"
    refute watcher.order_execution_market?
  end

  test "watcher order_execution_type can be set to market" do
    watcher = build_watcher(order_execution_type: 'market')
    assert watcher.order_execution_market?, "order_execution_type should be 'market'"
    refute watcher.order_execution_limit?
  end
end
