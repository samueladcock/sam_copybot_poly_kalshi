class AddAdminUserToEnrichmentLogs < ActiveRecord::Migration[7.1]
  def change
    add_reference :enrichment_logs, :admin_user, null: true, foreign_key: true, index: true
  end
end
