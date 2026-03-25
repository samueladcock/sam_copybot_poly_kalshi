class DeleteOldSimpleTradesAndApiRequestLogs < ActiveRecord::Migration[7.1]
  def up
    cutoff = 2.months.ago

    say "Deleting simple_trades and api_request_logs older than #{cutoff}..."

    # Step 1: Delete old simple_trades
    # DB-level on_delete: :nullify handles:
    #   - parent_trade_id on newer retry simple_trades (self-referential)
    #   - simple_trade_id on market_mapping_attempts
    deleted_trades = execute(<<-SQL.squish).cmd_tuples
      DELETE FROM simple_trades
      WHERE created_at < '#{cutoff.utc.iso8601}'
    SQL
    say "Deleted #{deleted_trades} simple_trades"

    # Step 2: Delete orphaned api_request_logs (older than 3 months with no remaining simple_trades)
    # Must check for remaining references because simple_trades FK has no on_delete (RESTRICT).
    # DB-level on_delete: :nullify handles:
    #   - api_request_log_id on enrichment_logs
    #   - api_request_log_id on polymarket_trades
    deleted_logs = execute(<<-SQL.squish).cmd_tuples
      DELETE FROM api_request_logs
      WHERE created_at < '#{cutoff.utc.iso8601}'
        AND NOT EXISTS (
          SELECT 1 FROM simple_trades
          WHERE simple_trades.api_request_log_id = api_request_logs.id
        )
    SQL
    say "Deleted #{deleted_logs} orphaned api_request_logs"
  end

  def down
    say "This migration is irreversible (data deletion)", true
    raise ActiveRecord::IrreversibleMigration
  end
end
