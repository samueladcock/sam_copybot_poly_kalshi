class AddFillTrackingToSimpleTrades < ActiveRecord::Migration[7.1]
  def up
    # CRITICAL: Migrate existing status values BEFORE changing enum definition
    # to avoid semantic conflicts (e.g., failed=2 would become partially_filled)
    execute <<-SQL
      UPDATE simple_trades
      SET status = 7
      WHERE status = 3;  -- skipped: 3 → 7

      UPDATE simple_trades
      SET status = 6
      WHERE status = 2;  -- failed: 2 → 6

      -- pending=0 and placed=1 (now 'open') stay the same
    SQL

    # Add fill-tracking fields
    add_column :simple_trades, :order_id, :string
    add_column :simple_trades, :filled_size, :decimal, precision: 20, scale: 6, default: 0.0
    add_column :simple_trades, :avg_fill_price, :decimal, precision: 10, scale: 6
    add_column :simple_trades, :last_response, :jsonb
    add_column :simple_trades, :last_checked_at, :datetime

    # Add indexes for performance
    add_index :simple_trades, :order_id
    add_index :simple_trades, :last_checked_at
  end

  def down
    # Remove indexes
    remove_index :simple_trades, :order_id
    remove_index :simple_trades, :last_checked_at

    # Remove columns
    remove_column :simple_trades, :order_id
    remove_column :simple_trades, :filled_size
    remove_column :simple_trades, :avg_fill_price
    remove_column :simple_trades, :last_response
    remove_column :simple_trades, :last_checked_at

    # Revert status values to old enum mapping
    execute <<-SQL
      UPDATE simple_trades
      SET status = 3
      WHERE status = 7;  -- skipped: 7 → 3

      UPDATE simple_trades
      SET status = 2
      WHERE status = 6;  -- failed: 6 → 2
    SQL
  end
end
