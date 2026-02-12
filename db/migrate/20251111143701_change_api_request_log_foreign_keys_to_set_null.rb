class ChangeApiRequestLogForeignKeysToSetNull < ActiveRecord::Migration[7.1]
  def up
    # Remove old foreign key constraints
    remove_foreign_key :enrichment_logs, :api_request_logs, if_exists: true
    remove_foreign_key :polymarket_trades, :api_request_logs, if_exists: true
    
    # Add new foreign keys with ON DELETE SET NULL
    add_foreign_key :enrichment_logs, :api_request_logs, on_delete: :nullify
    add_foreign_key :polymarket_trades, :api_request_logs, on_delete: :nullify
  end

  def down
    # Revert to original behavior (NO ACTION)
    remove_foreign_key :enrichment_logs, :api_request_logs, if_exists: true
    remove_foreign_key :polymarket_trades, :api_request_logs, if_exists: true
    
    add_foreign_key :enrichment_logs, :api_request_logs
    add_foreign_key :polymarket_trades, :api_request_logs
  end
end
