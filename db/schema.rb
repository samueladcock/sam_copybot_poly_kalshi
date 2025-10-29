# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[7.1].define(version: 2025_10_26_065652) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "plpgsql"

  create_table "active_admin_comments", force: :cascade do |t|
    t.string "namespace"
    t.text "body"
    t.string "resource_type"
    t.bigint "resource_id"
    t.string "author_type"
    t.bigint "author_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["author_type", "author_id"], name: "index_active_admin_comments_on_author"
    t.index ["namespace"], name: "index_active_admin_comments_on_namespace"
    t.index ["resource_type", "resource_id"], name: "index_active_admin_comments_on_resource"
  end

  create_table "active_storage_attachments", force: :cascade do |t|
    t.string "name", null: false
    t.string "record_type", null: false
    t.bigint "record_id", null: false
    t.bigint "blob_id", null: false
    t.datetime "created_at", null: false
    t.index ["blob_id"], name: "index_active_storage_attachments_on_blob_id"
    t.index ["record_type", "record_id", "name", "blob_id"], name: "index_active_storage_attachments_uniqueness", unique: true
  end

  create_table "active_storage_blobs", force: :cascade do |t|
    t.string "key", null: false
    t.string "filename", null: false
    t.string "content_type"
    t.text "metadata"
    t.string "service_name", null: false
    t.bigint "byte_size", null: false
    t.string "checksum"
    t.datetime "created_at", null: false
    t.index ["key"], name: "index_active_storage_blobs_on_key", unique: true
  end

  create_table "active_storage_variant_records", force: :cascade do |t|
    t.bigint "blob_id", null: false
    t.string "variation_digest", null: false
    t.index ["blob_id", "variation_digest"], name: "index_active_storage_variant_records_uniqueness", unique: true
  end

  create_table "admin_users", force: :cascade do |t|
    t.string "email", default: "", null: false
    t.string "encrypted_password", default: "", null: false
    t.string "reset_password_token"
    t.datetime "reset_password_sent_at"
    t.datetime "remember_created_at"
    t.string "first_name"
    t.string "last_name"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["email"], name: "index_admin_users_on_email", unique: true
    t.index ["reset_password_token"], name: "index_admin_users_on_reset_password_token", unique: true
  end

  create_table "api_request_logs", force: :cascade do |t|
    t.string "kind"
    t.text "url"
    t.jsonb "content"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "enrichment_attempts", default: 0
    t.datetime "next_retry_at"
    t.text "enrichment_error"
    t.index ["next_retry_at"], name: "index_api_request_logs_on_next_retry_at"
  end

  create_table "categories", force: :cascade do |t|
    t.text "title"
    t.text "description"
    t.integer "user_id"
    t.boolean "is_draft"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
  end

  create_table "enrichment_logs", force: :cascade do |t|
    t.bigint "api_request_log_id", null: false
    t.bigint "polymarket_trade_id"
    t.integer "status", default: 0, null: false
    t.string "result_type"
    t.text "reason"
    t.text "error_message"
    t.jsonb "raw_enrichment_data"
    t.jsonb "extracted_data"
    t.datetime "started_at"
    t.datetime "completed_at"
    t.decimal "duration_seconds", precision: 10, scale: 3
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["api_request_log_id"], name: "index_enrichment_logs_on_api_request_log_id"
    t.index ["polymarket_trade_id"], name: "index_enrichment_logs_on_polymarket_trade_id"
    t.index ["result_type"], name: "index_enrichment_logs_on_result_type"
    t.index ["started_at"], name: "index_enrichment_logs_on_started_at"
    t.index ["status"], name: "index_enrichment_logs_on_status"
  end

  create_table "message_templates", force: :cascade do |t|
    t.text "identifier"
    t.text "subject"
    t.text "body"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
  end

  create_table "polymarket_accounts", force: :cascade do |t|
    t.bigint "admin_user_id", null: false
    t.string "name"
    t.string "username"
    t.string "signer_address", null: false
    t.string "funder_address", null: false
    t.text "encrypted_signer_key", null: false
    t.string "api_key", null: false
    t.string "api_secret", null: false
    t.string "api_passphrase", null: false
    t.boolean "approval_completed", default: false
    t.datetime "approved_at"
    t.integer "signature_type", default: 0
    t.datetime "last_connected_at"
    t.integer "status", default: 0
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["admin_user_id"], name: "index_polymarket_accounts_on_admin_user_id"
    t.index ["funder_address"], name: "index_polymarket_accounts_on_funder_address"
    t.index ["signer_address"], name: "index_polymarket_accounts_on_signer_address", unique: true
    t.index ["status"], name: "index_polymarket_accounts_on_status"
  end

  create_table "polymarket_trades", force: :cascade do |t|
    t.bigint "api_request_log_id"
    t.bigint "wallet_id"
    t.string "transaction_hash", null: false
    t.string "block_number"
    t.string "trade_type"
    t.string "side"
    t.decimal "amount_usdc", precision: 20, scale: 6
    t.decimal "price", precision: 20, scale: 10
    t.decimal "size", precision: 20, scale: 6
    t.integer "timestamp"
    t.string "market_title"
    t.string "outcome"
    t.string "slug"
    t.string "event_slug"
    t.integer "outcome_index"
    t.string "condition_id"
    t.string "asset"
    t.string "token_id"
    t.string "token_amount_hex"
    t.decimal "shares", precision: 20, scale: 6
    t.string "user_address"
    t.string "proxy_wallet"
    t.string "icon_url"
    t.jsonb "raw_data"
    t.datetime "transaction_occurred_at"
    t.datetime "webhook_received_at"
    t.datetime "enriched_at"
    t.integer "status", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "event_title"
    t.datetime "event_start_time"
    t.datetime "event_end_time"
    t.string "game_id"
    t.jsonb "raw_json"
    t.string "category"
    t.text "description"
    t.index ["api_request_log_id"], name: "index_polymarket_trades_on_api_request_log_id"
    t.index ["condition_id"], name: "index_polymarket_trades_on_condition_id"
    t.index ["event_start_time"], name: "index_polymarket_trades_on_event_start_time"
    t.index ["game_id"], name: "index_polymarket_trades_on_game_id"
    t.index ["proxy_wallet"], name: "index_polymarket_trades_on_proxy_wallet"
    t.index ["raw_json"], name: "index_polymarket_trades_on_raw_json", using: :gin
    t.index ["status"], name: "index_polymarket_trades_on_status"
    t.index ["transaction_hash"], name: "index_polymarket_trades_on_transaction_hash"
    t.index ["user_address"], name: "index_polymarket_trades_on_user_address"
    t.index ["wallet_id"], name: "index_polymarket_trades_on_wallet_id"
  end

  create_table "users", force: :cascade do |t|
    t.string "email", default: "", null: false
    t.string "encrypted_password", default: "", null: false
    t.string "reset_password_token"
    t.datetime "reset_password_sent_at"
    t.datetime "remember_created_at"
    t.integer "sign_in_count", default: 0, null: false
    t.datetime "current_sign_in_at"
    t.datetime "last_sign_in_at"
    t.string "current_sign_in_ip"
    t.string "last_sign_in_ip"
    t.text "first_name"
    t.text "last_name"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "auth_token"
    t.index ["auth_token"], name: "index_users_on_auth_token", unique: true
    t.index ["email"], name: "index_users_on_email", unique: true
    t.index ["reset_password_token"], name: "index_users_on_reset_password_token", unique: true
  end

  create_table "wallets", force: :cascade do |t|
    t.text "label"
    t.text "address"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.text "note"
    t.text "polymarket_username"
  end

  add_foreign_key "active_storage_attachments", "active_storage_blobs", column: "blob_id"
  add_foreign_key "active_storage_variant_records", "active_storage_blobs", column: "blob_id"
  add_foreign_key "enrichment_logs", "api_request_logs"
  add_foreign_key "enrichment_logs", "polymarket_trades"
  add_foreign_key "polymarket_accounts", "admin_users"
  add_foreign_key "polymarket_trades", "api_request_logs"
  add_foreign_key "polymarket_trades", "wallets"
end
