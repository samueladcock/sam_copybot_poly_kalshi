module AlchemyWebhookMethods
  extend ActiveSupport::Concern

  included do

    def polymarket_webhook?
      content.dig('type') == 'ADDRESS_ACTIVITY' && 
      content.dig('event', 'network') == 'MATIC_MAINNET'
    end
  
    # Get all activities from the webhook
    def activities
      return [] unless polymarket_webhook?
      content.dig('event', 'activity') || []
    end
  
    # Get grouped transactions (position + payment paired together)
    def transactions
      return [] unless polymarket_webhook?
      
      # Group activities by transaction hash
      activities.group_by { |a| a['hash'] }.map do |tx_hash, acts|
        {
          tx_hash: tx_hash,
          timestamp: created_at,
          position: acts.find { |a| a['category'] == 'erc1155' },
          payment: acts.find { |a| a['category'] == 'token' },
          other: acts.reject { |a| ['erc1155', 'token'].include?(a['category']) }
        }
      end
    end
  
    # Get only position changes (buys/sells)
    def position_changes
      activities.select { |a| a['category'] == 'erc1155' }.map do |activity|
        parse_position_activity(activity)
      end
    end
  
    # Get only USDC/token movements
    def token_movements
      activities.select { |a| a['category'] == 'token' }.map do |activity|
        parse_token_activity(activity)
      end
    end
  
    # Get a summary of what happened in this webhook
    def transaction_summary
      {
        webhook_id: content['webhookId'],
        created_at: content['createdAt'],
        positions_bought: positions_bought,
        positions_sold: positions_sold,
        usdc_sent: usdc_movements[:sent],
        usdc_received: usdc_movements[:received],
        total_activities: activities.count
      }
    end
  
    # Get positions bought (where wallet received shares)
    def positions_bought
      position_changes.select { |p| p[:direction] == :buy }
    end
  
    # Get positions sold (where wallet sent shares)
    def positions_sold
      position_changes.select { |p| p[:direction] == :sell }
    end
  
    # Get USDC movements summary
    def usdc_movements
      movements = token_movements.select { |t| t[:asset] == 'USDCE' || t[:asset] == 'USDC' }
      
      {
        sent: movements.select { |m| m[:direction] == :out }.sum { |m| m[:amount] },
        received: movements.select { |m| m[:direction] == :in }.sum { |m| m[:amount] },
        details: movements
      }
    end
  
    # Get the wallet address being monitored (attempts to auto-detect)
    def monitored_wallet
      @monitored_wallet ||= detect_wallet_address
    end
  
    # Format for display in views
    def formatted_summary
      return "Not a Polymarket webhook" unless polymarket_webhook?
      
      summary = []
      
      positions_bought.each do |pos|
        summary << "📈 Bought #{pos[:shares].round(2)} shares of #{pos[:market_id_short]}"
      end
      
      positions_sold.each do |pos|
        summary << "📉 Sold #{pos[:shares].round(2)} shares of #{pos[:market_id_short]}"
      end
      
      if usdc_movements[:sent] > 0
        summary << "💸 Sent $#{usdc_movements[:sent].round(2)} USDC"
      end
      
      if usdc_movements[:received] > 0
        summary << "💰 Received $#{usdc_movements[:received].round(2)} USDC"
      end
      
      summary.join("\n")
    end
  
    # Check if this is a complete trade (has both position and payment)
    def complete_trade?
      has_position = activities.any? { |a| a['category'] == 'erc1155' }
      has_payment = activities.any? { |a| a['category'] == 'token' }
      has_position && has_payment
    end
  
    # Get unique transaction hashes
    def transaction_hashes
      activities.map { |a| a['hash'] }.uniq
    end
  
    # Get the Polymarket contract address if present
    def polymarket_contract
      erc1155_activity = activities.find { |a| a['category'] == 'erc1155' }
      erc1155_activity&.dig('rawContract', 'address')
    end
  
    private
  
    # Parse ERC1155 (position) activity
    def parse_position_activity(activity)
      metadata = activity['erc1155Metadata']&.first || {}
      from = activity['fromAddress']&.downcase
      to = activity['toAddress']&.downcase
      wallet = monitored_wallet&.downcase
      
      direction = if to == wallet
        :buy
      elsif from == wallet
        :sell
      else
        :transfer
      end
      
      {
        direction: direction,
        market_id: metadata['tokenId'],
        market_id_short: metadata['tokenId']&.slice(0, 16) + '...',
        shares: hex_to_decimal(metadata['value'], 6),
        from: activity['fromAddress'],
        to: activity['toAddress'],
        tx_hash: activity['hash'],
        block_number: hex_to_decimal(activity['blockNum'], 0)
      }
    end
  
    # Parse token (USDC) activity
    def parse_token_activity(activity)
      from = activity['fromAddress']&.downcase
      to = activity['toAddress']&.downcase
      wallet = monitored_wallet&.downcase
      
      direction = if to == wallet
        :in
      elsif from == wallet
        :out
      else
        :transfer
      end
      
      {
        direction: direction,
        amount: activity['value'] || 0,
        asset: activity['asset'] || 'UNKNOWN',
        from: activity['fromAddress'],
        to: activity['toAddress'],
        tx_hash: activity['hash'],
        block_number: hex_to_decimal(activity['blockNum'], 0)
      }
    end
  
    # Convert hex string to decimal with decimals
    def hex_to_decimal(hex_string, decimals = 0)
      return 0 unless hex_string
      
      if hex_string.is_a?(String) && hex_string.start_with?('0x')
        value = hex_string.to_i(16)
        decimals > 0 ? value.to_f / (10 ** decimals) : value
      else
        hex_string.to_f
      end
    end
  
    # Attempt to detect the monitored wallet address
    def detect_wallet_address
      # Look for the address that appears most frequently as to/from
      all_addresses = activities.flat_map do |a|
        [a['fromAddress'], a['toAddress']]
      end.compact.map(&:downcase)
      
      # Return the most common address (likely your wallet)
      all_addresses.tally.max_by { |_, count| count }&.first ||
        # Fallback to hardcoded if needed
        '0x51373c6b56e4a38bf97c301efbff840fc8451556'
    end
  end

end