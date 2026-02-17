class MergeCancelledIntoExpired < ActiveRecord::Migration[7.0]
  def up
    # SimpleTrade uses integer enum values: cancelled was 4, expired is 5
    execute "UPDATE simple_trades SET status = 5 WHERE status = 4"
  end

  def down
    # Not reversible — we can't distinguish which expired records were originally cancelled
    raise ActiveRecord::IrreversibleMigration
  end
end
