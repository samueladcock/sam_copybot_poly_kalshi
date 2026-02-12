ActiveAdmin.register PolymarketOrder do
  menu false
  # menu label: -> { inline_svg_tag('heroicons/clipboard-document-list-outline.svg',class:"w-4 h-4 mr-1") + 'Orders' }

  actions :all, except: [:new, :edit, :destroy]

  scope :all
  scope('Open')    { |s| s.where(status: 'OPEN') }
  scope('Partial') { |s| s.where(status: 'PARTIALLY_FILLED') }
  scope('Filled')  { |s| s.where(status: 'FILLED') }
  scope('Canceled'){ |s| s.where(status: 'CANCELLED') }
  scope('Failed')  { |s| s.where(status: 'FAILED') }

  filter :polymarket_account
  filter :admin_user, as: :select, collection: -> { AdminUser.all }
  # filter :polymarket_trade
  filter :order_id
  filter :status, as: :select, collection: %w[OPEN PARTIALLY_FILLED FILLED CANCELLED EXPIRED FAILED]
  filter :token_id
  filter :created_at

  index do
    selectable_column
    id_column
    # column('Order') { |o| code o.order_id.first(10) + '…' }
    column('Account') { |o| auto_link o.polymarket_account }
    column "Market" do |order|
      trade = order.polymarket_trade
      next '-' unless trade
      
      content = ""
      if trade.icon_url
        content += image_tag(trade.icon_url, style: 'width: 40px; height: 40px; border-radius: 8px; vertical-align: middle; margin-right: 10px;')
      end
      content += content_tag(:div, style: 'display: inline-block; vertical-align: middle;') do
        title = content_tag(:div, trade.market_title, style: 'font-weight: 600; color: #333;')
        outcome_text = trade.outcome ? "#{trade.outcome} #{order.price ? number_to_currency(order.price, unit: '¢', precision: 1, format: '%n%u') : ''}" : ""
        outcome = content_tag(:div, outcome_text, style: 'color: #666; font-size: 0.9em;')
        shares = content_tag(:div, "#{order.size&.round(2)} shares", style: 'color: #999; font-size: 0.85em;')
        title + outcome + shares
      end
      raw(content)
    end
    column('Copied From') do |o|
      trade = o.polymarket_trade
      wallet = trade&.wallet
      if wallet
        label = wallet.label.presence || wallet.polymarket_username.presence
        if label
          content_tag(:div) do
            content_tag(:div, label, style: 'font-weight: 500; color: #333;') +
            content_tag(:div, wallet.address.first(10) + '…', style: 'color: #999; font-size: 0.85em; font-family: monospace;')
          end
        else
          content_tag(:code, wallet.address.first(16) + '…', style: 'color: #666;')
        end
      else
        '-'
      end
    end
    column('Status') do |o|
      color = case o.status
        when 'OPEN' then 'warning'
        when 'PARTIALLY_FILLED' then 'orange'
        when 'FILLED' then 'ok'
        when 'CANCELLED' then 'error'
        when 'FAILED' then 'error'
        else 'default'
      end
      status_tag o.status, class: "status #{color}"
    end
    column('Side') do |o|
      color = o.side == 'BUY' ? 'ok' : 'error'
      status_tag o.side, class: "status #{color}"
    end
    column('Filled') { |o| number_with_precision(o.filled_size, precision: 4) }
    column('Avg Price') { |o| number_with_precision(o.avg_fill_price, precision: 4) }
    column('Price Diff') do |o|
      if o.polymarket_trade && o.price && o.polymarket_trade.price
        diff = ((o.price - o.polymarket_trade.price) * 100).round(2)
        color = diff >= 0 ? '#22c55e' : '#ef4444'
        span "#{diff >= 0 ? '+' : ''}#{diff}¢", style: "color: #{color}; font-weight: bold;"
      else
        '-'
      end
    end
    column('Placed') { |o| l(o.placed_at, format: :short) if o.placed_at }
    actions defaults: true do |o|
      item 'Refresh', refresh_admin_polymarket_order_path(o), class: 'member_link', method: :post
    end
  end

  member_action :refresh, method: :post do
    if resource.status_failed?
      redirect_to admin_polymarket_order_path(resource), alert: 'Cannot refresh failed orders'
    else
      begin
      PolymarketOrderPollJob.perform_later(resource.id)
      redirect_to admin_polymarket_order_path(resource), notice: 'Polling started'
      rescue => e
        Rails.logger.error("Failed to enqueue PolymarketOrderPollJob: #{e.message}")
        redirect_to admin_polymarket_order_path(resource), alert: "Failed to start polling: #{e.message}. Ensure delayed_jobs table exists (run: rails db:migrate)"
      end
    end
  end

  show do
    panel 'Order' do
      attributes_table_for resource do
        row(:order_id) { |o| code o.order_id }
        row(:polymarket_account) { auto_link resource.polymarket_account }
        row(:polymarket_trade) { |o| o.polymarket_trade ? auto_link(o.polymarket_trade, "View Trade ##{o.polymarket_trade.id}") : '-' }
        row('Market') do |o|
          trade = o.polymarket_trade
          if trade && trade.market_title
            content = ""
            if trade.icon_url
              content += image_tag(trade.icon_url, style: 'width: 60px; height: 60px; border-radius: 8px; vertical-align: middle; margin-right: 15px;')
            end
            content += content_tag(:div, style: 'display: inline-block; vertical-align: middle;') do
              title = content_tag(:div, trade.market_title, style: 'font-weight: 600; color: #333; font-size: 1.1em;')
              if trade.outcome
                outcome_text = "#{trade.outcome}"
                outcome = content_tag(:div, outcome_text, style: 'color: #666; font-size: 0.95em; margin-top: 4px;')
                title + outcome
              else
                title
              end
            end
            raw(content)
          else
            '-'
          end
        end
        row('Copied From') do |o|
          trade = o.polymarket_trade
          wallet = trade&.wallet
          if wallet
            content_tag(:div) do
              label = wallet.label.presence || wallet.polymarket_username.presence
              if label
                content_tag(:div, label, style: 'font-weight: 600; color: #333; font-size: 1.05em;') +
                content_tag(:div, style: 'margin-top: 4px;') do
                  content_tag(:code, wallet.address, style: 'color: #666; font-size: 0.9em;')
                end +
                (auto_link(wallet, "View Wallet") if wallet)
              else
                content_tag(:code, wallet.address, style: 'color: #666;') +
                content_tag(:div, style: 'margin-top: 4px;') do
                  auto_link(wallet, "View Wallet")
                end
              end
            end
          else
            '-'
          end
        end
        row(:status) do |o|
          color = case o.status
            when 'OPEN' then 'warning'
            when 'PARTIALLY_FILLED' then 'orange'
            when 'FILLED' then 'ok'
            when 'CANCELLED' then 'error'
            when 'FAILED' then 'error'
            else 'default'
          end
          status_tag o.status, class: "status #{color}" if o.status
        end
        row(:side) { |o| status_tag(o.side) }
        row(:token_id) { |o| code o.token_id }
        row(:price) { |o| o.price ? number_with_precision(o.price, precision: 6) : '-' }
        row(:size) { |o| o.size ? "#{number_with_precision(o.size, precision: 2)} shares" : '-' }
        row(:filled_size) { |o| number_with_precision(o.filled_size, precision: 6) }
        row(:avg_fill_price) { |o| number_with_precision(o.avg_fill_price, precision: 6) }
        row('Price vs Trade') do |o|
          if o.polymarket_trade && o.price && o.polymarket_trade.price
            trade_price = o.polymarket_trade.price
            order_price = o.price
            diff = ((order_price - trade_price) * 100).round(2)
            diff_pct = ((order_price / trade_price - 1) * 100).round(2)
            color = diff >= 0 ? '#22c55e' : '#ef4444'
            span do
              text_node "Trade: #{number_with_precision(trade_price, precision: 4)} → Order: #{number_with_precision(order_price, precision: 4)} "
              span "(#{diff >= 0 ? '+' : ''}#{diff}¢, #{diff >= 0 ? '+' : ''}#{diff_pct}%)", style: "color: #{color}; font-weight: bold;"
            end
          else
            '-'
          end
        end
        row(:placed_at)
        row(:last_checked_at)
        row(:error)
      end
    end
    panel 'Actions' do
      div do
        unless resource.status_failed?
          link_to 'Refresh Order', refresh_admin_polymarket_order_path(resource), method: :post, class: 'button'
        else
          para "Refresh not available for failed orders", style: "color: #666;"
        end
      end
    end
    panel 'Payload' do
      pre JSON.pretty_generate(resource.payload || {})
    end
    panel 'Last Response' do
      pre JSON.pretty_generate(resource.last_response || {})
    end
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


