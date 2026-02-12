class AllowNullOnEnrichmentLogsApiRequestLogId < ActiveRecord::Migration[7.1]
  def change
    change_column_null :enrichment_logs, :api_request_log_id, true
  end
end
