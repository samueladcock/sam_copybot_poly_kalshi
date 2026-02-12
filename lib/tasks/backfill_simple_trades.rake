namespace :simple_trades do
  desc "Backfill existing SimpleTrades with correct fill data and status from API. Use ADMIN_USER_ID=123 to filter by admin user."
  task backfill: :environment do
    puts "Starting SimpleTrade backfill..."

    # Find all trades with order_id that might need updating
    trades = SimpleTrade.where.not(order_id: nil)

    # Filter by admin_user_id if specified
    if ENV['ADMIN_USER_ID'].present?
      admin_user_id = ENV['ADMIN_USER_ID'].to_i
      admin_user = AdminUser.find_by(id: admin_user_id)
      if admin_user
        puts "Filtering by admin_user: #{admin_user.email} (ID: #{admin_user_id})"
        trades = trades.where(admin_user_id: admin_user_id)
      else
        puts "ERROR: AdminUser with ID #{admin_user_id} not found"
        exit 1
      end
    end
    total = trades.count
    updated = 0
    skipped = 0
    no_data = 0
    errors = 0

    puts "Found #{total} trades with order_id to process"

    trades.find_each.with_index do |trade, index|
      print "\rProcessing #{index + 1}/#{total}..."

      begin
        unless trade.copybot_watcher&.polymarket_account
          skipped += 1
          next
        end

        account = trade.copybot_watcher.polymarket_account
        client = PolymarketClobClient.new(account: account)

        # Track what we got from API
        api_filled_size = nil
        got_api_data = false

        # Try to get order directly
        resp = client.get_order(trade.order_id)

        if resp && resp['size_matched'].present?
          api_filled_size = resp['size_matched'].to_f
          got_api_data = true
        end

        # Also check trades endpoint for more accurate fill data
        begin
          trades_data = client.get_trades(asset_id: trade.clob_token_id) || []
          matching_trades = trades_data.select do |t|
            t['taker_order_id'] == trade.order_id ||
              (t['maker_orders'] || []).any? { |m| m['order_id'] == trade.order_id }
          end

          if matching_trades.any?
            total_filled = matching_trades.sum { |t| t['size'].to_f }

            # Only use if we got actual fill data
            if total_filled > 0
              api_filled_size = total_filled
              got_api_data = true
            end
          end
        rescue => e
          # Continue with order response data if trades fetch fails
        end

        # Skip if we didn't get any data from API
        unless got_api_data
          no_data += 1
          next
        end

        # Only proceed if we have confirmed fills from API
        if api_filled_size.nil? || api_filled_size <= 0
          skipped += 1
          next
        end

        # Calculate filled value: filled_size * price
        filled_value = nil
        if api_filled_size > 0 && trade.price && trade.price > 0
          filled_value = (api_filled_size * trade.price).round(6)
        end

        # Determine correct status based on confirmed fills
        original_size = trade.size.to_f

        new_status = if api_filled_size >= original_size
          :filled
        elsif api_filled_size > 0
          :partially_filled
        else
          nil # Don't change status if no fills
        end

        # Build changes - only include confirmed data
        changes = {}

        # Update filled_size if API shows different value
        if api_filled_size > 0 && api_filled_size != trade.filled_size.to_f
          changes[:filled_size] = api_filled_size
        end

        # Update amount_usdc only if we have confirmed filled value
        if filled_value && filled_value > 0 && filled_value != trade.amount_usdc.to_f
          changes[:amount_usdc] = filled_value
        end

        # Update status only if we determined a new one based on fills
        if new_status && new_status.to_s != trade.status.to_s
          changes[:status] = new_status
        end

        if changes.any?
          trade.update!(changes)
          updated += 1
        else
          skipped += 1
        end

      rescue => e
        errors += 1
        puts "\nError processing trade ##{trade.id}: #{e.message}"
      end

      # Rate limiting
      sleep(0.1)
    end

    puts "\n\nBackfill complete!"
    puts "  Total:   #{total}"
    puts "  Updated: #{updated}"
    puts "  Skipped: #{skipped}"
    puts "  No API data: #{no_data}"
    puts "  Errors:  #{errors}"
  end

  desc "Dry run - show what would be updated without making changes. Use ADMIN_USER_ID=123 to filter by admin user."
  task backfill_dry_run: :environment do
    puts "Starting SimpleTrade backfill DRY RUN..."
    puts "Only showing trades where we get confirmed fill data from API\n\n"

    trades = SimpleTrade.where.not(order_id: nil)

    # Filter by admin_user_id if specified
    if ENV['ADMIN_USER_ID'].present?
      admin_user_id = ENV['ADMIN_USER_ID'].to_i
      admin_user = AdminUser.find_by(id: admin_user_id)
      if admin_user
        puts "Filtering by admin_user: #{admin_user.email} (ID: #{admin_user_id})"
        trades = trades.where(admin_user_id: admin_user_id)
      else
        puts "ERROR: AdminUser with ID #{admin_user_id} not found"
        exit 1
      end
    end
    total = trades.count
    would_update = 0
    no_data = 0

    puts "Found #{total} trades with order_id to check"

    trades.find_each.with_index do |trade, index|
      print "\rChecking #{index + 1}/#{total}..."

      begin
        unless trade.copybot_watcher&.polymarket_account
          next
        end

        account = trade.copybot_watcher.polymarket_account
        client = PolymarketClobClient.new(account: account)

        api_filled_size = nil
        got_api_data = false

        resp = client.get_order(trade.order_id)

        if resp && resp['size_matched'].present?
          api_filled_size = resp['size_matched'].to_f
          got_api_data = true
        end

        begin
          trades_data = client.get_trades(asset_id: trade.clob_token_id) || []
          matching_trades = trades_data.select do |t|
            t['taker_order_id'] == trade.order_id ||
              (t['maker_orders'] || []).any? { |m| m['order_id'] == trade.order_id }
          end

          if matching_trades.any?
            total_filled = matching_trades.sum { |t| t['size'].to_f }

            if total_filled > 0
              api_filled_size = total_filled
              got_api_data = true
            end
          end
        rescue => e
          # Continue
        end

        unless got_api_data
          no_data += 1
          next
        end

        if api_filled_size.nil? || api_filled_size <= 0
          next
        end

        filled_value = nil
        if api_filled_size > 0 && trade.price && trade.price > 0
          filled_value = (api_filled_size * trade.price).round(6)
        end

        original_size = trade.size.to_f

        new_status = if api_filled_size >= original_size
          :filled
        elsif api_filled_size > 0
          :partially_filled
        else
          nil
        end

        # Check for changes
        changes = []

        if api_filled_size > 0 && api_filled_size != trade.filled_size.to_f
          changes << "filled_size: #{trade.filled_size} -> #{api_filled_size}"
        end

        if filled_value && filled_value > 0 && filled_value != trade.amount_usdc.to_f
          changes << "amount_usdc: #{trade.amount_usdc} -> #{filled_value}"
        end

        if new_status && new_status.to_s != trade.status.to_s
          changes << "status: #{trade.status} -> #{new_status}"
        end

        if changes.any?
          would_update += 1
          puts "\n\nTrade ##{trade.id} would be updated:"
          puts "  Current: size=#{trade.size}, price=#{trade.price}, filled=#{trade.filled_size}, status=#{trade.status}"
          puts "  API data: filled=#{api_filled_size}"
          puts "  Calculated filled_value: #{filled_value}"
          changes.each { |c| puts "  - #{c}" }
        end

      rescue => e
        puts "\nError checking trade ##{trade.id}: #{e.message}"
      end

      sleep(0.1)
    end

    puts "\n\nDry run complete!"
    puts "  Total:        #{total}"
    puts "  Would update: #{would_update}"
    puts "  No API data:  #{no_data}"
  end
end
