ActiveAdmin.register PolymarketTrade do
  menu false
  # menu label: -> { inline_svg_tag('heroicons/chart-bar-outline.svg',class:"w-4 h-4 mr-1") + 'Polymarket Trades' }
  
  # Specify parameters which should be permitted for assignment
  permit_params :status, :wallet_id
  
  # For security, limit the actions - mostly read-only except status updates
  actions :all, except: [:new, :create, :destroy]

  # Scopes for filtering
  scope :all, default: true
  scope :enriched, -> { where(status: :enriched) }
  scope :copied, -> { where(status: :copied) }
  scope :failed, -> { where(status: :failed) }
  scope :buys, -> { buys }
  scope :sells, -> { sells }


  # Add or remove filters to toggle their visibility
  filter :status, as: :select, collection: PolymarketTrade.statuses
  filter :side, as: :select, collection: ['BUY', 'SELL']
  filter :market_title
  filter :outcome
  filter :user_address
  filter :proxy_wallet
  filter :wallet
  filter :admin_user, as: :select, label: 'Admin User',
         collection: -> { AdminUser.order(:email).pluck(:email, :id) },
         if: proc { current_admin_user.superadmin? }
  filter :amount_usdc
  filter :transaction_hash
  filter :condition_id
  filter :transaction_occurred_at
  filter :webhook_received_at
  filter :enriched_at
  filter :created_at
  filter :updated_at

  # Add or remove columns to toggle their visibility in the index action
  index do
    selectable_column
    id_column
    column "Type", :side do |trade|
      if trade.side == 'BUY'
        status_tag 'Buy', class: 'yes'
      elsif trade.side == 'SELL'
        status_tag 'Sell', class: 'error'
      else
        trade.side
      end
    end
    column "Market" do |trade|
      content = ""
      if trade.icon_url
        content += image_tag(trade.icon_url, style: 'width: 40px; height: 40px; border-radius: 8px; vertical-align: middle; margin-right: 10px;')
      end
      content += content_tag(:div, style: 'display: inline-block; vertical-align: middle;') do
        title = content_tag(:div, trade.market_title, style: 'font-weight: 600; color: #333;')
        outcome_text = trade.outcome ? "#{trade.outcome} #{trade.price ? number_to_currency(trade.price, unit: '¢', precision: 1, format: '%n%u') : ''}" : ""
        outcome = content_tag(:div, outcome_text, style: 'color: #666; font-size: 0.9em;')
        shares = content_tag(:div, "#{trade.shares&.round(2)} shares", style: 'color: #999; font-size: 0.85em;')
        title + outcome + shares
      end
      raw(content)
    end
    column "Amount", :amount_usdc do |trade|
      content_tag(:div, style: 'text-align: left;') do
        amount = content_tag(:div, number_to_currency(trade.amount_usdc, unit: '$', precision: 2), 
                           style: 'font-weight: 600; font-size: 1.1em; color: #333;')
        time = content_tag(:div, time_ago_in_words(trade.transaction_occurred_at || trade.created_at) + ' ago', 
                         style: 'color: #999; font-size: 0.85em;')
        amount + time
      end
    end
    column "Event Timing", sortable: :event_start_time do |trade|
      if trade.event_has_start_time?
        status_class = case trade.timing_status
          when :ok then 'ok'
          when :warning then 'warning'
          when :critical then 'error'
          when :expired then 'no'
        end
        
        content_tag(:div, style: 'text-align: left;') do
          parts = []
          
          # Event title (if different from market)
          if trade.event_title && trade.event_title != trade.market_title
            parts << content_tag(:div, trade.event_title, 
              style: 'font-weight: 600; font-size: 0.9em; color: #333; margin-bottom: 3px;')
          end
          
          # Countdown status tag
          status_tag(trade.time_until_event, class: status_class + " text-xs")
          
          # Start time
          parts << content_tag(:div, 
            l(trade.event_start_time, format: :short), 
            style: 'font-size: 0.85em; color: #666; margin-top: 3px;'
          )
          
          parts.join.html_safe
        end
      elsif trade.missing_start_time?
        status_tag 'Missing Start Time', class: 'warning'
      else
        content_tag(:span, 'Non-timed', style: 'color: #999; font-size: 0.85em;')
      end
    end
    column :status do |trade|
      status_tag trade.status, class: case trade.status
        when 'enriched' then 'ok'
        when 'copied' then 'yes'
        when 'failed' then 'error'
        else 'warning'
      end
    end
    actions
  end

  # Add or remove rows to toggle their visibility in the show action
  show do
      panel "📋 Trading Details (For Copying)", priority: 1 do
        div style: 'background: #f8f9fa; padding: 20px; border-radius: 8px; margin-bottom: 20px;' do
          # Market icon and title
          div style: 'margin-bottom: 15px;' do
            if resource.icon_url
              image_tag(resource.icon_url, style: 'width: 60px; height: 60px; border-radius: 12px; vertical-align: middle; margin-right: 15px;')
            end
            content_tag(:span, style: 'font-size: 1.3em; font-weight: 600; vertical-align: middle;') do
              link_to resource.market_title, resource.market_url, target: '_blank', style: 'color: #333; text-decoration: none;'
            end
          end
          
          # Type badge
          div style: 'margin-bottom: 20px;' do
            if resource.side == 'BUY'
              content_tag(:span, 'Buy', style: 'background: #22c55e; color: white; padding: 6px 16px; border-radius: 6px; font-weight: 600; font-size: 0.9em;')
            elsif resource.side == 'SELL'
              content_tag(:span, 'Sell', style: 'background: #ef4444; color: white; padding: 6px 16px; border-radius: 6px; font-weight: 600; font-size: 0.9em;')
            end
          end
          
          # Outcome and price
          div style: 'background: white; padding: 15px; border-radius: 8px; margin-bottom: 15px; border: 1px solid #e5e7eb;' do
            div style: 'color: #666; font-size: 0.85em; margin-bottom: 5px;' do
              'OUTCOME'
            end
            div style: 'font-weight: 600; font-size: 1.1em; color: #333;' do
              "#{resource.outcome} #{resource.price ? number_to_currency(resource.price * 100, unit: '¢', precision: 1) : ''}"
            end
          end
          
          # Shares
          div style: 'background: white; padding: 15px; border-radius: 8px; margin-bottom: 15px; border: 1px solid #e5e7eb;' do
            div style: 'color: #666; font-size: 0.85em; margin-bottom: 5px;' do
              'SHARES'
            end
            div style: 'font-weight: 600; font-size: 1.1em; color: #333;' do
              "#{resource.shares&.round(2)} shares"
            end
          end
          
          # Amount
          div style: 'background: white; padding: 15px; border-radius: 8px; border: 2px solid #3b82f6;' do
            div style: 'color: #666; font-size: 0.85em; margin-bottom: 5px;' do
              'AMOUNT'
            end
            div style: 'font-weight: 700; font-size: 1.4em; color: #3b82f6;' do
              number_to_currency(resource.amount_usdc, unit: '$', precision: 2)
            end
            div style: 'color: #999; font-size: 0.85em; margin-top: 5px;' do
              time_ago_in_words(resource.transaction_occurred_at || resource.created_at) + ' ago'
            end
          end
        end
        
        attributes_table_for resource do
          row "Condition ID" do |trade|
            content_tag(:code, trade.condition_id, style: 'font-size: 0.85em;')
          end
          row "Token ID" do |trade|
            content_tag(:code, trade.token_id, style: 'font-size: 0.85em;') if trade.token_id
          end
          row "Market URL" do |trade|
            link_to trade.market_url, trade.market_url, target: '_blank' if trade.market_url
          end
        end
      end
    
      panel "⏰ Event & Order Timing" do
        attributes_table_for resource do
          row "Event" do |trade|
            if trade.event_title
              content_tag(:div) do
                title = content_tag(:strong, trade.event_title)
                game_id = if trade.game_id
                  content_tag(:div, "Game ID: #{trade.game_id}", 
                    style: 'color: #666; font-size: 0.9em; margin-top: 3px;')
                else
                  ''.html_safe
                end
                title + game_id
              end
            else
              'N/A'
            end
          end
          
          row "Event Start Time" do |trade|
            if trade.event_start_time
              content_tag(:div) do
                time_display = content_tag(:strong, l(trade.event_start_time, format: :long))
                countdown = content_tag(:div, trade.time_until_event, 
                  style: 'margin-top: 5px; color: #666;')
                time_display + countdown
              end
            else
              status_tag 'Not Available', class: 'warning'
            end
          end
          
          row "Order Expiry (10 min before)" do |trade|
            if trade.default_expiry_time
              if trade.expiry_passed?
                content_tag(:div) do
                  expired_tag = status_tag 'EXPIRED', class: 'error'
                  time = content_tag(:span, 
                    " at #{l(trade.default_expiry_time, format: :short)}", 
                    style: 'margin-left: 8px;'
                  )
                  expired_tag + time
                end
              else
                content_tag(:div) do
                  time = content_tag(:strong, l(trade.default_expiry_time, format: :short))
                  countdown = content_tag(:div, 
                    "expires #{trade.time_until_expiry} from now",
                    style: 'margin-top: 5px; color: #666;'
                  )
                  time + countdown
                end
              end
            else
              status_tag 'N/A', class: 'default'
            end
          end
          
          row "Category" do |trade|
            status_tag trade.category if trade.category
          end
        end
        
        div style: 'margin-top: 15px;' do
          if !resource.event_start_time && resource.slug
            button_to 'Fetch Event Data', 
              fetch_event_data_admin_polymarket_trade_path(resource),
              method: :post,
              class: 'button',
              data: { confirm: 'Attempt to fetch event timing from Polymarket API?' }
          end
        end
      end
    
      panel "Status & Actions" do
        attributes_table_for resource do
          row :status do |trade|
            status_tag trade.status, class: case trade.status
              when 'enriched' then 'ok'
              when 'copied' then 'yes'
              when 'failed' then 'error'
              else 'warning'
            end
          end
          row :wallet do |trade|
            link_to trade.wallet.label, admin_wallet_path(trade.wallet) if trade.wallet
          end
        end
      end
      
      panel "Transaction Info" do
        attributes_table_for resource do
          row :transaction_hash do |trade|
            link_to trade.transaction_hash[0..15] + '...', trade.transaction_url, target: '_blank'
          end
          row :block_number
          row :transaction_occurred_at
        end
      end
      
      panel "Timing" do
        attributes_table_for resource do
          row :webhook_received_at
          row :enriched_at
          row :time_from_transaction do |trade|
            "#{trade.time_from_transaction&.round(2)} seconds" if trade.time_from_transaction
          end
          row :time_to_enrich do |trade|
            "#{trade.time_to_enrich&.round(2)} seconds" if trade.time_to_enrich
          end
        end
      end
    
    panel "Additional Details" do
      attributes_table_for resource do
        row :id
        row :slug
        row :event_slug
        row :outcome_index
        row :asset
        row :token_amount_hex
      end
      attributes_table_for resource do
        row :user_address
        row :proxy_wallet
        row :created_at
        row :updated_at
        row :api_request_log do |trade|
          link_to "ApiRequestLog ##{trade.api_request_log_id}", admin_api_request_log_path(trade.api_request_log) if trade.api_request_log
        end
      end
    end
    
    panel "Raw Data" do
      pre do
        JSON.pretty_generate(resource.raw_data) if resource.raw_data
      end
    end
    
    panel "🔍 Raw API Data", style: 'margin-top: 20px;' do
      if resource.raw_json.present?
        # Trade data
        if resource.raw_json['trade']
          h4 "Trade Data"
          pre style: 'background: #f5f5f5; padding: 10px; overflow-x: auto; font-size: 0.85em;' do
            JSON.pretty_generate(resource.raw_json['trade'])
          end
        end
        
        # Market response
        if resource.raw_json['market']
          h4 "Market Response", style: 'margin-top: 15px;'
          pre style: 'background: #f5f5f5; padding: 10px; overflow-x: auto; font-size: 0.85em;' do
            JSON.pretty_generate(resource.raw_json['market'])
          end
        end
        
        # Event data
        if resource.raw_json['event']
          h4 "Event Data", style: 'margin-top: 15px;'
          pre style: 'background: #f5f5f5; padding: 10px; overflow-x: auto; font-size: 0.85em;' do
            JSON.pretty_generate(resource.raw_json['event'])
          end
        end
      else
        para "No raw JSON data available", style: 'color: #999;'
      end
    end
  end

  # Add or remove fields to toggle their visibility in the form
  form do |f|
    f.semantic_errors(*f.object.errors.attribute_names)
    f.inputs "Edit Trade" do
      f.input :status, as: :select, collection: PolymarketTrade.statuses.keys
      f.input :wallet, as: :select, collection: Wallet.all.map { |w| [w.label, w.id] }
    end
    f.actions
  end
  
  # Custom action to mark as copied
  member_action :mark_copied, method: :put do
    resource.update(status: :copied)
    redirect_to admin_polymarket_trade_path(resource), notice: "Trade marked as copied"
  end
  
  action_item :mark_copied, only: :show, if: proc { resource.enriched? } do
    link_to "Mark as Copied", mark_copied_admin_polymarket_trade_path(resource), method: :put
  end
  
  # Batch action to mark multiple trades as copied
  batch_action :mark_as_copied do |ids|
    PolymarketTrade.where(id: ids).update_all(status: :copied)
    redirect_to collection_path, notice: "#{ids.count} trades marked as copied"
  end
  
  # Custom action to re-enrich a trade
  member_action :reenrich, method: :post do
    if resource.api_request_log
      new_log = ::EnrichmentLog.log_enrichment(resource.api_request_log) do
        enricher = ::PolymarketEnricher.new(debug: false)
        enricher.enrich_and_save(resource.api_request_log, force_update: true)
      end
      
      redirect_to admin_enrichment_log_path(new_log), notice: "Re-enrichment started. View log for results."
    else
      redirect_to admin_polymarket_trade_path(resource), alert: "No API Request Log found for this trade."
    end
  end
  
  action_item :reenrich, only: :show do
    link_to "Re-enrich Trade", reenrich_admin_polymarket_trade_path(resource), 
            method: :post,
            data: { confirm: "Are you sure you want to re-enrich this trade? This will create a new enrichment log." }
  end
  
  # Batch action to re-enrich multiple trades
  batch_action :reenrich do |ids|
    trades = PolymarketTrade.where(id: ids)
    success_count = 0
    error_count = 0
    
    trades.each do |trade|
      if trade.api_request_log
        begin
          ::EnrichmentLog.log_enrichment(trade.api_request_log) do
            enricher = ::PolymarketEnricher.new(debug: false)
            enricher.enrich_and_save(trade.api_request_log, force_update: true)
          end
          success_count += 1
        rescue => e
          Rails.logger.error("Failed to re-enrich trade ##{trade.id}: #{e.message}")
          error_count += 1
        end
      else
        error_count += 1
      end
    end
    
    redirect_to collection_path, notice: "Started re-enrichment for #{success_count} trades. #{error_count} failed."
  end
  
  # Member action to fetch event data
  member_action :fetch_event_data, method: :post do
    enricher = PolymarketEnricher.new(debug: true)
    
    if resource.slug
      market = enricher.instance_variable_get(:@client).market_with_events(resource.slug)
      
      if market && resource.event_slug
        event_data = enricher.send(:extract_event_data, market, resource.event_slug)
        
        if event_data
          resource.update(
            event_title: event_data[:event_title],
            event_start_time: event_data[:event_start_time],
            event_end_time: event_data[:event_end_time],
            game_id: event_data[:game_id],
            raw_json: {
              trade: resource.raw_json&.dig('trade') || resource.raw_data,
              market: market,
              event: event_data[:raw_event_data]
            }
          )
          redirect_to admin_polymarket_trade_path(resource), 
            notice: "Event data updated: #{event_data[:event_title]}"
        else
          redirect_to admin_polymarket_trade_path(resource), 
            alert: "Could not extract event data - no matching event_slug"
        end
      else
        redirect_to admin_polymarket_trade_path(resource), 
          alert: "Could not fetch market data or missing event_slug"
      end
    else
      redirect_to admin_polymarket_trade_path(resource), alert: "Missing slug"
    end
  end
  
  # CSV export
  csv do
    column :id
    column :status
    column :transaction_hash
    column :block_number
    column :market_title
    column :outcome
    column :side
    column :amount_usdc
    column :price
    column :size
    column :user_address
    column :proxy_wallet
    column :condition_id
    column :transaction_occurred_at
    column :webhook_received_at
    column :enriched_at
    column :created_at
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

