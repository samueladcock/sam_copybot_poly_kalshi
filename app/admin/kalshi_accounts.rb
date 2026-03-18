ActiveAdmin.register KalshiAccount do
  menu label: -> { inline_svg_tag('heroicons/key-outline.svg', class: 'w-4 h-4 mr-1') + 'Kalshi Accounts' }

  permit_params :name, :api_key, :encrypted_private_key, :environment

  actions :all

  filter :admin_user, as: :select, label: 'Admin User',
         collection: -> { AdminUser.order(:email).pluck(:email, :id) },
         if: proc { current_admin_user.superadmin? }
  filter :name
  filter :status, as: :select, collection: KalshiAccount.statuses.keys

  index download_links: false do
    selectable_column
    id_column
    column :admin_user
    column :name
    column :api_key do |a|
      code a.api_key&.truncate(20)
    end
    column :environment do |a|
      status_tag a.environment, class: a.environment == 'production' ? 'ok' : 'warning'
    end
    column :status do |a|
      status_tag a.status
    end
    column :last_connected_at
    column :created_at
    actions
  end

  show do
    attributes_table do
      row :id
      row :admin_user
      row :name
      row :api_key do |a|
        code a.api_key
      end
      row :environment do |a|
        status_tag a.environment, class: a.environment == 'production' ? 'ok' : 'warning'
      end
      row :status
      row :last_connected_at
      row :created_at
    end

    # Account Balance panel
    if resource.ready_to_trade?
      panel "Account Balance" do
        begin
          balance_cents = resource.client.get_balance
          if balance_cents
            dollars = (balance_cents.to_f / 100.0).round(2)
            div class: 'balance-display' do
              h3 "Available Funds"
              table_for [{ usdc: dollars }] do
                column('Balance') { |b| "$#{b[:usdc]}" }
              end
              div style: 'margin-top: 10px;' do
                link_to 'Refresh', test_connection_admin_kalshi_account_path(resource),
                  method: :post, class: 'button'
              end
            end
          else
            div do
              status_tag 'Unable to fetch balance', class: 'error'
              br
              link_to 'Test Connection', test_connection_admin_kalshi_account_path(resource),
                method: :post, class: 'button'
            end
          end
        rescue => e
          div do
            status_tag 'Error', class: 'error'
            para e.message.to_s.truncate(200)
            link_to 'Test Connection', test_connection_admin_kalshi_account_path(resource),
              method: :post, class: 'button'
          end
        end
      end
    end

    # Test connection panel
    if resource.ready_to_trade?
      panel "Test Connection" do
        div style: 'padding: 10px;' do
          para "Test the connection to Kalshi's API and refresh balance."

          if resource.last_connected_at.present?
            div style: 'background: #e8f5e9; padding: 8px; border-radius: 4px; margin-bottom: 10px;' do
              span style: 'margin: 0; font-size: 13px; color: #2e7d32;' do
                strong "Last Connected: "
                text_node resource.last_connected_at.strftime('%B %d, %Y at %I:%M %p')
                text_node " (#{time_ago_in_words(resource.last_connected_at)} ago)"
              end
            end
          end

          div style: 'margin: 15px 0;' do
            link_to 'Test Connection', test_connection_admin_kalshi_account_path(resource),
              method: :post,
              class: 'button',
              style: 'background: #28a745; color: white; padding: 10px 20px; font-size: 14px;',
              data: { confirm: 'Test the API connection and refresh balance?' }
          end
        end
      end
    end
  end

  member_action :test_connection, method: :post do
    result = resource.test_connection
    if result[:success]
      redirect_to admin_kalshi_account_path(resource), notice: result[:message]
    else
      redirect_to admin_kalshi_account_path(resource), alert: "Connection failed: #{result[:error].to_s.truncate(500)}"
    end
  end

  form do |f|
    f.inputs 'Account Details' do
      f.input :name, hint: 'Friendly name (e.g., "Main Kalshi Account")'
      f.input :environment, as: :select, collection: %w[production demo], include_blank: false, hint: 'Demo for testing, production for live trading.'
      f.input :api_key, hint: 'Kalshi API key from your account settings'
      f.input :encrypted_private_key, as: :text,
        hint: 'RSA private key (PEM format) shown when generating an API key in the Kalshi platform. Encrypted and stored securely.',
        input_html: { rows: 6, style: 'font-family: monospace; font-size: 12px;' }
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
      @kalshi_account = KalshiAccount.new(permitted_params[:kalshi_account])
      @kalshi_account.admin_user = current_admin_user
      @kalshi_account.status = :active

      if @kalshi_account.save
        # Test connection immediately
        result = @kalshi_account.test_connection
        notice = if result[:success]
          "Account created and connected! #{result[:message]}"
        else
          "Account created but connection test failed: #{result[:error].to_s.truncate(200)}. Check your credentials."
        end
        redirect_to admin_kalshi_account_path(@kalshi_account), notice: notice
      else
        render :new
      end
    rescue => e
      flash[:error] = "Failed to create account: #{e.message.truncate(500)}"
      @kalshi_account = KalshiAccount.new(permitted_params[:kalshi_account])
      render :new
    end
  end
end
