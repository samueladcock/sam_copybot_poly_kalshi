# Copybot Watcher Attributes Reference

This table explains all the settings you can configure when creating or editing a Copybot Watcher.

| Attribute | Type | Required | Default | Description |
|-----------|------|----------|---------|-------------|
| **Trading Account (polymarket_account_id)** | Selection | Yes | - | Select which of your Polymarket trading accounts to use for placing copy orders. Each trading account has its own wallet and balance. |
| **Source Wallet Address (source_wallet_address)** | Text | Yes | - | The wallet address (starting with 0x...) that you want to monitor and copy trades from. This must be the same wallet address you configured in Alchemy webhook. |
| **Pick Existing Wallet (selected_wallet_id)** | Selection | No | - | Quick way to select a wallet from your Wallet Watchlist. If selected, it automatically fills in the Source Wallet Address field. |
| **Trade Type Filter (trade_type_filter)** | Dropdown | Yes | `both` | Which types of trades to copy:<br>- **both**: Copy all trades (maker and taker)<br>- **taker_only**: Only copy taker trades (when wallet takes liquidity)<br>- **maker_only**: Only copy maker trades (when wallet provides liquidity)<br><br>*Note: Maker/taker detection may be imperfect; choose cautiously.* |
| **Copy Size Mode (copy_size_mode)** | Dropdown | Yes | `percent` | How to calculate the size of your copy trades:<br>- **percent**: Copy a percentage of the original trade size (e.g., 50% = copy half the shares)<br>- **fixed_usdc**: Always copy trades with a fixed USDC amount regardless of original size |
| **Copy Size Value (copy_size_value)** | Number | Yes | `100.0` | The actual value used with Copy Size Mode:<br>- If **percent**: Enter 0-100 (e.g., 50 = 50%, 100 = 100% = exact copy)<br>- If **fixed_usdc**: Enter the USDC amount (e.g., 10.5 = always copy with $10.50) |
| **Max Slippage Cents Buy (max_slippage_cents_buy)** | Integer | No | - | Maximum extra cents you're willing to pay above the source wallet's buy price. For example:<br>- 0 = exact same price<br>- 5 = pay up to 5¢ more per share (0.05)<br>- 10 = pay up to 10¢ more per share (0.10)<br><br>This helps your buy orders get filled faster by accepting slightly worse prices. |
| **Max Slippage Cents Sell (max_slippage_cents_sell)** | Integer | No | - | Maximum cents less you're willing to accept below the source wallet's sell price. For example:<br>- 0 = exact same price<br>- 5 = accept up to 5¢ less per share (0.05)<br>- 10 = accept up to 10¢ less per share (0.10)<br><br>This helps your sell orders get filled faster by accepting slightly worse prices. |
| **Expire Minutes Before Event Start (expire_minutes_before_event_start)** | Integer | No | - | How many minutes before an event starts to expire the order. Only used if the market has event timing information.<br><br>Example: If set to 10, and an event starts at 3:00 PM, the order expires at 2:50 PM.<br><br>Useful for sports/politics markets where orders should not execute after the event has started. |
| **Fallback TTL Minutes (fallback_ttl_minutes)** | Integer | No | - | If event start time is unknown, expire the order after this many minutes from when it's placed.<br><br>Example: If set to 60, the order expires 1 hour after placement (if no event start time available).<br><br>Prevents orders from staying open indefinitely on markets without timing data. |
| **Enabled (enabled)** | Checkbox | Yes | `true` | Turn the watcher on or off. When unchecked, the watcher will not copy any trades, even if they're detected. Useful for temporarily pausing copying without deleting the watcher. |

## How These Settings Work Together

### Example 1: Conservative Copy Trading
- **Trade Type Filter**: `taker_only` (only copy when taking liquidity)
- **Copy Size Mode**: `percent`
- **Copy Size Value**: `50` (copy 50% of original size)
- **Max Slippage Cents Buy**: `2` (only pay 2¢ more)
- **Max Slippage Cents Sell**: `2` (only accept 2¢ less)
- **Expire Minutes Before Event Start**: `10`
- **Fallback TTL Minutes**: `60`

*Result: Only copies taker trades at 50% size, with tight slippage controls, and orders expire 10 minutes before events or 60 minutes if no event time.*

### Example 2: Aggressive Full Copy
- **Trade Type Filter**: `both`
- **Copy Size Mode**: `percent`
- **Copy Size Value**: `100` (exact copy)
- **Max Slippage Cents Buy**: `10` (willing to pay 10¢ more)
- **Max Slippage Cents Sell**: `10` (willing to accept 10¢ less)
- **Expire Minutes Before Event Start**: `5`
- **Fallback TTL Minutes**: `120`

*Result: Copies all trades at 100% size with more lenient slippage, and orders expire 5 minutes before events or 2 hours if no event time.*

### Example 3: Fixed Dollar Amount
- **Trade Type Filter**: `both`
- **Copy Size Mode**: `fixed_usdc`
- **Copy Size Value**: `25` (always copy with $25)
- **Max Slippage Cents Buy**: `5`
- **Max Slippage Cents Sell**: `5`
- **Expire Minutes Before Event Start**: `15`
- **Fallback TTL Minutes**: `90`

*Result: All copy trades use exactly $25, regardless of original trade size, with moderate slippage, expiring 15 minutes before events or 90 minutes otherwise.*

## Important Notes

1. **Only one watcher per trading account**: Each trading account can only have one active watcher. If you need multiple source wallets, create additional trading accounts.

2. **Slippage is optional**: If you don't set slippage values, the system will use the exact price from the source trade. This may result in orders not filling if prices move quickly.

3. **Event timing**: Not all markets have event start times. The system will use `fallback_ttl_minutes` when event timing is unavailable.

4. **Maker/Taker detection**: The system tries to detect if a trade is maker or taker, but this detection may not be perfect. Use `both` if unsure.

5. **Order expiration**: Expired orders will not execute, even if they would have been profitable. Set expiration times carefully based on your trading strategy.

