class CreatePasswordResetTokens < ActiveRecord::Migration[7.1]
  def change
    create_table :password_reset_tokens do |t|
      t.string :token
      t.references :admin_user, null: false, foreign_key: true
      t.datetime :used_at
      t.datetime :expires_at

      t.timestamps
    end
    add_index :password_reset_tokens, :token, unique: true
  end
end
