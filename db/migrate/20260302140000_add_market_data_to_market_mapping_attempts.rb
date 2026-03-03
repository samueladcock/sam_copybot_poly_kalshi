class AddMarketDataToMarketMappingAttempts < ActiveRecord::Migration[7.1]
  def change
    add_column :market_mapping_attempts, :market_data, :jsonb
  end
end
