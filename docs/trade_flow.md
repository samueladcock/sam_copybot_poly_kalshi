# Trade Flow: Webhook to Bet Placement

End-to-end flow for how Copybot receives a source trader's activity and places a copied bet on Polymarket.

---

## Overview

```
Alchemy Webhook
  -> ApiRequestLog (store raw payload)
    -> Extractor (parse blockchain data into trade_data)
      -> Market Lookup (fetch market metadata from Gamma API)
        -> Match to CopybotWatchers (by source wallet)
          -> Apply Watcher Filters & Settings
            -> Create SimpleTrade (status: pending)
              -> place_bet! (sign & submit to CLOB API)
                -> Poll order status every 15s until terminal
```

---

## Phase 1: Webhook Reception

**File:** `app/controllers/webhooks_controller.rb`

Alchemy sends a webhook when on-chain activity is detected for a monitored wallet.

1. `POST /webhooks/alchemy` is received
2. Parse JSON payload, extract `webhookId`
3. Find the associated `Wallet` and `AdminUser`
4. Create an `ApiRequestLog` record (kind: `alchemy_webhook`) storing the full payload

The `after_create` callback on `ApiRequestLog` triggers the trade flow automatically.

---

## Phase 2: Trade Data Extraction

**File:** `app/models/api_request_log.rb` -> `app/services/polymarket/extractor.rb`

`ApiRequestLog#generate_simple_trade!` kicks off two extraction steps:

### 2a. Extract Trade Data (`Polymarket::Extractor`)

Parses the raw Alchemy webhook to extract:

| Field | Source | Description |
|-------|--------|-------------|
| `transaction_hash` | Webhook activity | Blockchain tx hash |
| `user` / `proxy_wallet` | Webhook activity | Wallet addresses |
| `side` | USDC flow direction | `BUY` if user sends USDC, `SELL` if user receives USDC |
| `amount_usdc` | Sum of USDC transfers | Total USDC value |
| `shares` / `size` | ERC1155 token value / 1,000,000 | Number of outcome tokens |
| `price` | `amount_usdc / shares` | Computed price per share |
| `token_id` | ERC1155 metadata `tokenId` | Raw token identifier (hex) |
| `clob_token_id` | Converted from `token_id` | Integer format for CLOB API |

### 2b. Fetch Market Data (`Polymarket::Market`)

Uses `clob_token_id` to fetch from Polymarket APIs:

1. **CLOB API** `GET /book?token_id={id}` - order book summary
2. **Gamma API** `GET /markets?clob_token_ids={id}` - market metadata

Returns market info including `conditionId`, `negRisk`, `gameStartTime`, `eventSlug`, etc.

---

## Phase 3: Watcher Matching

**File:** `app/models/api_request_log.rb` (lines 72-84)

For each `CopybotWatcher` that is:
- **enabled**
- linked to the same `AdminUser`
- has a `source_wallet_address` matching the trade's wallet

...a `SimpleTrade` is created via `SimpleTrade.create_from_trade_and_market_data`.

---

## Phase 4: SimpleTrade Creation (Filters & Settings Applied)

**File:** `app/models/simple_trade.rb` -> `create_from_trade_and_market_data`

This is where all CopybotWatcher settings are evaluated. Each check can result in a **skipped** SimpleTrade (status: `skipped` with a reason stored in `error`).

### 4a. Event Timing Filters

Computed: `minutes_until_start = (game_start_time - now) / 60`

Three independent checks run in order:

#### `skip_if_event_live` (boolean, default: false)
Skip if the event has already started (`minutes_until_start <= 0`).
Use case: only copy pre-event bets.

#### `skip_if_event_upcoming` (boolean, default: false)
Skip if the event has NOT started yet (`minutes_until_start > 0`).
Use case: only copy live/in-play bets.

#### `skip_if_event_starts_within_minutes` (integer, nullable)

- **Positive value (e.g. 30):** Skip if event starts within N minutes OR has already started. Example: `30` skips everything from 30 min before kickoff onward.
- **Negative value (e.g. -5):** Skip only if the event started MORE than N minutes ago. Example: `-5` allows a 5-minute window after event start, then skips. Use case: tolerate slight delays for live betting.

