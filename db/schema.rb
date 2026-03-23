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

ActiveRecord::Schema[7.1].define(version: 2026_03_23_044223) do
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
    t.integer "role", default: 0, null: false
    t.boolean "test_mode", default: false, null: false
    t.index ["email"], name: "index_admin_users_on_email", unique: true
    t.index ["reset_password_token"], name: "index_admin_users_on_reset_password_token", unique: true
    t.index ["role"], name: "index_admin_users_on_role"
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
    t.bigint "admin_user_id"
    t.index ["admin_user_id"], name: "index_api_request_logs_on_admin_user_id"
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

  create_table "copybot_watchers", force: :cascade do |t|
    t.bigint "polymarket_account_id"
    t.string "source_wallet_address", null: false
    t.string "trade_type_filter", default: "both", null: false
    t.string "copy_size_mode", default: "percent", null: false
    t.decimal "copy_size_value", precision: 20, scale: 6, default: "100.0", null: false
    t.integer "max_slippage_cents_buy"
    t.integer "max_slippage_cents_sell"
    t.integer "expire_minutes_before_event_start"
    t.integer "fallback_ttl_minutes"
    t.boolean "enabled", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "min_usdc_cents"
    t.integer "max_usdc_cents"
    t.integer "fallback_expire_minutes_when_event_past"
    t.integer "skip_if_event_starts_within_minutes"
    t.boolean "skip_if_event_live", default: false, null: false
    t.boolean "skip_if_event_upcoming", default: false, null: false
    t.decimal "max_position_value", precision: 10, scale: 2
    t.integer "max_days_until_event_start"
    t.boolean "skip_if_event_start_time_unknown", default: false, null: false
    t.boolean "use_game_start_as_expiry", default: false, null: false
    t.string "order_execution_type", default: "limit", null: false
    t.string "execution_platform", default: "polymarket", null: false
    t.integer "market_order_retry_interval_seconds"
    t.integer "market_order_max_retry_attempts"
    t.bigint "kalshi_account_id"
    t.index ["execution_platform"], name: "index_copybot_watchers_on_execution_platform"
    t.index ["kalshi_account_id"], name: "index_copybot_watchers_on_kalshi_account_id"
    t.index ["polymarket_account_id"], name: "index_copybot_watchers_on_polymarket_account_id"
    t.index ["source_wallet_address"], name: "index_copybot_watchers_on_source_wallet_address"
  end

  create_table "delayed_jobs", force: :cascade do |t|
    t.integer "priority", default: 0, null: false
    t.integer "attempts", default: 0, null: false
    t.text "handler", null: false
    t.text "last_error"
    t.datetime "run_at"
    t.datetime "locked_at"
    t.datetime "failed_at"
    t.string "locked_by"
    t.string "queue"
    t.datetime "created_at"
    t.datetime "updated_at"
    t.index ["priority", "run_at"], name: "delayed_jobs_priority"
  end

  create_table "enrichment_logs", force: :cascade do |t|
    t.bigint "api_request_log_id"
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
    t.bigint "admin_user_id"
    t.index ["admin_user_id"], name: "index_enrichment_logs_on_admin_user_id"
    t.index ["api_request_log_id"], name: "index_enrichment_logs_on_api_request_log_id"
    t.index ["polymarket_trade_id"], name: "index_enrichment_logs_on_polymarket_trade_id"
    t.index ["result_type"], name: "index_enrichment_logs_on_result_type"
    t.index ["started_at"], name: "index_enrichment_logs_on_started_at"
    t.index ["status"], name: "index_enrichment_logs_on_status"
  end

  create_table "kalshi_accounts", force: :cascade do |t|
    t.bigint "admin_user_id", null: false
    t.string "name"
    t.string "api_key", null: false
    t.text "encrypted_private_key", null: false
    t.integer "status", default: 0, null: false
    t.datetime "last_connected_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "environment", default: "production", null: false
    t.index ["admin_user_id"], name: "index_kalshi_accounts_on_admin_user_id"
    t.index ["status"], name: "index_kalshi_accounts_on_status"
  end

  create_table "market_mapping_attempts", force: :cascade do |t|
    t.string "poly_condition_id"
    t.string "poly_market_title"
    t.string "poly_category"
    t.string "poly_event_slug"
    t.string "poly_clob_token_id"
    t.string "kalshi_ticker"
    t.string "kalshi_event_ticker"
    t.string "kalshi_title"
    t.string "match_method"
    t.float "confidence"
    t.integer "candidate_count"
    t.boolean "matched", default: false, null: false
    t.text "error"
    t.decimal "duration_seconds", precision: 10, scale: 3
    t.bigint "admin_user_id"
    t.bigint "simple_trade_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "market_data"
    t.index ["admin_user_id"], name: "index_market_mapping_attempts_on_admin_user_id"
    t.index ["kalshi_ticker"], name: "index_market_mapping_attempts_on_kalshi_ticker"
    t.index ["match_method"], name: "index_market_mapping_attempts_on_match_method"
    t.index ["matched"], name: "index_market_mapping_attempts_on_matched"
    t.index ["poly_condition_id"], name: "index_market_mapping_attempts_on_poly_condition_id"
    t.index ["simple_trade_id"], name: "index_market_mapping_attempts_on_simple_trade_id"
  end

  create_table "message_templates", force: :cascade do |t|
    t.text "identifier"
    t.text "subject"
    t.text "body"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
  end

  create_table "password_reset_tokens", force: :cascade do |t|
    t.string "token"
    t.bigint "admin_user_id", null: false
    t.datetime "used_at"
    t.datetime "expires_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["admin_user_id"], name: "index_password_reset_tokens_on_admin_user_id"
    t.index ["token"], name: "index_password_reset_tokens_on_token", unique: true
  end

  create_table "polymarket_accounts", force: :cascade do |t|
    t.bigint "admin_user_id", null: false
    t.string "name"
    t.string "username"
    t.string "_deprecated_signer_address"
    t.string "funder_address", null: false
    t.text "encrypted_funder_key", null: false
    t.integer "signature_type", default: 0
    t.datetime "last_connected_at"
    t.integer "status", default: 0
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "api_key"
    t.string "api_secret"
    t.string "api_passphrase"
    t.boolean "exchanges_approved"
    t.datetime "exchanges_approved_at"
    t.boolean "auto_redeem", default: false, null: false
    t.datetime "last_auto_redeemed_at"
    t.index ["admin_user_id"], name: "index_polymarket_accounts_on_admin_user_id"
    t.index ["funder_address"], name: "index_polymarket_accounts_on_funder_address"
    t.index ["status"], name: "index_polymarket_accounts_on_status"
  end

  create_table "polymarket_orders", force: :cascade do |t|
    t.bigint "polymarket_account_id", null: false
    t.string "order_id", null: false
    t.string "status"
    t.string "side"
    t.string "token_id"
    t.decimal "price", precision: 10, scale: 6
    t.decimal "size", precision: 20, scale: 6
    t.decimal "filled_size", precision: 20, scale: 6, default: "0.0"
    t.decimal "avg_fill_price", precision: 10, scale: 6
    t.jsonb "payload"
    t.jsonb "last_response"
    t.datetime "placed_at"
    t.datetime "last_checked_at"
    t.text "error"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "polymarket_trade_id"
    t.bigint "admin_user_id"
    t.index ["admin_user_id"], name: "index_polymarket_orders_on_admin_user_id"
    t.index ["order_id"], name: "index_polymarket_orders_on_order_id", unique: true
    t.index ["polymarket_account_id"], name: "index_polymarket_orders_on_polymarket_account_id"
    t.index ["polymarket_trade_id"], name: "index_polymarket_orders_on_polymarket_trade_id"
    t.index ["status"], name: "index_polymarket_orders_on_status"
    t.index ["token_id"], name: "index_polymarket_orders_on_token_id"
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
    t.bigint "admin_user_id"
    t.index ["admin_user_id"], name: "index_polymarket_trades_on_admin_user_id"
    t.index ["api_request_log_id"], name: "index_polymarket_trades_on_api_request_log_id"
    t.index ["condition_id"], name: "index_polymarket_trades_on_condition_id"
    t.index ["event_start_time"], name: "index_polymarket_trades_on_event_start_time"
    t.index ["game_id"], name: "index_polymarket_trades_on_game_id"
    t.index ["proxy_wallet"], name: "index_polymarket_trades_on_proxy_wallet"
    t.index ["status"], name: "index_polymarket_trades_on_status"
    t.index ["transaction_hash"], name: "index_polymarket_trades_on_transaction_hash"
    t.index ["user_address"], name: "index_polymarket_trades_on_user_address"
    t.index ["wallet_id"], name: "index_polymarket_trades_on_wallet_id"
  end

  create_table "simple_trades", force: :cascade do |t|
    t.bigint "api_request_log_id", null: false
    t.string "transaction_hash", null: false
    t.string "clob_token_id", null: false
    t.string "side", null: false
    t.decimal "price", precision: 20, scale: 10, null: false
    t.decimal "size", precision: 20, scale: 6, null: false
    t.decimal "amount_usdc", precision: 20, scale: 6
    t.datetime "game_start_time"
    t.boolean "neg_risk", default: false, null: false
    t.bigint "expiration_epoch"
    t.integer "status", default: 0, null: false
    t.datetime "placed_at"
    t.text "error"
    t.string "user_address"
    t.string "proxy_wallet"
    t.bigint "copybot_watcher_id"
    t.bigint "admin_user_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "event_slug"
    t.string "order_id"
    t.decimal "filled_size", precision: 20, scale: 6, default: "0.0"
    t.decimal "avg_fill_price", precision: 10, scale: 6
    t.jsonb "last_response"
    t.datetime "last_checked_at"
    t.string "condition_id"
    t.string "order_type"
    t.jsonb "order_payload"
    t.integer "retry_attempt", default: 0, null: false
    t.bigint "parent_trade_id"
    t.decimal "filled_usdc", precision: 20, scale: 6
    t.string "execution_platform"
    t.decimal "avg_copy_price", precision: 10, scale: 6
    t.index ["admin_user_id"], name: "index_simple_trades_on_admin_user_id"
    t.index ["api_request_log_id"], name: "index_simple_trades_on_api_request_log_id"
    t.index ["clob_token_id"], name: "index_simple_trades_on_clob_token_id"
    t.index ["condition_id"], name: "index_simple_trades_on_condition_id"
    t.index ["copybot_watcher_id"], name: "index_simple_trades_on_copybot_watcher_id"
    t.index ["event_slug"], name: "index_simple_trades_on_event_slug"
    t.index ["game_start_time"], name: "index_simple_trades_on_game_start_time"
    t.index ["last_checked_at"], name: "index_simple_trades_on_last_checked_at"
    t.index ["order_id"], name: "index_simple_trades_on_order_id"
    t.index ["parent_trade_id"], name: "index_simple_trades_on_parent_trade_id"
    t.index ["status"], name: "index_simple_trades_on_status"
    t.index ["transaction_hash"], name: "index_simple_trades_on_transaction_hash"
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
    t.string "alchemy_webhook_id"
    t.text "alchemy_auth_token"
    t.string "alchemy_webhook_status"
    t.text "alchemy_webhook_error"
    t.datetime "alchemy_webhook_created_at"
    t.bigint "admin_user_id"
    t.index ["address"], name: "index_wallets_on_address"
    t.index ["admin_user_id", "address"], name: "index_wallets_on_admin_and_address", unique: true
    t.index ["admin_user_id"], name: "index_wallets_on_admin_user_id"
  end

  add_foreign_key "active_storage_attachments", "active_storage_blobs", column: "blob_id"
  add_foreign_key "active_storage_variant_records", "active_storage_blobs", column: "blob_id"
  add_foreign_key "api_request_logs", "admin_users"
  add_foreign_key "copybot_watchers", "kalshi_accounts"
  add_foreign_key "copybot_watchers", "polymarket_accounts"
  add_foreign_key "enrichment_logs", "admin_users"
  add_foreign_key "enrichment_logs", "api_request_logs", on_delete: :nullify
  add_foreign_key "enrichment_logs", "polymarket_trades"
  add_foreign_key "kalshi_accounts", "admin_users"
  add_foreign_key "market_mapping_attempts", "admin_users"
  add_foreign_key "market_mapping_attempts", "simple_trades", on_delete: :nullify
  add_foreign_key "password_reset_tokens", "admin_users"
  add_foreign_key "polymarket_accounts", "admin_users"
  add_foreign_key "polymarket_orders", "admin_users"
  add_foreign_key "polymarket_orders", "polymarket_accounts"
  add_foreign_key "polymarket_orders", "polymarket_trades"
  add_foreign_key "polymarket_trades", "admin_users"
  add_foreign_key "polymarket_trades", "api_request_logs", on_delete: :nullify
  add_foreign_key "polymarket_trades", "wallets"
  add_foreign_key "simple_trades", "admin_users"
  add_foreign_key "simple_trades", "api_request_logs"
  add_foreign_key "simple_trades", "copybot_watchers", on_delete: :nullify
  add_foreign_key "simple_trades", "simple_trades", column: "parent_trade_id", on_delete: :nullify
  add_foreign_key "wallets", "admin_users"
end
