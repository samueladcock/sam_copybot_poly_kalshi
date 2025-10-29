ActiveAdmin.register PolymarketAccount do
  menu label: -> { inline_svg_tag('heroicons/wallet-outline.svg', class: 'w-4 h-4 mr-1') + 'Trading Accounts' }
  
  permit_params :name, :username, :funder_address
  
  # Check on-chain approval status
  member_action :check_approval, method: :post do
    begin
      approved = check_usdc_approval(resource.funder_address, resource.signer_address)
      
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
      
      # Get on-chain balance (skip CLOB API test as it returns 405)
      balances = client.get_balances
      
      if balances
        resource.update(last_connected_at: Time.current)
        usdc_balance = balances['USDC'] || '0'
        
        message = "✅ Balance Refreshed! USDC: $#{usdc_balance}"
        redirect_to admin_polymarket_account_path(resource), notice: message
      else
        redirect_to admin_polymarket_account_path(resource), alert: '❌ Failed to fetch balance'
      end
    rescue => e
      redirect_to admin_polymarket_account_path(resource), alert: "Error: #{e.message}"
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
    
    panel "Approval Instructions" do
      if !resource.approval_completed?
        div class: 'approval-instructions' do
          h3 "Setup Required"
          p "To enable trading, you need to approve the signer wallet to spend your USDC."
          
          div class: 'code-block' do
            h4 "Signer Address:"
            code resource.signer_address, style: 'word-break: break-all;'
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
                signer: resource.signer_address,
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
              const signerAddress = btn.dataset.signer;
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
                const paddedSpender = signerAddress.substring(2).padStart(64, '0');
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
                      setTimeout(() => {
                        document.getElementById('check-approval-btn').click();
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
        @polymarket_account = PolymarketAccountCreator.create(
          admin_user: current_admin_user,
          name: params[:polymarket_account][:name],
          username: params[:polymarket_account][:username],
          funder_address: params[:polymarket_account][:funder_address]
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
    def check_usdc_approval(funder_address, signer_address)
      usdc_address = '0x2791Bca1f2de4661ED88A30C99A7a9449Aa84174'
      polygon_rpc = 'https://polygon-rpc.com/'
      
      # ERC20 allowance(address owner, address spender) function
      # Function selector: 0xdd62ed3e
      function_selector = '0xdd62ed3e'
      padded_owner = funder_address.gsub(/^0x/, '').downcase.rjust(64, '0')
      padded_spender = signer_address.gsub(/^0x/, '').downcase.rjust(64, '0')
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

