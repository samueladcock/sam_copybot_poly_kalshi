class AddRetryFieldsToApiRequestLogs < ActiveRecord::Migration[7.0]
  def change
    add_column :api_request_logs, :enrichment_attempts, :integer, default: 0
    add_column :api_request_logs, :next_retry_at, :datetime
    add_column :api_request_logs, :enrichment_error, :text
    
    add_index :api_request_logs, :next_retry_at
  end
end

