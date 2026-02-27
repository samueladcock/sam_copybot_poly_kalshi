class ConvertCancelledToExpired < ActiveRecord::Migration[7.1]
  def up
    # Status 4 (cancelled) was removed from the SimpleTrade enum but some
    # records may still have this value if the earlier migration
    # (20260218120000) ran before those records were created.
    # Rails raises ArgumentError when loading a record whose integer value
    # is missing from the enum, crashing any page that loads SimpleTrades.
    execute "UPDATE simple_trades SET status = 5 WHERE status = 4"
  end

  def down
    # Not reversible — we cannot distinguish which expired records were originally cancelled
    raise ActiveRecord::IrreversibleMigration
  end
end
