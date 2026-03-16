ActiveAdmin.register SimpleTrade do
  menu label: -> { inline_svg_tag('heroicons/currency-dollar-outline.svg', class: 'w-4 h-4 mr-1') + 'Copy Orders' }

  # actions :all, except: [:new, :create, :destroy]

  preserve_default_filters!
  remove_filter :raw_data

  batch_action :sync_order_ids, confirm: "Attempt to sync order_ids for selected orders?" do |ids|
    synced = 0
    failed = 0
    skipped = 0

    SimpleTrade.where(id: ids).find_each do |trade|
      if trade.terminal?
        skipped += 1
        next
      elsif trade.order_id.present?
        skipped += 1
        next
      elsif !trade.copybot_watcher
        failed += 1
        next
      end

      if trade.sync_order_id_from_api
        synced += 1
      else
        failed += 1
      end
    end

    message = "Synced: #{synced}, Failed: #{failed}, Skipped: #{skipped}"
    redirect_to collection_path, notice: message
  end

  scope :all, default: true
  scope :pending
  scope :open
  scope :partially_filled
  scope :filled
  scope :expired
  scope :failed
  scope :skipped

  filter :status, as: :select, collection: SimpleTrade.statuses
  filter :side, as: :select, collection: ['BUY', 'SELL']
  filter :order_type, as: :select, collection: SimpleTrade.order_types
  filter :copybot_watcher,
         as: :select,
         collection: -> {
           scope = CopybotWatcher.joins(:polymarket_account)
           scope = if current_admin_user.superadmin?
                     scope.all
                   else
                     scope.where(polymarket_accounts: { admin_user_id: current_admin_user.id })
                   end
           scope.order(:id).map { |w| ["Watcher ##{w.id} (#{w.source_wallet_address.first(6)}...#{w.source_wallet_address.last(4)})", w.id] }
         }
  filter :admin_user,
         label: 'Admin User',
         collection: -> { AdminUser.order(:email).pluck(:email, :id) },
         if: proc { current_admin_user.superadmin? }
  filter :transaction_hash
  filter :price
  filter :size
  filter :expiration_epoch
  filter :created_at

  index do
    selectable_column
    id_column
    column :status do |trade|
      status_tag trade.status, class: case trade.status
        when 'open' then 'warning'
        when 'partially_filled' then 'orange'
        when 'filled' then 'ok'
        when 'expired' then 'default'
        when 'failed' then 'error'
        when 'skipped' then 'warning'
        else ''
      end
    end
    column :platform do |trade|
      if trade.copybot_watcher&.execution_platform
        label = trade.copybot_watcher.execution_platform
        css = trade.copybot_watcher.platform_kalshi? ? 'warning' : 'ok'
        status_tag label, class: css
      else
        '-'
      end
    end
    column :order_type do |trade|
      if trade.order_type.present?
        trade.order_type == 'market' ? status_tag('MARKET', class: 'warning') : status_tag('LIMIT', class: 'ok')
      else
        '-'
      end
    end
    column :side do |trade|
      css = trade.side == 'BUY' ? 'yes' : 'error'
      status_tag trade.side, class: css
    end
    column :price do |trade|
      number_to_currency(trade.price)
    end
    column :size
    column :filled_size do |trade|
      if trade.filled_size && trade.filled_size > 0
        number_with_precision(trade.filled_size, precision: 2)
      else
        '-'
      end
    end
    column 'Intended $', :intended_value do |trade|
      # What the order tried to transact (size * price)
      if trade.size && trade.price
        number_to_currency(trade.size * trade.price)
      else
        '-'
      end
    end
    column 'Filled $', :filled_value do |trade|
      if trade.filled_size && trade.filled_size > 0
        if trade.copybot_watcher&.platform_kalshi? && trade.amount_usdc && trade.amount_usdc > 0
          # Kalshi: use actual fill cost from API response (taker/maker_fill_cost_dollars)
          number_to_currency(trade.amount_usdc)
        elsif trade.order_type == 'market'
          number_to_currency(trade.size * trade.price)
        elsif trade.price
          number_to_currency(trade.filled_size * trade.price)
        else
          '-'
        end
      else
        '-'
      end
    end
    column 'Funder', :funder_address do |trade|
      if trade.copybot_watcher&.polymarket_account&.funder_address
        addr = trade.copybot_watcher.polymarket_account.funder_address
        link_to addr.first(6) + '...' + addr.last(4), "https://polymarket.com/profile/#{addr}", target: '_blank'
      end
    end
    column 'Watchlist', :source_wallet_address do |trade|
      if trade.copybot_watcher&.source_wallet_address
        addr = trade.copybot_watcher.source_wallet_address
        link_to addr.first(6) + '...' + addr.last(4), "https://polymarket.com/profile/#{addr}", target: '_blank'
      end
    end
    column :market do |trade|
      next unless trade.event_slug.present?

      content_tag(:div, style: 'min-width: 420px;') do
        iframe = tag.iframe(
          '',
          title: 'polymarket-market-iframe',
          src: "https://embed.polymarket.com/market.html?market=#{trade.event_slug}&features=volume&theme=dark&creator=jenjun",
          width: 420,
          height: 200,
          frameborder: 0,
          style: 'border: none; border-radius: 8px;'
        )
        iframe
      end
    end
    column :transaction_hash do |trade|
      if trade.transaction_hash.present?
        link_to trade.transaction_hash.first(10) + '...', trade.transaction_hash
      end
    end
    column :expiration_epoch do |trade|
      if trade.expiration_epoch
        Time.at(trade.expiration_epoch).utc
      end
    end
    column :error
    column :last_checked_at do |trade|
      if trade.last_checked_at
        time_ago_in_words(trade.last_checked_at) + ' ago'
      else
        '-'
      end
    end
    column :retry_attempt do |trade|
      trade.retry_attempt > 0 ? trade.retry_attempt : '-'
    end
    column :parent_trade do |trade|
      link_to "##{trade.parent_trade_id}", admin_simple_trade_path(trade.parent_trade) if trade.parent_trade_id
    end
    column :created_at do |trade|
      span title: trade.created_at.strftime("%b %d, %Y %H:%M:%S %Z") do
        text_node time_ago_in_words(trade.created_at) + " ago"
      end
    end
    actions
  end

  show do
    if !resource.order_id.present? && !resource.terminal? && resource.copybot_watcher
      panel 'Missing Order ID', style: 'background-color: #fffbea; border: 1px solid #ffd666;' do
        para 'This order does not have an order_id, which is needed for status tracking.'
        para 'Click "Sync Order ID" above to attempt to match this order with one from the CLOB API.'
        para 'The system will match by: token_id, side, price (±5¢), size (±10%), and timestamp (±5min).'
      end
    end

    attributes_table do
      row :id
      row :status do |trade|
        status_tag trade.status
      end
      row :side
      row :price do |trade|
        number_to_currency(trade.price)
      end
      row :size
      row :order_id
      row :filled_size do |trade|
        number_with_precision(trade.filled_size, precision: 6) if trade.filled_size
      end
      row 'Intended Value' do |trade|
        # What the order tried to transact (size * price)
        if trade.size && trade.price
          number_to_currency(trade.size * trade.price)
        end
      end
      row 'Filled Value' do |trade|
        if trade.filled_size && trade.filled_size > 0
          if trade.copybot_watcher&.platform_kalshi? && trade.amount_usdc && trade.amount_usdc > 0
            number_to_currency(trade.amount_usdc)
          elsif trade.order_type == 'market'
            number_to_currency(trade.size * trade.price)
          elsif trade.price
            number_to_currency(trade.filled_size * trade.price)
          else
            '-'
          end
        else
          '-'
        end
      end
      row :expiration_epoch do |trade|
        trade.expiration_epoch ? Time.at(trade.expiration_epoch).utc : nil
      end
      row :game_start_time
      row "Execution Platform" do |trade|
        platform = trade.copybot_watcher&.execution_platform || "polymarket"
        status_tag platform, class: platform == "kalshi" ? "warning" : "ok"
      end
      row :copybot_watcher
      row :admin_user
      row 'Funder Address' do |trade|
        if trade.copybot_watcher&.polymarket_account&.funder_address
          addr = trade.copybot_watcher.polymarket_account.funder_address
          link_to addr, "https://polymarket.com/profile/#{addr}", target: '_blank'
        end
      end
      row 'Watchlist Wallet' do |trade|
        if trade.copybot_watcher&.source_wallet_address
          addr = trade.copybot_watcher.source_wallet_address
          link_to addr, "https://polymarket.com/profile/#{addr}", target: '_blank'
        end
      end
      row :api_request_log do |trade|
        link_to "ApiRequestLog ##{trade.api_request_log_id}", admin_api_request_log_path(trade.api_request_log) if trade.api_request_log
      end
      row :transaction_hash
      row :clob_token_id
      row :user_address
      row :proxy_wallet
      row :error
      row :retry_attempt do |trade|
        if trade.retry_attempt > 0
          "Attempt #{trade.retry_attempt}" + (trade.parent_trade ? " (original: ##{trade.parent_trade.id})" : "")
        else
          trade.retry_trades.any? ? "Original (#{trade.retry_trades.count} retries)" : "0"
        end
      end
      row :parent_trade do |trade|
        link_to "SimpleTrade ##{trade.parent_trade.id}", admin_simple_trade_path(trade.parent_trade) if trade.parent_trade
      end
      row :last_checked_at
      row :created_at
      row :updated_at
    end

    if resource.retry_trades.any?
      panel "Retry Trades" do
        table_for resource.retry_trades.order(:retry_attempt) do
          column(:id) { |t| link_to "##{t.id}", admin_simple_trade_path(t) }
          column :retry_attempt
          column(:status) { |t| status_tag t.status }
          column(:size) { |t| number_with_precision(t.size, precision: 2) }
          column(:filled_size) { |t| t.filled_size&.positive? ? number_with_precision(t.filled_size, precision: 2) : '-' }
          column(:error) { |t| t.error&.truncate(80) }
          column(:created_at) { |t| time_ago_in_words(t.created_at) + " ago" }
        end
      end
    end

    panel "Order Payload (Submitted to #{resource.copybot_watcher&.platform_kalshi? ? 'Kalshi' : 'Polymarket'})" do
      if resource.order_payload
        pre JSON.pretty_generate(resource.order_payload)
      else
        para 'No order payload recorded', style: 'color: #999;'
      end
    end

    panel 'Last API Response' do
      if resource.last_response
        pre JSON.pretty_generate(resource.last_response)
      else
        para 'No API response recorded', style: 'color: #999;'
      end
    end
  end

  member_action :retry_place_bet, method: :post do
    begin
      resource.update!(status: :pending, error: nil)
      resource.place_bet!
      redirect_to admin_simple_trade_path(resource), notice: "Bet re-submitted successfully."
    rescue => e
      redirect_to admin_simple_trade_path(resource), alert: "Failed to place bet: #{e.message}"
    end
  end

  action_item :retry, only: :show, if: proc { resource.failed? || resource.skipped? } do
    link_to "Retry Bet", retry_place_bet_admin_simple_trade_path(resource), method: :post, data: { confirm: "Re-submit bet for this trade?" }
  end

  if Rails.env.development?
    # Simulate a FAK no-match failure to test the retry chain.
    # Clones this trade as a new SimpleTrade with the FAK error, which triggers
    # the retry job if the watcher has retry configured.
    member_action :test_retry, method: :post do
      trade = resource
      watcher = trade.copybot_watcher

      unless watcher
        redirect_to admin_simple_trade_path(trade), alert: "No copybot_watcher on this trade"
        return
      end

      unless watcher.market_order_max_retry_attempts.to_i > 0 && watcher.market_order_retry_interval_seconds.to_i > 0
        redirect_to admin_simple_trade_path(trade), alert: "Watcher has no retry config set (need both interval and max attempts)"
        return
      end

      # Create a clone that simulates the FAK no-match failure (marked so retry job
      # keeps simulating failures instead of placing real orders)
      fake_error = "#{SimpleTrade::SIMULATED_RETRY_MARKER} Order placement failed: no orders found to match with FAK order. FAK orders are partially filled or killed if no match is found."
      simulated = SimpleTrade.new(
        api_request_log: trade.api_request_log,
        transaction_hash: trade.transaction_hash,
        clob_token_id: trade.clob_token_id,
        condition_id: trade.condition_id,
        side: trade.side,
        price: trade.price,
        size: trade.size,
        amount_usdc: trade.amount_usdc,
        game_start_time: trade.game_start_time,
        neg_risk: trade.neg_risk,
        expiration_epoch: nil,
        event_slug: trade.event_slug,
        user_address: trade.user_address,
        proxy_wallet: trade.proxy_wallet,
        copybot_watcher: watcher,
        admin_user: trade.admin_user,
        order_type: 'market',
        status: :failed,
        error: fake_error,
        retry_attempt: 0,
        parent_trade: nil
      )

      # Skip the after_create_commit :place_bet! callback by saving without callbacks,
      # then trigger the retry check manually
      simulated.save!(validate: false)

      # Manually trigger the retry check (after_update_commit won't fire since we
      # created it already in :failed state — we need to poke it)
      if simulated.retry_eligible?
        simulated.send(:enqueue_retry_if_needed)
        redirect_to admin_simple_trade_path(simulated), notice: "Simulated FAK failure created (SimpleTrade ##{simulated.id}). Retry scheduled in #{watcher.market_order_retry_interval_seconds}s."
      else
        redirect_to admin_simple_trade_path(simulated), alert: "Simulated trade created but NOT eligible for retry. Check: watcher retry config, event live status, minimum shares."
      end
    end

    action_item :test_retry, only: :show, if: proc {
      resource.market_order_execution? &&
      resource.copybot_watcher&.market_order_max_retry_attempts.to_i > 0
    } do
      link_to "Test Retry", test_retry_admin_simple_trade_path(resource),
        method: :post,
        data: { confirm: "This will create a SIMULATED failed trade (no real order placed) to test the retry chain. Proceed?" }
    end
  end

  member_action :sync_order_id, method: :post do
    if resource.terminal?
      redirect_to admin_simple_trade_path(resource), alert: 'Cannot sync terminal orders'
    elsif !resource.copybot_watcher
      redirect_to admin_simple_trade_path(resource), alert: 'Order has no copybot_watcher (cannot sync without account)'
    elsif resource.order_id.present?
      redirect_to admin_simple_trade_path(resource), notice: 'Order already has order_id'
    else
      if resource.sync_order_id_from_api
        redirect_to admin_simple_trade_path(resource), notice: 'Successfully synced order_id and started polling'
      else
        redirect_to admin_simple_trade_path(resource), alert: 'Could not find matching order in CLOB API. Order may already be filled or expired. Try "Debug Matching" to see details.'
      end
    end
  end

  member_action :debug_matching, method: :get do
    debug_info = resource.debug_order_matching

    # Just render as JSON for now - simpler and more reliable
    render json: debug_info, status: :ok
  end

  member_action :refresh_status, method: :post do
    if resource.failed?
      redirect_to admin_simple_trade_path(resource), alert: 'Cannot refresh failed orders'
    elsif !resource.order_id.present?
      redirect_to admin_simple_trade_path(resource), alert: 'Order has no order_id to poll. Try "Sync Order ID" first.'
    elsif !resource.copybot_watcher
      redirect_to admin_simple_trade_path(resource), alert: 'Order has no copybot_watcher (cannot poll without account)'
    else
      begin
        SimpleTradeOrderPollJob.perform_later(resource.id)
        redirect_to admin_simple_trade_path(resource), notice: 'Status refresh started'
      rescue => e
        Rails.logger.error("Failed to enqueue SimpleTradeOrderPollJob: #{e.message}")
        redirect_to admin_simple_trade_path(resource), alert: "Failed to start refresh: #{e.message}"
      end
    end
  end

  action_item :sync_order_id, only: :show,
    if: proc { !resource.terminal? && !resource.order_id.present? && resource.copybot_watcher.present? } do
    link_to "Sync Order ID", sync_order_id_admin_simple_trade_path(resource),
      method: :post,
      data: { confirm: "Attempt to sync order_id from CLOB API by matching order attributes?" }
  end

  action_item :debug_matching, only: :show,
    if: proc { !resource.order_id.present? && resource.copybot_watcher.present? } do
    link_to "Debug Matching", debug_matching_admin_simple_trade_path(resource)
  end

  action_item :refresh_status, only: :show,
    if: proc { !resource.terminal? && resource.order_id.present? && resource.copybot_watcher.present? } do
    link_to "Refresh Status", refresh_status_admin_simple_trade_path(resource),
      method: :post,
      data: { confirm: "Refresh order status from Polymarket?" }
  end

  # CSV export
  csv do
    column :id
    column :status
    column :side
    column :price
    column :size
    column :order_id
    column :filled_size
    column :remaining_size do |trade|
      if trade.size && trade.filled_size
        (trade.size - trade.filled_size).round(6)
      else
        trade.size
      end
    end
    column :fill_percent do |trade|
      if trade.size && trade.size > 0 && trade.filled_size
        ((trade.filled_size / trade.size) * 100).round(2)
      else
        0.0
      end
    end
    column :intended_value do |trade|
      # What the order tried to transact (size * price)
      trade.size && trade.price ? (trade.size * trade.price).round(6) : nil
    end
    column :filled_value do |trade|
      if trade.filled_size && trade.filled_size > 0
        if trade.copybot_watcher&.platform_kalshi? && trade.amount_usdc && trade.amount_usdc > 0
          trade.amount_usdc.round(6)
        elsif trade.order_type == 'market'
          (trade.size * trade.price).round(6)
        elsif trade.price
          (trade.filled_size * trade.price).round(6)
        end
      end
    end
    column :transaction_hash
    column :event_slug
    column :clob_token_id
    column :user_address
    column :proxy_wallet
    column :neg_risk
    column :game_start_time
    column :expiration_epoch do |trade|
      trade.expiration_epoch ? Time.at(trade.expiration_epoch).utc : nil
    end
    column :placed_at
    column :error
    column :last_checked_at
    column :copybot_watcher_id
    column :admin_user_id
    column :created_at
    column :updated_at
  end

  controller do
    def scoped_collection
      if current_admin_user.superadmin?
        super
      else
        super.where(admin_user_id: current_admin_user.id)
      end
    end
  end
end
