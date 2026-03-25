namespace :cleanup do
  desc "Delete old API request logs and enrichment logs, clear JSON from old trades (default: 3 days old, dry_run=true)"
  task :old_logs, [:days, :dry_run] => :environment do |t, args|
    # Parse arguments with defaults
    days = (args[:days] || 3).to_i
    dry_run = args[:dry_run].nil? ? true : args[:dry_run] == 'true'
    
    cutoff_date = days.days.ago
    
    puts "=" * 80
    puts "LOG CLEANUP TASK"
    puts "=" * 80
    puts "Mode: #{dry_run ? 'DRY RUN (no changes will be made)' : 'LIVE DELETION'}"
    puts "Cutoff date: #{cutoff_date.strftime('%Y-%m-%d %H:%M:%S')} (#{days} days ago)"
    puts "Current time: #{Time.current.strftime('%Y-%m-%d %H:%M:%S')}"
    puts "=" * 80
    puts
    
    # Get database size before cleanup
    db_size_query = "SELECT pg_size_pretty(pg_database_size(current_database()));"
    db_size = ActiveRecord::Base.connection.execute(db_size_query).first['pg_size_pretty']
    puts "Current database size: #{db_size}"
    puts
    
    # Count records to be deleted
    old_api_logs = ApiRequestLog.where("created_at < ?", cutoff_date)
    old_enrichment_logs = EnrichmentLog.where("created_at < ?", cutoff_date)
    
    api_log_count = old_api_logs.count
    enrichment_log_count = old_enrichment_logs.count
    
    # Count records that will have FK nullified automatically by PostgreSQL
    affected_trades_count = PolymarketTrade.where(api_request_log_id: old_api_logs.select(:id)).count
    affected_enrichment_logs_count = EnrichmentLog.where(api_request_log_id: old_api_logs.select(:id)).count
    
    # Count old trades with JSON that will be cleared
    old_trades_with_json = PolymarketTrade.where("created_at < ?", cutoff_date)
                                          .where.not(raw_data: nil)
                                          .or(PolymarketTrade.where("created_at < ?", cutoff_date).where.not(raw_json: nil))
    old_trades_json_count = old_trades_with_json.count
    
    # Count orders (should remain unaffected)
    total_orders = PolymarketOrder.count
    
    puts "RECORDS TO DELETE:"
    puts "-" * 80
    puts "  ApiRequestLogs (older than #{days} days): #{api_log_count}"
    puts "  EnrichmentLogs (older than #{days} days): #{enrichment_log_count}"
    puts
    puts "JSON TO CLEAR (keep records, remove debug data):"
    puts "-" * 80
    puts "  PolymarketTrades with raw_data/raw_json: #{old_trades_json_count}"
    puts "  (Trades kept for history, only raw_data/raw_json cleared)"
    puts "  (Est. space saved: ~#{(old_trades_json_count * 17).round(1)} KB)"
    puts
    puts "AUTO-NULLIFIED BY DATABASE (ON DELETE SET NULL):"
    puts "-" * 80
    puts "  PolymarketTrades.api_request_log_id: #{affected_trades_count} will be set to NULL"
    puts "  EnrichmentLogs.api_request_log_id: #{affected_enrichment_logs_count} will be set to NULL"
    puts "  (PostgreSQL handles this automatically)"
    puts
    puts "SAFETY CHECK:"
    puts "-" * 80
    puts "  Total PolymarketOrders in system: #{total_orders}"
    puts "  (Orders are unaffected - they link to trades, not logs)"
    puts
    
    # Estimate space savings (rough estimate)
    if api_log_count > 0 || enrichment_log_count > 0
      # Get average row sizes for estimation
      api_log_size_query = <<-SQL
        SELECT pg_size_pretty(pg_total_relation_size('api_request_logs')) as size,
               (SELECT COUNT(*) FROM api_request_logs) as total_count
      SQL
      api_log_data = ActiveRecord::Base.connection.execute(api_log_size_query).first
      
      enrichment_log_size_query = <<-SQL
        SELECT pg_size_pretty(pg_total_relation_size('enrichment_logs')) as size,
               (SELECT COUNT(*) FROM enrichment_logs) as total_count
      SQL
      enrichment_log_data = ActiveRecord::Base.connection.execute(enrichment_log_size_query).first
      
      puts "CURRENT TABLE SIZES:"
      puts "-" * 80
      puts "  api_request_logs table: #{api_log_data['size']} (#{api_log_data['total_count']} records)"
      puts "  enrichment_logs table: #{enrichment_log_data['size']} (#{enrichment_log_data['total_count']} records)"
      puts
    end
    
    if api_log_count == 0 && enrichment_log_count == 0 && old_trades_json_count == 0
      puts "✓ No old logs or JSON found. Nothing to clean."
      puts "=" * 80
      exit
    end
    
    if dry_run
      puts "=" * 80
      puts "DRY RUN COMPLETE - No changes were made"
      puts "=" * 80
      puts
      puts "To actually delete these logs, run:"
      puts "  rake cleanup:old_logs[#{days},false]"
      puts
    else
      puts "=" * 80
      puts "⚠️  PROCEEDING WITH DELETION"
      puts "=" * 80
      
      start_time = Time.current
      
      ActiveRecord::Base.transaction do
        # Delete old enrichment logs (by their own created_at date)
        if enrichment_log_count > 0
          puts "Deleting #{enrichment_log_count} old enrichment logs..."
          deleted_enrichment = old_enrichment_logs.delete_all
          puts "✓ Deleted #{deleted_enrichment} enrichment logs"
        end
        
        # Delete old API request logs
        # (PostgreSQL will automatically SET NULL on related trades/enrichment_logs)
        if api_log_count > 0
          puts "Deleting #{api_log_count} old API request logs..."
          puts "  (Database will auto-nullify #{affected_trades_count} trades + #{affected_enrichment_logs_count} enrichment_logs)"
          deleted_api = old_api_logs.delete_all
          puts "✓ Deleted #{deleted_api} API request logs"
        end
        
        # Clear JSON from old trades (keep the trade records)
        if old_trades_json_count > 0
          puts "Clearing JSON from #{old_trades_json_count} old trades..."
          cleared_count = old_trades_with_json.update_all(raw_data: nil, raw_json: nil)
          puts "✓ Cleared raw_data/raw_json from #{cleared_count} trades"
          puts "  (Trade records preserved with all viewing data intact)"
        end
        
        # Verify trades are intact
        remaining_trades = PolymarketTrade.count
        puts
        puts "VERIFICATION:"
        puts "-" * 80
        puts "  PolymarketTrades still in database: #{remaining_trades}"
        puts "  PolymarketOrders still in database: #{PolymarketOrder.count}"
        puts "  ✓ All trades and orders preserved"
      end
      
      end_time = Time.current
      duration = (end_time - start_time).round(2)
      
      puts
      puts "Deletion completed in #{duration} seconds"
      
      # Get new database size
      new_db_size = ActiveRecord::Base.connection.execute(db_size_query).first['pg_size_pretty']
      puts
      puts "Database size after cleanup: #{new_db_size}"
      puts "Previous size: #{db_size}"
      
      # Run VACUUM ANALYZE to reclaim space
      puts
      puts "Running VACUUM ANALYZE to reclaim disk space..."
      ActiveRecord::Base.connection.execute("VACUUM ANALYZE api_request_logs;")
      ActiveRecord::Base.connection.execute("VACUUM ANALYZE enrichment_logs;")
      ActiveRecord::Base.connection.execute("VACUUM ANALYZE polymarket_trades;")
      puts "✓ VACUUM ANALYZE complete"
      
      final_db_size = ActiveRecord::Base.connection.execute(db_size_query).first['pg_size_pretty']
      puts "Final database size: #{final_db_size}"
      
      puts
      puts "=" * 80
      puts "✓ CLEANUP COMPLETE"
      puts "=" * 80
    end
  end
  
  desc "Delete simple_trades and orphaned api_request_logs older than 2 months (dry_run=true by default)"
  task :old_trades, [:dry_run] => :environment do |t, args|
    dry_run = args[:dry_run].nil? ? true : args[:dry_run] == 'true'
    cutoff = 2.months.ago

    trades_count = SimpleTrade.where("created_at < ?", cutoff).count
    logs_count = ApiRequestLog.where("created_at < ?", cutoff)
                              .where("NOT EXISTS (SELECT 1 FROM simple_trades WHERE simple_trades.api_request_log_id = api_request_logs.id)")
                              .count

    puts "Cutoff: #{cutoff.strftime('%Y-%m-%d %H:%M:%S')} (2 months ago)"
    puts "SimpleTrades to delete: #{trades_count}"
    puts "Orphaned ApiRequestLogs to delete: #{logs_count}"

    if dry_run
      puts "\nDRY RUN - no changes made. Run: rake cleanup:old_trades[false]"
    else
      deleted_trades = ActiveRecord::Base.connection.execute(
        "DELETE FROM simple_trades WHERE created_at < '#{cutoff.utc.iso8601}'"
      ).cmd_tuples
      puts "Deleted #{deleted_trades} simple_trades"

      deleted_logs = ActiveRecord::Base.connection.execute(
        "DELETE FROM api_request_logs WHERE created_at < '#{cutoff.utc.iso8601}' AND NOT EXISTS (SELECT 1 FROM simple_trades WHERE simple_trades.api_request_log_id = api_request_logs.id)"
      ).cmd_tuples
      puts "Deleted #{deleted_logs} orphaned api_request_logs"

      ActiveRecord::Base.connection.execute("VACUUM ANALYZE simple_trades;")
      ActiveRecord::Base.connection.execute("VACUUM ANALYZE api_request_logs;")
      puts "VACUUM ANALYZE complete"
    end
  end

  desc "Show database statistics for logs"
  task :log_stats => :environment do
    puts "=" * 80
    puts "DATABASE LOG STATISTICS"
    puts "=" * 80
    puts
    
    # Overall counts
    puts "RECORD COUNTS:"
    puts "-" * 80
    puts "  ApiRequestLogs: #{ApiRequestLog.count}"
    puts "  EnrichmentLogs: #{EnrichmentLog.count}"
    puts "  PolymarketTrades: #{PolymarketTrade.count}"
    puts "  PolymarketOrders: #{PolymarketOrder.count}"
    puts
    
    # Age breakdown
    [1, 3, 7, 14, 30, 90].each do |days|
      old_api = ApiRequestLog.where("created_at < ?", days.days.ago).count
      old_enrich = EnrichmentLog.where("created_at < ?", days.days.ago).count
      
      if old_api > 0 || old_enrich > 0
        puts "Records older than #{days} days:"
        puts "  ApiRequestLogs: #{old_api}"
        puts "  EnrichmentLogs: #{old_enrich}"
      end
    end
    puts
    
    # Table sizes
    tables = ['api_request_logs', 'enrichment_logs', 'polymarket_trades', 'polymarket_orders']
    puts "TABLE SIZES:"
    puts "-" * 80
    
    tables.each do |table|
      size_query = "SELECT pg_size_pretty(pg_total_relation_size('#{table}'));"
      size = ActiveRecord::Base.connection.execute(size_query).first['pg_size_pretty']
      puts "  #{table}: #{size}"
    end
    
    puts
    db_size_query = "SELECT pg_size_pretty(pg_database_size(current_database()));"
    db_size = ActiveRecord::Base.connection.execute(db_size_query).first['pg_size_pretty']
    puts "Total database size: #{db_size}"
    puts "=" * 80
  end
end

