ActiveAdmin.register ApiRequestLog do

  menu label: -> { inline_svg_tag('heroicons/document-text-outline.svg',class:"w-4 h-4 mr-1") + 'Trades' }
  # Specify parameters which should be permitted for assignment
  permit_params :kind, :url, :content

  # For security, limit the actions that should be available
  actions :all, except: []

  # Scopes to filter trade types
  scope :all
  scope 'Polymarket Trades', :polymarket_transactions, default: true

  # Add or remove filters to toggle their visibility
  filter :id
  filter :kind
  filter :url
  filter :content
  filter :admin_user, as: :select, collection: -> { AdminUser.all }
  filter :simple_trades_status, as: :select, collection: SimpleTrade.statuses, label: 'Trade Status'
  filter :simple_trades_transaction_hash, as: :string, label: 'Transaction Hash'
  filter :created_at
  filter :updated_at

  # Add or remove columns to toggle their visibility in the index action
  index do
    selectable_column
    id_column

    column 'Transaction Hash' do |log|
      if log.polymarket_transaction?
        trade_data = log.extract_trade_data! rescue nil
        if trade_data && trade_data[:transaction_hash]
          tx_hash = trade_data[:transaction_hash]
          link_to "#{tx_hash[0..9]}...", "https://polygonscan.com/tx/#{tx_hash}", target: '_blank'
        end
      end
    end

    column 'Original Side' do |log|
      if log.polymarket_transaction?
        trade_data = log.extract_trade_data! rescue nil
        if trade_data && trade_data[:side]
          status_tag trade_data[:side], class: (trade_data[:side] == 'BUY' ? 'yes' : 'error')
        end
      end
    end

    column 'Original Price' do |log|
      if log.polymarket_transaction?
        trade_data = log.extract_trade_data! rescue nil
        number_to_currency(trade_data[:price]) if trade_data && trade_data[:price]
      end
    end

    column 'Original Shares' do |log|
      if log.polymarket_transaction?
        trade_data = log.extract_trade_data! rescue nil
        trade_data[:shares] if trade_data && trade_data[:shares]
      end
    end

    column 'Calculated Amount' do |log|
      if log.polymarket_transaction?
        trade_data = log.extract_trade_data! rescue nil
        if trade_data && trade_data[:price] && trade_data[:shares]
          calculated_amount = trade_data[:price].to_f * trade_data[:shares].to_f
          number_to_currency(calculated_amount)
        end
      end
    end

    column :market do |log|
      simple_trade = log.simple_trades.first
      next unless simple_trade&.event_slug.present?

      content_tag(:div, style: 'min-width: 420px;') do
        tag.iframe(
          '',
          title: 'polymarket-market-iframe',
          src: "https://embed.polymarket.com/market.html?market=#{simple_trade.event_slug}&features=volume&theme=dark&creator=jenjun",
          width: 420,
          height: 200,
          frameborder: 0,
          style: 'border: none; border-radius: 8px;'
        )
      end
    end

    column :created_at
    actions
  end

  # Add or remove rows to toggle their visibility in the show action
  show do
    attributes_table_for(resource) do
      row :id
      row :url

      row 'Original Trade Data' do |log|
        if log.polymarket_transaction?
          trade_data = log.extract_trade_data! rescue nil
          if trade_data
            calculated_amount = nil
            if trade_data[:price] && trade_data[:shares]
              calculated_amount = trade_data[:price].to_f * trade_data[:shares].to_f
            end

            content_tag(:div) do
              div "Transaction Hash: #{trade_data[:transaction_hash]}" if trade_data[:transaction_hash]
              div { content_tag(:strong, 'Side: ') + status_tag(trade_data[:side], class: (trade_data[:side] == 'BUY' ? 'yes' : 'error')) } if trade_data[:side]
              div "Price: #{number_to_currency(trade_data[:price])}" if trade_data[:price]
              div "Shares: #{trade_data[:shares]}" if trade_data[:shares]
              div "Calculated Amount (no slippage): #{number_to_currency(calculated_amount)}" if calculated_amount
              div "User Address: #{trade_data[:user]}" if trade_data[:user]
              div "Proxy Wallet: #{trade_data[:proxy_wallet]}" if trade_data[:proxy_wallet]
            end
          end
        end
      end

      row 'Copy Orders' do |log|
        if log.simple_trades.any?
          table_for log.simple_trades do
            column 'Status' do |trade|
              status_tag trade.status, class: case trade.status
                when 'placed' then 'ok'
                when 'failed' then 'error'
                when 'skipped' then 'warning'
                else ''
              end
            end
            column 'Side' do |trade|
              status_tag trade.side, class: (trade.side == 'BUY' ? 'yes' : 'error')
            end
            column 'Price' do |trade|
              number_to_currency(trade.price)
            end
            column 'Amount (USDC)' do |trade|
              number_to_currency(trade.amount_usdc)
            end
            column 'Shares' do |trade|
              trade.size
            end
            column 'Error' do |trade|
              trade.error
            end
            column 'Actions' do |trade|
              link_to 'View', admin_simple_trade_path(trade)
            end
          end
        else
          status_tag 'Pending - Not yet created', class: 'warning'
        end
      end

      row 'Market Embed' do |log|
        simple_trade = log.simple_trades.first
        if simple_trade&.event_slug.present?
          content_tag(:div, style: 'min-width: 420px;') do
            tag.iframe(
              '',
              title: 'polymarket-market-iframe',
              src: "https://embed.polymarket.com/market.html?market=#{simple_trade.event_slug}&features=volume&theme=dark&creator=jenjun",
              width: 420,
              height: 200,
              frameborder: 0,
              style: 'border: none; border-radius: 8px;'
            )
          end
        else
          content_tag(:em, 'Not available yet')
        end
      end

      row :created_at
      row :updated_at
    end

    panel 'Raw API Log Content' do
      pre do
        JSON.pretty_generate(resource.content)
      end
    end
  end

  # Add or remove fields to toggle their visibility in the form
  form do |f|
    f.semantic_errors(*f.object.errors.attribute_names)
    f.inputs do
      f.input :kind
      f.input :url
      f.input :content
    end
    f.actions
  end

  controller do
    def scoped_collection
      if current_admin_user.superadmin?
        super
      else
        super.where(admin_user_id: current_admin_user.id)
      end
    end

    def create
      build_resource
      resource.admin_user = current_admin_user
      super
    end
  end
end