### 4b. Price Slippage

**Settings:** `max_slippage_cents_buy`, `max_slippage_cents_sell`

Adjusts the source trader's price to improve fill probability:

- **BUY:** `computed_price = source_price + (slippage_cents / 100.0)` (willing to pay more)
- **SELL:** `computed_price = source_price - (slippage_cents / 100.0)` (willing to accept less)
- Clamped to `[0.01, 0.99]`
- **Skipped** if result is outside valid range

### 4c. Size Computation

**Settings:** `copy_size_mode` (percent | fixed_usdc), `copy_size_value`

#### Percent mode
```
computed_size = source_shares * (copy_size_value / 100)
```
Example: source trades 100 shares, value=50 -> copy 50 shares.

#### Fixed USDC mode
```
BUY:  computed_size = copy_size_value / price
SELL: computed_size = copy_size_value / (1 - price)
```
Example: fixed $10, BUY at $0.50 -> 20 shares.

#### Minimum shares (5.0)
- **BUY:** If computed < 5, rounds UP to 5 shares.
- **SELL:** If computed < 5, **skips entirely** (returns nil). Avoids unexpectedly large sell orders from rounding.

### 4d. Max Position Value Check (BUY only)

**Setting:** `max_position_value` (decimal, nullable, minimum $1 to enable)

Only runs for BUY orders when `max_position_value` is set and >= $1:

1. Fetch current position value for this specific market AND outcome (Yes or No) via `PolymarketClient#get_market_position_value`
2. Calculate: `total_after_trade = current_position_value + (computed_size * computed_price)`
3. **Skip** if `total_after_trade > max_position_value`

Note: Yes and No positions are tracked independently. A $40 Yes position and $10 No position in the same market are NOT combined.

### 4e. Order Expiration

**Settings:** `expire_minutes_before_event_start`, `fallback_ttl_minutes`, `fallback_expire_minutes_when_event_past`

```
IF expire_minutes_before_event_start is set AND game_start_time exists:
  expiry = game_start_time - N minutes

  IF expiry is in the past (event already started):
    IF fallback_expire_minutes_when_event_past is set:
      expiry = now + max(fallback_minutes, 2) minutes
    ELSE:
      expiry = now + 90 seconds (default)

ELSIF fallback_ttl_minutes is set:
  expiry = now + max(fallback_ttl_minutes, 2) minutes

ELSE:
  no expiration (GTC order)
```

### 4f. Record Creation

If all checks pass, a `SimpleTrade` record is created:

| Field | Value |
|-------|-------|
| `status` | `:pending` |
| `clob_token_id` | From trade_data (integer token ID for CLOB) |
| `condition_id` | From market_data `conditionId` (hex, for position lookups) |
| `side` | BUY or SELL |
| `price` | After slippage applied |
| `size` | After size mode computation |
| `amount_usdc` | `size * price` |
| `neg_risk` | From market_data |
| `expiration_epoch` | Computed above (unix timestamp or nil) |

---

## Phase 5: Bet Placement

**File:** `app/models/simple_trade.rb` -> `app/services/polymarket_clob_client.rb`

Triggered by `after_create :place_bet!, if: :pending?`

### 5a. Build & Sign Order (`PolymarketClobClient#place_bet_simple`)

1. **Validate inputs** - side must be BUY/SELL, price 0.01-0.99, size > 0
2. **Check USDC allowances** - verify Exchange contract can spend USDC
3. **Normalize precision** - price to 4 decimals, size to 2 decimals
4. **Validate minimum notional** - `size * price >= $1.00`
5. **Build order struct** with maker (funder/proxy wallet), signer, tokenId, amounts, expiration
6. **EIP-712 signature** - sign order with the account's private key
7. **Submit to CLOB** - `POST https://clob.polymarket.com/order` with L2 auth headers (HMAC-SHA256)
   - Order type: `GTD` (Good Till Date) if expiration set, `GTC` (Good Till Cancel) otherwise

