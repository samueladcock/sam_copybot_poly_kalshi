ActiveAdmin.register PolymarketAccount do
  menu label: -> { inline_svg_tag('heroicons/wallet-outline.svg', class: 'w-4 h-4 mr-1') + 'Polymarket Accounts' }

  permit_params :name, :username, :funder_address


  # Test connection
  member_action :test_connection, method: :post do
    begin
      client = PolymarketClobClient.new(account: resource)

      # Test 1: Get on-chain balance
      balances = client.get_balances

      # Test 2: Test API credentials by checking auth headers
      api_test_passed = false
      begin
        # This will test if we can generate valid API credentials
        creds = client.send(:get_or_refresh_api_creds)
        api_test_passed = creds && creds['apiKey'].present?
      rescue => e
        Rails.logger.error("API credential test failed: #{e.message}")
      end

      if balances
        resource.update(last_connected_at: Time.current)
        usdc_balance = balances['USDC'] || '0'

        messages = ["✅ Balance: $#{usdc_balance}"]
        messages << (api_test_passed ? "✅ API credentials valid" : "⚠️ API credentials not configured")

        redirect_to admin_polymarket_account_path(resource),
          notice: messages.join(" | ")
      else
        redirect_to admin_polymarket_account_path(resource),
          alert: '❌ Failed to fetch balance'
      end
    rescue => e
      # Log full error for debugging
      Rails.logger.error("Connection test failed: #{e.class}: #{e.message}")
      Rails.logger.error(e.backtrace.first(10).join("\n")) if e.backtrace

      # Truncate error message to prevent cookie overflow (max 500 chars)
      error_msg = e.message.to_s
      error_msg = error_msg.truncate(500) if error_msg.length > 500

      redirect_to admin_polymarket_account_path(resource),
        alert: "❌ Connection test failed: #{error_msg}"
    end
  end

  # Test place bet
  member_action :test_place_bet, method: :post do
    begin
      client = PolymarketClobClient.new(account: resource)

      token_id = params[:token_id].to_s
      side     = params[:side].to_s.upcase
      price    = params[:price].to_f
      size     = params[:size].to_f

      # Auto-detect negRisk from the selected trade
      trade_id = params[:trade_id]
      neg_risk = false
      if trade_id.present?
        trade = PolymarketTrade.find_by(id: trade_id)
        neg_risk = trade&.raw_json&.dig('market', 'negRisk') || false
        # Fallback token_id from trade if the form didn't populate correctly
        if token_id.blank? || token_id == '0'
          token_id = trade&.token_id.to_s
        end
      end

      # Validate token_id before attempting to place order
      if token_id.blank? || token_id == '0'
        raise "Missing or invalid token_id for selected trade"
      end

      # Validate side
      unless %w[BUY SELL].include?(side)
        raise "Invalid side. Must be BUY or SELL"
      end

      result = client.place_bet(
        token_id: token_id,
        side: side,
        price: price,
        size: size,
        neg_risk: neg_risk
      )

      redirect_to admin_polymarket_account_path(resource),
        notice: "✅ Order placed successfully! Order ID: #{result['orderID']}"
    rescue => e
      # Log full error for debugging
      Rails.logger.error("Test place bet failed: #{e.class}: #{e.message}")
      Rails.logger.error(e.backtrace.first(10).join("\n")) if e.backtrace

      # Truncate error message to prevent cookie overflow (max 500 chars)
      error_msg = e.message.to_s
      error_msg = error_msg.truncate(500) if error_msg.length > 500

      redirect_to admin_polymarket_account_path(resource),
        alert: "❌ Order failed: #{error_msg}"
    end
  end

  # Toggle auto-redeem
  member_action :toggle_auto_redeem, method: :post do
    begin
      if resource.auto_redeem?
        # Disabling — no checks needed
        resource.update!(auto_redeem: false)
        redirect_to admin_polymarket_account_path(resource),
          notice: "Auto-redeem disabled."
      else
        # Enabling — check POL balance on the signer address (pays gas)
        pol_balance = resource.pol_balance
        unless pol_balance >= 0.5
          redirect_to admin_polymarket_account_path(resource),
            alert: "Cannot enable auto-redeem: signer address #{resource.signer_address} needs POL token for gas fees (current balance: #{pol_balance} POL). Send at least 1 POL to this address."
          return
        end

        resource.update!(auto_redeem: true)
        redirect_to admin_polymarket_account_path(resource),
          notice: "Auto-redeem enabled! Winning positions will be redeemed automatically every 30 minutes."
      end
    rescue => e
      redirect_to admin_polymarket_account_path(resource),
        alert: "Failed to toggle auto-redeem: #{e.message.truncate(500)}"
    end
  end

  # Redeem winning positions (uses AutoRedeemService — same as the cron job)
  member_action :redeem_position, method: :post do
    begin
      result = AutoRedeemService.new(resource).call

      redeemed = result[:results].length
      errors = result[:errors]

      if redeemed > 0
        tx_hashes = result[:results].map { |r| r[:tx_hash] }.uniq.join(', ')
        msg = "Redeemed #{redeemed} position(s)! TX: #{tx_hashes}"
        msg += " | #{errors.length} error(s): #{errors.first.truncate(200)}" if errors.any?
        redirect_to admin_polymarket_account_path(resource), notice: msg
      elsif errors.any?
        redirect_to admin_polymarket_account_path(resource),
          alert: "Redemption failed: #{errors.join('; ').truncate(500)}"
      else
        redirect_to admin_polymarket_account_path(resource),
          notice: "No positions to redeem."
      end
    rescue => e
      Rails.logger.error("Redemption failed: #{e.class}: #{e.message}")
      Rails.logger.error(e.backtrace.first(10).join("\n")) if e.backtrace

      redirect_to admin_polymarket_account_path(resource),
        alert: "Redemption failed: #{e.message.to_s.truncate(500)}"
    end
  end

  # Filters
  filter :admin_user, as: :select, label: 'Admin User',
         collection: -> { AdminUser.order(:email).pluck(:email, :id) },
         if: proc { current_admin_user.superadmin? }
  filter :name
  filter :username
  filter :status
  filter :auto_redeem

  index :download_links => false do
    selectable_column
    id_column
    column :admin_user
    column :name
    column :username
    column :funder_address do |a|
      code a.funder_address[0..9] + '...'
    end
    column :status do |a|
      status_tag a.status
    end
    column :auto_redeem do |a|
      status_tag(a.auto_redeem? ? 'ON' : 'OFF', class: a.auto_redeem? ? 'green' : 'default')
    end
    actions
  end

  show do
    # Low POL warning banner when auto redeem is enabled
    if resource.auto_redeem?
      begin
        pol = resource.pol_balance
        if pol < 1.0
          signer_addr = resource.signer_address
          div class: 'flash flash_warning', style: 'background: #fff3cd; border: 1px solid #ffc107; color: #856404; padding: 16px; border-radius: 4px; margin-bottom: 20px; font-size: 14px;' do
            strong "Low POL Balance: "
            text_node "Your signer account "
            code signer_addr
            text_node " has only #{pol.round(6)} POL. Auto redeem requires POL for gas fees. Please reload POL tokens to your signer address to continue auto redeeming positions."
          end
        end
      rescue => e
        div class: 'flash flash_warning', style: 'background: #f8d7da; border: 1px solid #f5c6cb; color: #721c24; padding: 16px; border-radius: 4px; margin-bottom: 20px; font-size: 14px;' do
          strong "Warning: "
          text_node "Unable to check POL balance: #{e.message.truncate(200)}"
        end
      end
    end

    attributes_table do
      row :id
      row :admin_user
      row :name
      row :username
      row :funder_address do |a|
        code a.funder_address
      end
      row :status
      row :last_connected_at
      row :created_at
    end

    # Auto Redeem panel
    panel "Auto Redeem" do
      div style: 'padding: 10px;' do
        # Current status
        div style: 'margin-bottom: 15px;' do
          span style: 'font-size: 14px; font-weight: bold; margin-right: 10px;' do
            text_node "Status: "
          end
          if resource.auto_redeem?
            status_tag 'ENABLED', class: 'green'
          else
            status_tag 'DISABLED', class: 'default'
          end
        end

        # POL balance (gas funds) — checked on the SIGNER address, not the proxy
        begin
          signer_addr = resource.signer_address
          pol = resource.pol_balance
          has_gas = pol >= 0.01

          div style: "background: #{has_gas ? '#e8f5e9' : '#fff3e0'}; padding: 12px; border-radius: 4px; margin-bottom: 15px;" do
            span style: "font-size: 13px; color: #{has_gas ? '#2e7d32' : '#e65100'};" do
              strong "POL Balance (signer): "
              text_node "#{pol.round(6)} POL"
              br
              span style: 'font-size: 12px; color: #888;' do
                text_node "Signer: "
                code signer_addr
              end
              unless has_gas
                br
                text_node "Signer address "
                code signer_addr
                text_node " needs POL token for gas fees. Send at least 0.01 POL to this address to enable auto-redeem."
              end
            end
          end
        rescue => e
          div style: 'background: #fbe9e7; padding: 12px; border-radius: 4px; margin-bottom: 15px;' do
            span style: 'font-size: 13px; color: #c62828;' do
              text_node "Failed to check POL balance: #{e.message.truncate(200)}"
            end
          end
        end

        # Last redeemed timestamp
        if resource.last_auto_redeemed_at.present?
          div style: 'margin-bottom: 15px; font-size: 13px; color: #666;' do
            strong "Last auto-redeemed: "
            text_node resource.last_auto_redeemed_at.strftime('%B %d, %Y at %I:%M %p')
            text_node " (#{time_ago_in_words(resource.last_auto_redeemed_at)} ago)"
          end
        end

        # Toggle button
        if resource.active?
          action = resource.auto_redeem? ? 'Disable' : 'Enable'
          btn_color = resource.auto_redeem? ? '#f44336' : '#4caf50'
          confirm_msg = resource.auto_redeem? ?
            'Disable auto-redeem for this account?' :
            'Enable auto-redeem? This will automatically redeem winning positions every 30 minutes.'

          div do
            link_to "#{action} Auto Redeem",
              toggle_auto_redeem_admin_polymarket_account_path(resource),
              method: :post,
              class: 'button',
              style: "background: #{btn_color}; color: white; padding: 10px 20px; font-size: 14px;",
              data: { confirm: confirm_msg }
          end
        else
          div style: 'color: #999; font-size: 13px;' do
            text_node "Account must be active to enable auto-redeem."
          end
        end
      end
    end

    # Balance panel
    if resource.ready_to_trade?
      panel "Account Balance" do
        begin
          client = PolymarketClobClient.new(account: resource)
          balances = client.get_balances

          if balances
            div class: 'balance-display' do
              h3 "💰 Available Funds"
              table_for [balances] do
                column('USDC') { |b| "$#{b['USDC'] || '0'}" }
              end

              div style: 'margin-top: 10px;' do
                link_to 'Refresh Balance', test_connection_admin_polymarket_account_path(resource),
                  method: :post, class: 'button'
              end
            end
          else
            div do
              status_tag 'Unable to fetch balance', class: 'error'
              br
              link_to 'Test Connection', test_connection_admin_polymarket_account_path(resource),
                method: :post, class: 'button'
            end
          end
        rescue => e
          div do
            status_tag 'Error', class: 'error'
            p e.message
            link_to 'Test Connection', test_connection_admin_polymarket_account_path(resource),
              method: :post, class: 'button'
          end
        end
      end
    end

    # Test CLOB API Connection panel
    if resource.ready_to_trade?
      panel "🔌 Test CLOB API Connection" do
        div style: 'padding: 10px;' do
          p "Test the connection to Polymarket's CLOB API and refresh balance"

          if resource.last_connected_at.present?
            div style: 'background: #e8f5e9; padding: 8px; border-radius: 4px; margin-bottom: 10px;' do
              span style: 'margin: 0; font-size: 13px; color: #2e7d32;' do
                strong "Last Successful Connection: "
                text_node resource.last_connected_at.strftime('%B %d, %Y at %I:%M %p')
                text_node " (#{time_ago_in_words(resource.last_connected_at)} ago)"
              end
            end
          end

          div style: 'margin: 15px 0;' do
            link_to '🔄 Test Connection', test_connection_admin_polymarket_account_path(resource),
              method: :post,
              class: 'button',
              style: 'background: #28a745; color: white; padding: 10px 20px; font-size: 16px;',
              data: { confirm: 'This will test the API connection and refresh your balance. Continue?' }
          end

          div style: 'background: #f8f9fa; padding: 10px; border-radius: 4px; margin-top: 10px;' do
            span style: 'margin: 0; font-size: 13px; color: #666;' do
              text_node "✓ Tests wallet balance retrieval"
              br
              text_node "✓ Updates last connected timestamp"
              br
              text_node "✓ Verifies API credentials"
            end
          end
        end
      end
    end

    # Test Place Bet panel
    if resource.ready_to_trade?
      panel "🧪 Test Place Bet" do
        # Get recent trades to copy
        trades = current_admin_user.superadmin? ? PolymarketTrade.order(created_at: :desc).limit(20) : PolymarketTrade.where(admin_user: current_admin_user).order(created_at: :desc).limit(20)

        form action: test_place_bet_admin_polymarket_account_path(resource), method: :post do
          input type: 'hidden', name: 'authenticity_token', value: form_authenticity_token

          div style: 'margin-bottom: 15px;' do
            label 'Select Trade to Copy:', for: 'trade_select', style: 'display: block; margin-bottom: 5px; font-weight: bold;'
            select id: 'trade_select', style: 'width: 100%; padding: 8px; font-size: 14px;' do
              option 'Choose a trade...', value: '', selected: true
              trades.each do |trade|
                option "#{trade.market_title} - #{trade.outcome} (#{trade.side}) - $#{trade.price} x #{trade.size} shares",
                  value: trade.id,
                  data: {
                    token_id: trade.token_id,
                    side: trade.side,
                    price: trade.price,
                    size: trade.size,
                    market: trade.market_title,
                    outcome: trade.outcome
                  }
              end
            end
          end

          input type: 'hidden', name: 'token_id', id: 'token_id_input'
          input type: 'hidden', name: 'trade_id', id: 'trade_id_input'

          div style: 'margin-bottom: 15px;' do
            label 'Side:', for: 'side_input', style: 'display: block; margin-bottom: 5px; font-weight: bold;'
            select name: 'side', id: 'side_input', required: true, style: 'width: 100%; padding: 8px; font-size: 14px;' do
              option 'BUY', value: 'BUY'
              option 'SELL', value: 'SELL'
            end
          end

          div style: 'margin-bottom: 15px;' do
            label 'Price (0.01 - 0.99):', for: 'price_input', style: 'display: block; margin-bottom: 5px; font-weight: bold;'
            input type: 'number', name: 'price', id: 'price_input', step: '0.01', min: '0.01', max: '0.99',
              required: true, placeholder: '0.50', style: 'width: 100%; padding: 8px; font-size: 14px;'
          end

          div style: 'margin-bottom: 15px;' do
            label 'Shares:', for: 'size_input', style: 'display: block; margin-bottom: 5px; font-weight: bold;'
            input type: 'number', name: 'size', id: 'size_input', step: '0.1', min: '0.1',
              required: true, placeholder: '10', style: 'width: 100%; padding: 8px; font-size: 14px;'
          end

          div id: 'trade_info', style: 'background: #f8f9fa; padding: 10px; margin-bottom: 15px; border-radius: 4px; display: none;' do
            p style: 'margin: 0; font-size: 13px; color: #666;' do
              strong 'Market: '
              span id: 'info_market', style: 'color: #333;'
            end
            p style: 'margin: 5px 0 0 0; font-size: 13px; color: #666;' do
              strong 'Outcome: '
              span id: 'info_outcome', style: 'color: #333;'
            end
            p style: 'margin: 5px 0 0 0; font-size: 13px; color: #666;' do
              strong 'Notional: $'
              span id: 'info_notional', style: 'color: #333;'
            end
          end

          input type: 'submit', value: '🎲 Place Test Bet',
            class: 'button', style: 'background: #5b9bd5; color: white; padding: 10px 20px;'
        end

        script do
          raw %{
            const tradeSelect = document.getElementById('trade_select');
            const tokenIdInput = document.getElementById('token_id_input');
            const tradeIdInput = document.getElementById('trade_id_input');
            const sideInput = document.getElementById('side_input');
            const priceInput = document.getElementById('price_input');
            const sizeInput = document.getElementById('size_input');
            const tradeInfo = document.getElementById('trade_info');
            const infoMarket = document.getElementById('info_market');
            const infoOutcome = document.getElementById('info_outcome');
            const infoNotional = document.getElementById('info_notional');

            // Update form when trade is selected
            tradeSelect.addEventListener('change', function() {
              const selectedOption = this.options[this.selectedIndex];

              if (this.value) {
                const tokenId = selectedOption.dataset.token_id;
                const side = selectedOption.dataset.side;
                const price = selectedOption.dataset.price;
                const size = selectedOption.dataset.size;
                const market = selectedOption.dataset.market;
                const outcome = selectedOption.dataset.outcome;

                tokenIdInput.value = tokenId;
                tradeIdInput.value = this.value;
                sideInput.value = side;
                priceInput.value = parseFloat(price).toFixed(2);
                sizeInput.value = parseFloat(size).toFixed(1);

                infoMarket.textContent = market;
                infoOutcome.textContent = outcome;
                updateNotional();

                tradeInfo.style.display = 'block';
              } else {
                tokenIdInput.value = '';
                tradeInfo.style.display = 'none';
              }
            });

            // Update notional when price or size changes
            priceInput.addEventListener('input', updateNotional);
            sizeInput.addEventListener('input', updateNotional);

            function updateNotional() {
              const price = parseFloat(priceInput.value) || 0;
              const size = parseFloat(sizeInput.value) || 0;
              const notional = (price * size).toFixed(2);
              infoNotional.textContent = notional;
            }
          }
        end
      end
    end

    # Redeemable Positions panel
    if resource.ready_to_trade?
      panel "💰 Redeemable Positions" do
        begin
          client = PolymarketClient.new
          positions = client.get_redeemable_positions(resource.funder_address)

          if positions.any?
            # Calculate totals
            total_value = positions.sum { |p| (p["curValue"] || 0).to_f }
            total_profit = positions.sum { |p| (p["cashPnl"] || 0).to_f }

            div style: 'background: #e8f5e9; padding: 12px; border-radius: 4px; margin-bottom: 15px;' do
              span style: 'font-size: 14px; color: #2e7d32;' do
                strong "#{positions.count} redeemable position(s)"
                text_node " | Total Value: "
                strong "$#{total_value.round(2)}"
                text_node " | Total Profit: "
                strong "$#{total_profit.round(2)}"
              end
            end

            div style: 'margin-bottom: 15px;' do
              link_to 'Redeem All',
                redeem_position_admin_polymarket_account_path(resource),
                method: :post,
                class: 'button',
                style: 'background: #4caf50; color: white; padding: 8px 16px; font-size: 13px;',
                data: { confirm: "Redeem all #{positions.count} position(s) for ~$#{total_value.round(2)}?" }
            end

            table_for positions do
              column 'Market' do |p|
                div style: 'max-width: 300px;' do
                  text_node (p["title"] || p["marketSlug"] || "Unknown").truncate(60)
                end
              end
              column 'Outcome' do |p|
                outcome = p["outcome"] || "N/A"
                status_tag outcome, class: outcome.downcase == 'yes' ? 'green' : 'orange'
              end
              column 'Size' do |p|
                "#{p["size"]&.to_f&.round(2) || 0}"
              end
              column 'Value' do |p|
                "$#{p["curValue"]&.to_f&.round(2) || 0}"
              end
              column 'Profit' do |p|
                profit = p["cashPnl"]&.to_f || 0
                color = profit >= 0 ? '#2e7d32' : '#c62828'
                span style: "color: #{color}; font-weight: bold;" do
                  "$#{profit.round(2)}"
                end
              end
            end
          else
            div style: 'padding: 15px; text-align: center;' do
              status_tag 'No redeemable positions found', class: 'info'
              p style: 'margin-top: 10px; color: #666; font-size: 13px;' do
                text_node "Positions become redeemable when markets resolve and you have winning positions."
              end
            end
          end
        rescue => e
          Rails.logger.error("Error loading redeemable positions: #{e.message}")
          div do
            status_tag 'Error loading positions', class: 'error'
            p style: 'margin-top: 5px; color: #666;' do
              text_node e.message.truncate(200)
            end
          end
        end
      end
    end

  end

  form do |f|
    f.inputs 'Account Details' do
      f.input :name, hint: 'Friendly name (e.g., "Main Trading Account")'
      f.input :username, hint: 'Polymarket username (optional)'
      f.input :funder_address,
        hint: 'Your Polymarket PROXY wallet address from your Polymarket profile (0x...) - where your USDC is held (acts as maker in orders)'
      f.input :private_key, as: :password,
        hint: 'Private key for signing orders (0x... - 66 characters). Address derived from this key acts as signer. Encrypted and stored securely.'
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
      begin
        # Get private key from params (will be encrypted and stored for order signing)
        private_key = params[:polymarket_account][:private_key]

        # Validate private key format
        unless private_key =~ /\A0x[a-fA-F0-9]{64}\z/
          raise "Invalid private key format. Must be 0x followed by 64 hex characters (66 total)"
        end

        # Create Eth::Key object from private key
        funder_key = ::Eth::Key.new(priv: private_key)

        # Derive API credentials immediately (before saving)
        api_creds = PolymarketAccountCreator.create_or_derive_api_key(funder_key: funder_key)

        # Create account with API credentials and encrypted private key
        @polymarket_account = PolymarketAccount.create!(
          admin_user: current_admin_user,
          name: params[:polymarket_account][:name],
          username: params[:polymarket_account][:username],
          funder_address: params[:polymarket_account][:funder_address],
          encrypted_funder_key: funder_key.private_hex,
          api_key: api_creds['apiKey'],
          api_secret: api_creds['secret'],
          api_passphrase: api_creds['passphrase'],
          signature_type: PolymarketAccount::SIGNATURE_TYPE_MAGIC, # Use Magic/email (recommended, not deprecated EOA)
          status: :active  # No approval needed - account is ready immediately
        )

        redirect_to admin_polymarket_account_path(@polymarket_account),
          notice: "✅ Account created successfully! API credentials derived and account is active."
      rescue => e
        flash[:error] = "Failed to create account: #{e.message}"
        @polymarket_account = PolymarketAccount.new(permitted_params[:polymarket_account])
        render :new
      end
    end

  end
end

