# Early Exit Scenarios - Before PolymarketOrder Creation

This document lists all scenarios where the copybot watcher processor can skip or error **before** creating any `PolymarketOrder` record (including FAILED orders).

## Flow Overview

```
process_trade
  → handle_watcher_for_trade
    → PolymarketClobClient.new
    → place_bet
      → build_order
      → sign_order_eip712
      → submit_order
        → Creates PolymarketOrder (SUCCESS or FAILED)
```

## Early Exit Points

### 1. In `process_trade` (CopybotWatcherProcessor)

**Location:** `app/services/copybot_watcher_processor.rb:2-14`

- **No origin address** (line 4)
  - Condition: `trade.proxy_wallet.blank? && trade.user_address.blank?`
  - Action: Silent return (no error logged)
  
- **No matching watchers** (line 10)
  - Condition: No enabled watchers found for the wallet address AND admin_user
  - Action: Silent return (no error logged)

### 2. In `handle_watcher_for_trade` (CopybotWatcherProcessor)

**Location:** `app/services/copybot_watcher_processor.rb:39-102`

- **Maker/Taker filter mismatch** (lines 42-51)
  - Condition: Watcher is `taker_only` but trade is not TAKER
  - Condition: Watcher is `maker_only` but trade is not MAKER
  - Action: Returns silently with log message
  - Note: Only applies if `maker_or_taker` field exists in `trade.raw_data`

- **Invalid computed price** (line 61)
  - Condition: After applying slippage, price is not between 0.01 and 0.99
  - This can happen if:
    - Source price + buy slippage >= 0.99
    - Source price - sell slippage <= 0.01
  - Action: Returns silently (no error logged)
  
- **Invalid computed size** (line 66)
  - Condition: After computing size from watcher settings, size is 0 or negative
  - This can happen if:
    - `copy_size_mode` is invalid (not 'percent' or 'fixed_usdc')
    - Base shares/size is 0 or negative
    - Percentage calculation results in 0
    - Fixed USDC calculation results in invalid size
  - Action: Returns silently (no error logged)

- **Exception during processing** (lines 99-101)
  - Catches any exception raised during the entire `handle_watcher_for_trade` process
  - This includes exceptions from:
    - `PolymarketClobClient.new` (if account not ready)
    - `place_bet` (various validation errors)
    - `build_order` (if token_id conversion fails)
    - `sign_order_eip712` (if signing fails)
  - Action: Returns error hash with exception message
  - Note: This prevents creating any order record

### 3. In `PolymarketClobClient.new`

**Location:** `app/services/polymarket_clob_client.rb:34-38`

- **Account not ready to trade** (line 36)
  - Condition: `account.ready_to_trade?` returns false
  - This happens if:
    - Account status is not `active`
    - Missing `api_key`, `api_secret`, or `api_passphrase`
    - Missing `encrypted_funder_key`
  - Action: Raises `'Account not ready to trade'`
  - Result: Exception caught by `handle_watcher_for_trade` rescue block

### 4. In `place_bet` (PolymarketClobClient)

**Location:** `app/services/polymarket_clob_client.rb:149-202`

- **Invalid side** (line 151)
  - Condition: Side is not 'BUY' or 'SELL'
  - Action: Raises `ArgumentError`

- **Invalid price range** (line 152)
  - Condition: Price is not between 0.01 and 0.99
  - Action: Raises `ArgumentError`
  - Note: This should already be caught by the price validation in `handle_watcher_for_trade`, but this is a double-check

- **Invalid size** (line 153)
  - Condition: Size is <= 0
  - Action: Raises `ArgumentError`
  - Note: This should already be caught by the size validation in `handle_watcher_for_trade`, but this is a double-check

- **No USDC allowance** (lines 155-157)
  - Condition: Funder wallet has not approved Exchange contract to spend USDC
  - Action: Raises exception with message about needing approval
  - Note: This requires manual user action (approving USDC spending)

- **Notional below $1 (before precision rounding)** (lines 165-168)
  - Condition: Order notional value is less than $1.00
  - Calculation: `(side == 'BUY' ? price : (1.0 - price)) * size_tokens`
  - Action: Raises `ArgumentError` with calculated minimum size needed

- **Notional below $1 (after precision rounding)** (lines 183-190)
  - Condition: After precision rounding (2dp for tokens, 4dp for USDC), notional is still < $1
  - This can happen if precision rounding reduces the notional below threshold
  - Action: Raises `ArgumentError` with calculated minimum size needed

### 5. In `build_order` (PolymarketClobClient)

**Location:** `app/services/polymarket_clob_client.rb:313-370`

- **Token ID conversion failure**
  - Condition: Token ID cannot be converted to integer (unlikely but possible)
  - Action: Would raise exception
  - Note: Not explicitly validated, relies on Ruby's conversion

- **Missing funder key**
  - Condition: Account's `funder_key` is nil (shouldn't happen if `ready_to_trade?` passed)
  - Action: Would raise exception when trying to access `address`

### 6. In `sign_order_eip712` (PolymarketClobClient)

**Location:** `app/services/polymarket_clob_client.rb:389-461`

- **Signing failure**
  - Condition: EIP-712 signing fails (invalid key, invalid data structure, etc.)
  - Action: Would raise exception
  - Note: Rare, but possible if encryption/decryption fails

### 7. In `get_or_refresh_api_creds` (PolymarketClobClient)

**Location:** `app/services/polymarket_clob_client.rb:609-621`

- **Missing API credentials**
  - Condition: API key, secret, or passphrase is missing
  - Action: Raises exception with message about authentication
  - Note: Should be caught by `ready_to_trade?` check, but this is called later in `submit_order`

## Summary: When NO Order is Created

A `PolymarketOrder` record is **NOT created** when:

1. ✅ No watchers match the trade (silent skip)
2. ✅ Maker/Taker filter mismatch (silent skip)
3. ✅ Invalid computed price after slippage (silent skip)
4. ✅ Invalid computed size (silent skip)
5. ✅ Account not ready to trade (exception caught)
6. ✅ Invalid side/price/size parameters (exception caught)
7. ✅ No USDC allowance (exception caught)
8. ✅ Notional below $1 minimum (exception caught)
9. ✅ Exception during order building or signing (exception caught)

A `PolymarketOrder` record **IS created** (with `status: 'FAILED'`) when:

- ❌ API call to Polymarket fails (HTTP error, invalid response)
- ❌ Exception during API submission (network error, timeout, etc.)
- ❌ Exception during order record creation (database error)

## Missing Validations (Not Currently Checked)

The following validations are **not currently implemented** but could prevent order creation:

1. **Min/Max USDC limits** (`min_usdc_cents`, `max_usdc_cents`)
   - Fields exist in schema but not validated
   - Should check computed notional against these limits

2. **Missing trade fields**
   - `trade.token_id` blank check
   - `trade.side` blank check
   - `trade.price` nil check

3. **Account balance check**
   - Not checking if account has sufficient USDC balance before attempting order

4. **Watcher enabled status**
   - Already checked in query, but could be disabled between query and processing

## Recommendations

1. Add validation for `min_usdc_cents` and `max_usdc_cents` before calling `place_bet`
2. Add explicit checks for required trade fields (`token_id`, `side`, `price`)
3. Consider adding account balance check (optional, as Polymarket API will reject if insufficient)
4. Add more detailed logging for silent skips to help with debugging