### 5b. Handle Response

The CLOB API returns an order ID and initial status:

| API Status | SimpleTrade Status |
|------------|-------------------|
| `live` / `open` | `:open` |
| `filled` / `matched` | `:filled` |

SimpleTrade is updated with `order_id`, `placed_at`, `filled_size`, `avg_fill_price`, and `last_response`.

If placement fails (exception), status is set to `:failed` with the error message.

---

## Phase 6: Order Polling

**File:** `app/jobs/simple_trade_order_poll_job.rb`

Triggered by `after_create_commit :enqueue_poll_if_needed` (only if status is `:open` or `:partially_filled` and `order_id` is present).

Polls every **15 seconds** via `GET /data/order/{order_id}` on the CLOB API.

### Polling Logic

```
1. Fetch order from CLOB API

2. If order not found (null response):
   a. Grace period (<30s since placement) -> wait 10s, retry
   b. Check transaction hashes in last_response -> mark filled
   c. Check open orders list
   d. Check trades endpoint for fill evidence
   e. If >2 minutes and still nothing -> mark cancelled

3. If order found, map status:
   live (no fills)        -> :open
   live (partial fills)   -> :partially_filled
   matched / filled       -> :filled
   cancelled / canceled   -> :cancelled
   expired                -> :expired

4. Update SimpleTrade with filled_size, status, last_response

5. If NOT terminal -> re-enqueue in 15 seconds
```

### Terminal States

Once a SimpleTrade reaches a terminal state, polling stops:

| Status | Meaning |
|--------|---------|
| `:filled` | Order fully executed |
| `:partially_filled` | Some fills, then cancelled/expired (terminal if API says cancelled/expired) |
| `:cancelled` | Order cancelled or not found after grace period |
| `:expired` | Order expired based on `expiration_epoch` |
| `:failed` | Order placement failed |
| `:skipped` | Trade was filtered before placement |

---

## CopybotWatcher Settings Reference

| Setting | Type | Default | Description |
|---------|------|---------|-------------|
| `enabled` | boolean | true | Master on/off switch |
| `source_wallet_address` | string | required | Wallet to monitor (0x format) |
| `copy_size_mode` | enum | `percent` | `percent` or `fixed_usdc` |
| `copy_size_value` | decimal | 100.0 | Percentage (0-100) or USDC amount |
| `max_slippage_cents_buy` | integer | nil | Extra cents added to BUY price |
| `max_slippage_cents_sell` | integer | nil | Cents subtracted from SELL price |
| `max_position_value` | decimal | nil | Max USD exposure per market per side (BUY only, min $1) |
| `skip_if_event_live` | boolean | false | Skip if event already started |
| `skip_if_event_upcoming` | boolean | false | Skip if event not yet started |
| `skip_if_event_starts_within_minutes` | integer | nil | Threshold-based skip (positive=before, negative=tolerance after start) |
| `expire_minutes_before_event_start` | integer | nil | Expire order N minutes before event |
| `fallback_ttl_minutes` | integer | nil | TTL when no event time (nil=GTC) |
| `fallback_expire_minutes_when_event_past` | integer | nil | TTL when event already started (default 90s) |

---

## Key Files

| File | Role |
|------|------|
| `app/controllers/webhooks_controller.rb` | Receives Alchemy webhooks |
| `app/models/api_request_log.rb` | Stores payload, triggers trade flow |
| `app/services/polymarket/extractor.rb` | Parses webhook into trade_data |
| `app/services/polymarket/market.rb` | Fetches market metadata from Gamma API |
| `app/models/simple_trade.rb` | Trade creation, filters, placement, lifecycle |
| `app/services/polymarket_clob_client.rb` | Order building, signing, CLOB API submission |
| `app/services/polymarket_client.rb` | Position value lookups (Data API) |
| `app/jobs/simple_trade_order_poll_job.rb` | Polls order status until terminal |
| `app/models/copybot_watcher.rb` | Watcher model, enums, validations |
