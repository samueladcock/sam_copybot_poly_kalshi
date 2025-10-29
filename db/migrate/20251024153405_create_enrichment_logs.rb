class CreateEnrichmentLogs < ActiveRecord::Migration[7.1]
  def change
    create_table :enrichment_logs do |t|
      # References
      t.references :api_request_log, foreign_key: true, null: false
      t.references :polymarket_trade, foreign_key: true, null: true
      
      # Status and result
      t.integer :status, default: 0, null: false # enum: processing, success, failed, skipped
      t.string :result_type # "trade_created", "already_exists", "no_polymarket_activity", "no_trade_data", "error"
      t.text :reason # Explanation of why it succeeded/failed/skipped
      t.text :error_message # Error details if failed
      
      # Enrichment data
      t.jsonb :raw_enrichment_data # The complete enrichment result
      t.jsonb :extracted_data # The data we tried to save
      
      # Timing
      t.datetime :started_at
      t.datetime :completed_at
      t.decimal :duration_seconds, precision: 10, scale: 3
      
      t.timestamps
    end
    
    add_index :enrichment_logs, :status
    add_index :enrichment_logs, :result_type
    add_index :enrichment_logs, :started_at
  end
end
