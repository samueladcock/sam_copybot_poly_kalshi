ActiveAdmin.register PolymarketAccount do
  menu label: -> { inline_svg_tag('heroicons/wallet-outline.svg', class: 'w-4 h-4 mr-1') + 'Trading Accounts' }
  
  permit_params :name, :username, :funder_address
  
  # Check on-chain approval status
  member_action :check_approval, method: :post do
    begin
      # ⭐ Check if funder approved the EXCHANGE CONTRACT (not signer)
      approved = check_usdc_approval(
        resource.funder_address, 
        PolymarketClobClient::EXCHANGE_CONTRACT  # ⭐ Changed this
      )
      
      if approved
        resource.update!(approval_completed: true, approved_at: Time.current, status: :active)
        redirect_to admin_polymarket_account_path(resource), notice: '✅ Approval confirmed on-chain! Account is now active.'
      else
        redirect_to admin_polymarket_account_path(resource), alert: '⚠️ No approval found on-chain yet. Please complete the approval transaction.'
      end
    rescue => e
      redirect_to admin_polymarket_account_path(resource), alert: "Error checking approval: #{e.message}"
    end
  end

  
  # Mark approval as complete (manual override)
  member_action :mark_approved, method: :post do
    resource.update!(approval_completed: true, approved_at: Time.current, status: :active)
    redirect_to admin_polymarket_account_path(resource), notice: 'Account marked as approved!'
  end
  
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
      redirect_to admin_polymarket_account_path(resource), 
        alert: "❌ Connection test failed: #{e.message}"
    end
  end
  
  # Test place bet
  member_action :test_place_bet, method: :post do
    begin
      client = PolymarketClobClient.new(account: resource)
      
      token_id = params[:token_id]
      side = params[:side]
      price = params[:price].to_f
      size = params[:size].to_f
      
      result = client.place_bet(
        token_id: token_id,
        side: side,
        price: price,
        size: size
      )
      
      redirect_to admin_polymarket_account_path(resource), 
        notice: "✅ Order placed successfully! Order ID: #{result['orderID']}"
    rescue => e
      redirect_to admin_polymarket_account_path(resource), 
        alert: "❌ Order failed: #{e.message}"
    end
  end
  
  index do
    selectable_column
    id_column
    column :admin_user
    column :name
    column :username
    column :signer_address do |a|
      code a.signer_address[0..9] + '...'
    end
    column :status do |a|
      status_tag a.status
    end
    column :approval_completed do |a|
      status_tag(a.approval_completed? ? 'Yes' : 'No', class: a.approval_completed? ? 'ok' : 'warning')
    end
    actions defaults: true do |account|
      if account.pending? && !account.approval_completed?
        link_to 'Mark Approved', mark_approved_admin_polymarket_account_path(account), 
          method: :post, class: 'button'
      end
    end
  end
  
  show do
    attributes_table do
      row :id
      row :admin_user
      row :name
      row :username
      row :signer_address do |a|
        code a.signer_address
      end
      row :funder_address do |a|
        code a.funder_address
      end
      row :status
      row :approval_completed
      row :approved_at
      row :last_connected_at
      row :created_at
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
        trades = PolymarketTrade.order(created_at: :desc).limit(20)
        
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
    
    panel "Approval Instructions" do
      if !resource.approval_completed?
        div class: 'approval-instructions' do
          h3 "Setup Required"
          p "To enable trading, you need to approve the Polymarket Exchange contract to spend your USDC."
          
          div class: 'code-block' do
            h4 "Exchange Contract:"
            code PolymarketClobClient::EXCHANGE_CONTRACT, style: 'word-break: break-all;'
            br
            h4 "Your Wallet (Funder):"
            code resource.funder_address, style: 'word-break: break-all;'
          end
          
          div style: 'margin: 20px 0;' do
            button 'Approve with MetaMask', 
              id: 'approve-usdc-btn',
              class: 'button',
              type: 'button',
              data: {
                exchange: PolymarketClobClient::EXCHANGE_CONTRACT,  # ⭐ Changed this
                funder: resource.funder_address
              }
          end
          
          div style: 'margin: 20px 0;' do
            p strong "After approval transaction confirms:"
            link_to 'Check Approval (Auto-Verify)', check_approval_admin_polymarket_account_path(resource),
              method: :post, class: 'button', id: 'check-approval-btn', style: 'margin-left: 10px;'
            text_node " or "
            link_to 'Mark as Approved (Manual)', mark_approved_admin_polymarket_account_path(resource),
              method: :post, class: 'button'
          end
          
          div id: 'approval-status', style: 'margin: 10px 0; padding: 10px; display: none;'
        end
        
        script do
          raw %{
            const USDC_ADDRESS = '0x2791Bca1f2de4661ED88A30C99A7a9449Aa84174'; // Polygon USDC
            const CHAIN_ID = 137; // Polygon
            
            document.getElementById('approve-usdc-btn').addEventListener('click', async () => {
              const btn = document.getElementById('approve-usdc-btn');
              const statusDiv = document.getElementById('approval-status');
              const exchangeAddress = btn.dataset.exchange;  // ⭐ Changed this
              const funderAddress = btn.dataset.funder;
              
              try {
                // Check if MetaMask is installed
                if (typeof window.ethereum === 'undefined') {
                  statusDiv.style.display = 'block';
                  statusDiv.style.background = '#fee';
                  statusDiv.innerHTML = '❌ MetaMask not found. Please install MetaMask extension.';
                  return;
                }
                
                statusDiv.style.display = 'block';
                statusDiv.style.background = '#fef3cd';
                statusDiv.innerHTML = '⏳ Requesting MetaMask connection...';
                
                // Request account access
                const accounts = await window.ethereum.request({ method: 'eth_requestAccounts' });
                
                // Check if correct account is connected
                if (accounts[0].toLowerCase() !== funderAddress.toLowerCase()) {
                  statusDiv.innerHTML = `⚠️ Wrong account connected. Please switch to ${funderAddress} in MetaMask.`;
                  return;
                }
                
                // Check if on Polygon network
                const chainId = await window.ethereum.request({ method: 'eth_chainId' });
                if (parseInt(chainId, 16) !== CHAIN_ID) {
                  statusDiv.innerHTML = '⏳ Switching to Polygon network...';
                  try {
                    await window.ethereum.request({
                      method: 'wallet_switchEthereumChain',
                      params: [{ chainId: '0x89' }], // 137 in hex
                    });
                  } catch (switchError) {
                    // This error code indicates that the chain has not been added to MetaMask
                    if (switchError.code === 4902) {
                      await window.ethereum.request({
                        method: 'wallet_addEthereumChain',
                        params: [{
                          chainId: '0x89',
                          chainName: 'Polygon Mainnet',
                          nativeCurrency: { name: 'MATIC', symbol: 'MATIC', decimals: 18 },
                          rpcUrls: ['https://polygon-rpc.com/'],
                          blockExplorerUrls: ['https://polygonscan.com/']
                        }]
                      });
                    } else {
                      throw switchError;
                    }
                  }
                }
                
                // Encode approve function call
                // approve(address spender, uint256 amount)
                // Function selector: 0x095ea7b3
                const functionSelector = '0x095ea7b3';
                const paddedSpender = exchangeAddress.substring(2).padStart(64, '0');  // ⭐ Using exchange now
                const maxAmount = 'f'.repeat(64); // Max uint256 for unlimited approval
                const data = functionSelector + paddedSpender + maxAmount;
                
                statusDiv.innerHTML = '⏳ Waiting for transaction approval in MetaMask...';
                
                // Send transaction
                const txHash = await window.ethereum.request({
                  method: 'eth_sendTransaction',
                  params: [{
                    from: funderAddress,
                    to: USDC_ADDRESS,
                    data: data,
                    value: '0x0'
                  }]
                });
                
                statusDiv.style.background = '#d1ecf1';
                statusDiv.innerHTML = `
                  ✅ Transaction submitted!<br>
                  Hash: <code>${txHash}</code><br>
                  <a href="https://polygonscan.com/tx/${txHash}" target="_blank">View on Polygonscan</a><br>
                  <br>
                  ⏳ Waiting for confirmation... (usually ~5 seconds)
                `;
                
                // Wait for transaction confirmation
                const checkConfirmation = setInterval(async () => {
                  const receipt = await window.ethereum.request({
                    method: 'eth_getTransactionReceipt',
                    params: [txHash]
                  });
                  
                  if (receipt) {
                    clearInterval(checkConfirmation);
                    if (receipt.status === '0x1') {
                      statusDiv.style.background = '#d4edda';
                      statusDiv.innerHTML = `
                        ✅ Approval confirmed!<br>
                        <a href="https://polygonscan.com/tx/${txHash}" target="_blank">View on Polygonscan</a><br>
                        <br>
                        ⏳ Auto-verifying approval...
                      `;
                      
                      // Automatically trigger approval check after confirmation
                      setTimeout(async () => {
                        try {
                          const response = await fetch('#{check_approval_admin_polymarket_account_path(resource)}', {
                            method: 'POST',
                            headers: {
                              'X-CSRF-Token': document.querySelector('meta[name="csrf-token"]').content,
                              'Accept': 'text/html'
                            }
                          });
                          
                          if (response.ok) {
                            // Reload the page to show updated approval status
                            window.location.reload();
                          } else {
                            statusDiv.innerHTML += '<br>⚠️ Auto-verification failed. Please click "Check Approval" manually.';
                          }
                        } catch (error) {
                          console.error('Auto-verification error:', error);
                          statusDiv.innerHTML += '<br>⚠️ Auto-verification failed. Please click "Check Approval" manually.';
                        }
                      }, 2000);
                    } else {
                      statusDiv.style.background = '#fee';
                      statusDiv.innerHTML = '❌ Transaction failed. Please try again.';
                    }
                  }
                }, 2000);
                
              } catch (error) {
                console.error(error);
                statusDiv.style.display = 'block';
                statusDiv.style.background = '#fee';
                
                if (error.code === 4001) {
                  statusDiv.innerHTML = '❌ Transaction rejected by user.';
                } else {
                  statusDiv.innerHTML = `❌ Error: ${error.message}`;
                }
              }
            });
          }
        end
      else
        div class: 'success-message' do
          status_tag 'Approved', class: 'ok'
          p "This account is ready to trade!"
          
          link_to 'Test Connection', test_connection_admin_polymarket_account_path(resource),
            method: :post, class: 'button'
        end
      end
    end
  end
  
  form do |f|
    f.inputs 'Account Details' do
      f.input :name, hint: 'Friendly name (e.g., "Main Trading Account")'
      f.input :username, hint: 'Polymarket username (optional)'
      f.input :funder_address, 
        hint: 'Your wallet address with USDC (e.g., MetaMask address)'
    end
    f.actions
  end
  
  controller do
    def create
      begin
        signer = ::Eth::Key.new
        @polymarket_account = PolymarketAccount.create!(
          admin_user: current_admin_user,
          name: params[:polymarket_account][:name],
          username: params[:polymarket_account][:username],
          funder_address: params[:polymarket_account][:funder_address],
          signer_address: signer.address.to_s,
          encrypted_signer_key: signer.private_hex
        )
        
        redirect_to admin_polymarket_account_path(@polymarket_account),
          notice: "Account created! Signer: #{@polymarket_account.signer_address}"
      rescue => e
        flash[:error] = "Failed to create account: #{e.message}"
        @polymarket_account = PolymarketAccount.new(permitted_params[:polymarket_account])
        render :new
      end
    end
    
    private
    
    # Check if USDC approval exists on-chain
    # ⭐ Updated to check Exchange contract approval
    def check_usdc_approval(funder_address, spender_address)
      usdc_address = '0x2791Bca1f2de4661ED88A30C99A7a9449Aa84174'
      polygon_rpc = 'https://polygon-rpc.com/'
      
      # ERC20 allowance(address owner, address spender) function
      # Function selector: 0xdd62ed3e
      function_selector = '0xdd62ed3e'
      padded_owner = funder_address.gsub(/^0x/, '').downcase.rjust(64, '0')
      padded_spender = spender_address.gsub(/^0x/, '').downcase.rjust(64, '0')
      data = function_selector + padded_owner + padded_spender
      
      # Call the contract
      response = HTTParty.post(
        polygon_rpc,
        headers: { 'Content-Type' => 'application/json' },
        body: {
          jsonrpc: '2.0',
          method: 'eth_call',
          params: [
            {
              to: usdc_address,
              data: data
            },
            'latest'
          ],
          id: 1
        }.to_json
      )
      
      if response.success? && response['result']
        allowance = response['result'].to_i(16)
        Rails.logger.info("USDC Allowance for #{spender_address}: #{allowance / 1_000_000.0} USDC")
        # Check if allowance is greater than 1 USDC (1000000 in 6 decimals)
        allowance > 1_000_000
      else
        Rails.logger.error("Failed to check approval: #{response.body}")
        false
      end
    rescue => e
      Rails.logger.error("Error checking USDC approval: #{e.message}")
      false
    end

  end
end

