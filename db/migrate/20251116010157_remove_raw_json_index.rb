class RemoveRawJsonIndex < ActiveRecord::Migration[7.1]
  def change
    # Remove GIN index on raw_json to prevent TOAST bloat
    # GIN indexes can cause PostgreSQL to keep JSONB data inline, causing bloat
    # This field is only used for debugging/admin viewing, doesn't need indexing
    remove_index :polymarket_trades, name: "index_polymarket_trades_on_raw_json", if_exists: true
  end
end
