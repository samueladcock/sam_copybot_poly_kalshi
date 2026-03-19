ActiveAdmin.register CopybotWatcher do
  menu label: -> { inline_svg_tag('heroicons/eye-outline.svg',class:"w-4 h-4 mr-1") + 'Copybot Watchers' }

  permit_params :polymarket_account_id,
                :kalshi_account_id,
                :source_wallet_address,
                :selected_wallet_id,
                :execution_platform,
                :order_execution_type,
                :trade_type_filter,
                :copy_size_mode,
                :copy_size_value,
                :max_slippage_cents_buy,
                :max_slippage_cents_sell,
                :skip_if_event_live,
                :skip_if_event_upcoming,
                :skip_if_event_start_time_unknown,
                :max_days_until_event_start,
                :expire_minutes_before_event_start,
                :use_game_start_as_expiry,
                :fallback_expire_minutes_when_event_past,
                :fallback_ttl_minutes,
                :max_position_value,
                :market_order_retry_interval_seconds,
                :market_order_max_retry_attempts,
                :enabled

  actions :all

  index do
    selectable_column
    id_column
    column "Trading Account" do |watcher|
      if watcher.platform_kalshi?
        watcher.kalshi_account&.name || "—"
      else
        acct = watcher.polymarket_account
        acct ? (acct.name.presence || acct.username.presence || "Account ##{acct.id}") : "—"
      end
    end
    column :source_wallet_address
    column :execution_platform do |watcher|
      status_tag watcher.execution_platform, class: watcher.platform_kalshi? ? 'warning' : 'ok'
    end
    column :order_execution_type
    column :trade_type_filter
    column :copy_size_mode
    column :copy_size_value
    column :max_slippage_cents_buy
    column :max_slippage_cents_sell
    column :skip_if_event_live
    column :skip_if_event_upcoming
    column :skip_if_event_start_time_unknown
    column :max_days_until_event_start
    column :use_game_start_as_expiry
    column :fallback_expire_minutes_when_event_past
    column :fallback_ttl_minutes
    column :market_order_retry_interval_seconds
    column :market_order_max_retry_attempts
    # toggle_bool_column :enabled
    column :created_at
    column :updated_at
    column :enabled
    actions
  end

  filter :polymarket_account
  filter :kalshi_account
  filter :source_wallet_address
  filter :trade_type_filter, as: :select, collection: CopybotWatcher.trade_type_filters.keys
  filter :copy_size_mode, as: :select, collection: CopybotWatcher.copy_size_modes.keys
  filter :execution_platform, as: :select, collection: CopybotWatcher.execution_platforms.keys
  filter :enabled
  filter :created_at

  form do |f|
    f.semantic_errors
    f.inputs "Watcher Settings" do
      # Platform + trading account selector (Mini.js toggling between Polymarket/Kalshi)
      f.template.render partial: 'admin/copybot_watchers/platform_account_fields',
        locals: {
          platform: f.object.execution_platform || 'polymarket',
          polymarket_accounts: (current_admin_user.superadmin? ? PolymarketAccount.all : PolymarketAccount.where(admin_user: current_admin_user)),
          kalshi_accounts: (current_admin_user.superadmin? ? KalshiAccount.all : KalshiAccount.where(admin_user: current_admin_user)),
          selected_poly_id: f.object.polymarket_account_id,
          selected_kalshi_id: f.object.kalshi_account_id
        }
      f.input :selected_wallet_id, as: :select,
        collection: (
          (current_admin_user.superadmin? ? Wallet.all : Wallet.where(admin_user: current_admin_user))
            .order(Arel.sql('COALESCE(label, address) ASC'))
            .map { |w| [
          [w.polymarket_username.presence, w.address].compact.join(' · '),
          w.id
            ] }
        ),
        include_blank: true,
        label: 'Pick existing wallet'
      # Order execution type + retry fields rendered via partial for Mini.js toggling
      f.template.render partial: 'admin/copybot_watchers/market_retry_fields',
        locals: { watcher: f.object, is_market: f.object.order_execution_market? ? 'true' : 'false' }
      f.input :trade_type_filter, as: :select, collection: CopybotWatcher.trade_type_filters.keys, include_blank: false, hint: "Maker/taker detection may be imperfect; choose cautiously."
      f.input :copy_size_mode, as: :select, collection: CopybotWatcher.copy_size_modes.keys, include_blank: false
      f.input :copy_size_value, hint: "If percent, 0–100. If fixed_usdc, amount in USDC."
      f.input :max_slippage_cents_buy, hint: "+cents allowed over source buy price"
      f.input :max_slippage_cents_sell, hint: "-cents allowed under source sell price"
      f.input :skip_if_event_live, as: :boolean, hint: "Skip trades if the event has already started (only place pre-event)."
      f.input :skip_if_event_upcoming, as: :boolean, hint: "Skip trades if the event has not started yet (only place when live)."
      f.input :skip_if_event_start_time_unknown, as: :boolean, hint: "Skip trades if the event start time is unknown."
      f.input :max_days_until_event_start, hint: "If the start time exceeds this many days from now, the order will be skipped. Leave blank for no limit."
      f.input :use_game_start_as_expiry, as: :boolean, hint: "Use the game start time as the order expiry. Only applies when the trade has a game start time and it's in the future. Falls back to default expiry otherwise."
      f.input :fallback_expire_minutes_when_event_past, hint: "Minutes to expire when event is in the past. Leave blank for default 30s effective expiration (90s with Polymarket's 1-min security buffer)."
      f.input :fallback_ttl_minutes, hint: "Minutes TTL when event time unknown. Leave blank for default 30s effective expiration."
      f.input :max_position_value, hint: "Max total position value in USD for BUY trades. Leave blank for unlimited. Minimum $1."
      f.input :enabled
    end
    f.actions
  end

  show do
    attributes_table do
      row :id
      row "Trading Account" do |watcher|
        if watcher.platform_kalshi?
          acct = watcher.kalshi_account
          acct ? link_to(acct.name.presence || "Account ##{acct.id}", admin_kalshi_account_path(acct)) : "—"
        else
          acct = watcher.polymarket_account
          acct ? link_to(acct.name.presence || acct.username.presence || "Account ##{acct.id}", admin_polymarket_account_path(acct)) : "—"
        end
      end
      row :source_wallet_address
      row :execution_platform do |watcher|
        status_tag watcher.execution_platform, class: watcher.platform_kalshi? ? 'warning' : 'ok'
      end
      row :order_execution_type
      row :trade_type_filter
      row :copy_size_mode
      row :copy_size_value
      row :max_slippage_cents_buy
      row :max_slippage_cents_sell
      row :skip_if_event_live
      row :skip_if_event_upcoming
      row :skip_if_event_start_time_unknown
      row :max_days_until_event_start
      row :use_game_start_as_expiry
      row :fallback_expire_minutes_when_event_past
      row :fallback_ttl_minutes
      row :max_position_value
      row :market_order_retry_interval_seconds
      row :market_order_max_retry_attempts
      row :enabled
      row :created_at
      row :updated_at
    end

    panel "Test Watcher" do
      recent_trades = PolymarketTrade.by_wallet(resource.source_wallet_address).recent.limit(20)

      if recent_trades.any?
        div do
          order_label = resource.order_execution_market? ? "MARKET (FAK)" : "LIMIT (GTD)"
          para "Select a trade below to test the watcher configuration. This will place a LIVE #{order_label} ORDER.", class: "inline-hints"
        end

        form action: test_admin_copybot_watcher_path(resource), method: :post, data: { turbo: false } do
          input type: "hidden", name: "authenticity_token", value: form_authenticity_token

          div do
            label "Trade:", for: "test_trade_id"
            br
            select name: "test_trade_id", id: "test_trade_id", required: true, style: "width: 100%; max-width: 800px;" do
              recent_trades.each do |t|
                option value: t.id do
                  market = t.market_title&.truncate(50) || 'Unknown Market'
                  side_tag = t.side == 'BUY' ? 'BUY' : 'SELL'
                  price = "$#{t.price.to_f.round(4)}"
                  shares = "#{t.shares.to_f.round(2)} shares"
                  date = t.created_at.strftime("%m/%d %H:%M")
                  "#{market} | #{side_tag} | #{price} | #{shares} | #{date}"
                end
              end
            end
          end

          div style: "margin-top: 15px;" do
            button "Test Watcher",
              type: :submit,
              class: "button",
              style: "background: #28a745; color: white; padding: 10px 20px; font-size: 14px; border: none; border-radius: 4px; cursor: pointer;",
              data: {
                confirm: "This will PLACE A LIVE #{order_label} ORDER using the selected trade. Proceed?"
              }
          end
        end
      else
        para "No recent trades found for wallet #{code resource.source_wallet_address}"
      end
    end
  end

  member_action :test, method: :post do
    watcher = resource
    trade_id = params[:test_trade_id]
    result = CopybotWatcherProcessor.new.test_watcher(watcher, trade_id: trade_id)
    if result.is_a?(Hash) && result[:ok]
      msg = "Order placed: side=#{result[:side]} price=#{result[:computed_price]} size=#{result[:computed_size]} exp=#{result[:expiration_epoch] || 'none'}"
      redirect_to resource_path, notice: msg
    else
      err = (result.is_a?(Hash) ? (result[:error] || result[:reason] || 'Unknown error') : 'Unknown error')
      redirect_to resource_path, alert: "Test failed: #{err}"
    end
  end

  controller do
    def scoped_collection
      if current_admin_user.superadmin?
        super
      else
        # Include watchers owned through either polymarket or kalshi accounts
        super.left_joins(:polymarket_account, :kalshi_account).where(
          "polymarket_accounts.admin_user_id = :uid OR kalshi_accounts.admin_user_id = :uid",
          uid: current_admin_user.id
        ).distinct
      end
    end

    def edit
      # Populate selected_wallet_id from source_wallet_address when editing
      if resource.source_wallet_address.present?
        wallet_scope = current_admin_user.superadmin? ? Wallet.all : Wallet.where(admin_user: current_admin_user)
        matching_wallet = wallet_scope.find_by('LOWER(address) = ?', resource.source_wallet_address.downcase)
        resource.selected_wallet_id = matching_wallet&.id
      end
      super
    end

    def create
      resolve_wallet_address
      clear_retry_fields_unless_market
      super
    end

    def update
      resolve_wallet_address
      clear_retry_fields_unless_market
      super
    end

    private

    def resolve_wallet_address
      if params[:copybot_watcher][:selected_wallet_id].present?
        wallet = Wallet.find_by(id: params[:copybot_watcher][:selected_wallet_id])
        if wallet&.address.present?
          params[:copybot_watcher][:source_wallet_address] = wallet.address.downcase
        end
      end
    end

    def clear_retry_fields_unless_market
      return if params[:copybot_watcher][:order_execution_type] == 'market'
      params[:copybot_watcher][:market_order_retry_interval_seconds] = nil
      params[:copybot_watcher][:market_order_max_retry_attempts] = nil
    end
  end
end


