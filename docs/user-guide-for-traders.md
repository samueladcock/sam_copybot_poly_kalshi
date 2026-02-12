# Polymarket Copybot User Guide

Welcome to the Polymarket Copybot platform! This guide will help you set up and use the platform to automatically copy trades from wallets you want to follow.

## Table of Contents

1. [Getting Started](#getting-started)
2. [Setting Up Your Trading Account](#setting-up-your-trading-account)
3. [Setting Up Alchemy Webhook (Required First Step)](#setting-up-alchemy-webhook-required-first-step)
4. [Wallet Watchlist (Optional)](#wallet-watchlist-optional)
5. [Creating Copybot Watchers](#creating-copybot-watchers)
6. [Viewing Trades](#viewing-trades)
7. [Managing Orders](#managing-orders)
8. [Quick Reference](#quick-reference)

---

## Getting Started

### How to Log In

1. Navigate to the login page (provided by your administrator)
2. Enter your admin email and password
3. Click "Sign In"

Once logged in, you'll see the main dashboard with a navigation menu on the left side.

### Essential Navigation

For getting started with copy trading, you'll primarily use these sections:

- **Trading Accounts** - Set up and manage your Polymarket trading accounts
- **Copybot Watchers** - Create and manage watchers to automatically copy trades

Visit: `/admin/polymarket_accounts` (Trading Accounts)  
Visit: `/admin/copybot_watchers` (Copybot Watchers)

---

## Setting Up Alchemy Webhook (Required First Step)

**Important**: Before creating a watcher, you must configure Alchemy to send webhook notifications to the platform. Without this, the platform won't receive trade data from the wallets you want to monitor.

### Why This is Needed

The platform receives real-time trade data through Alchemy webhooks. When a tracked wallet makes a trade on Polymarket, Alchemy sends a notification to the platform, which then processes and copies the trade.

### Step 1: Access Your Alchemy Dashboard

1. Log in to your Alchemy account at [alchemy.com](https://www.alchemy.com)
2. Select your app or create a new one if needed

### Step 2: Configure Webhook Settings

1. Navigate to the **Webhooks** section in your Alchemy dashboard
2. Create a new webhook or edit an existing one
3. Set the **Webhook URL** to:
   ```
   https://your-platform-domain.com/webhooks/alchemy
   ```
   *Replace `your-platform-domain.com` with your actual platform domain*
4. Configure the webhook to track **Address Activity** for the wallet addresses you want to monitor
5. Add the wallet addresses you want to track (the same addresses you'll use in Copybot Watchers)

### Step 3: Verify Webhook is Working

After setting up the webhook:

1. The platform should start receiving webhook notifications
2. You can verify this by checking the **API Request Logs** section in the platform
3. Once trades start appearing in **Polymarket Trades**, your webhook is working correctly

**Note**: The wallet addresses you add to Alchemy webhooks must exactly match the addresses you use when creating Copybot Watchers.

## Setting Up Your Trading Account

Before you can copy trades, you need to connect your Polymarket account to the platform.

### Step 1: Create a Trading Account

1. Click on **Trading Accounts** in the left navigation menu
2. Click the **"New Trading Account"** button (usually at the top right)
3. Fill in the required information:
   - **Name**: Give your account a friendly name (e.g., "Main Trading Account")
   - **Username**: Your Polymarket username (optional)
   - **Funder Address**: Your Polymarket proxy wallet address (starts with 0x...)
     - *This is found in your Polymarket profile - it's the wallet where your USDC is held*
   - **Private Key**: Your private key for signing orders (starts with 0x..., 66 characters total)
     - *This is used to sign orders on your behalf - it's encrypted and stored securely*
4. Click **"Create Trading Account"**

### Step 2: Verify Your Account Connection

After creating your account, you'll see the account details page.

1. Look for the **"Test CLOB API Connection"** section
2. Click the **"Test Connection"** button
3. The system will:
   - Check your wallet balance
   - Verify your API credentials
   - Update the last connected timestamp

If successful, you'll see your USDC balance displayed and a confirmation message.
---

## Wallet Watchlist (Optional)

The Wallet Watchlist is an optional feature that helps you organize and label wallets before creating watchers.

### Using Wallets from Watchlist

When creating a Copybot Watcher, you can quickly select a wallet from your watchlist instead of typing the address manually.
---

## Creating Copybot Watchers

This is the main feature of the platform. A Copybot Watcher monitors a specific wallet and automatically copies its trades based on your settings.

### Step 1: Create a New Watcher

1. Click on **Copybot Watchers** in the left navigation menu
2. Click the **"New Copybot Watcher"** button
3. You'll see a form with several settings (explained below)

### Step 2: Configure Watcher Settings

For detailed explanations of each setting, see the [Copybot Watcher Attributes Reference](copybot-watcher-attributes-table.md).

#### Basic Settings

- **Trader Account (Funder)**: Select which trading account to use for placing copy orders
- **Pick Existing Wallet**: (Optional) Quickly select a wallet from your watchlist
- **Source Wallet Address**: Enter the wallet address (0x...) you want to monitor
  - *This must match a wallet address configured in your Alchemy webhook*

#### Trade Filtering

- **Trade Type Filter**: Choose which trades to copy:
  - **both**: Copy all trades
  - **taker_only**: Only copy when the wallet takes liquidity
  - **maker_only**: Only copy when the wallet provides liquidity

#### Copy Size Configuration

- **Copy Size Mode**: How to calculate copy size:
  - **percent**: Copy a percentage of the original trade
  - **fixed_usdc**: Always copy with a fixed USDC amount

- **Copy Size Value**: 
  - If percent: Enter 0-100 (e.g., 50 = 50%, 100 = exact copy)
  - If fixed_usdc: Enter the USDC amount (e.g., 25 = $25 per trade)

#### Price Slippage (Optional)

- **Max Slippage Cents Buy**: Maximum extra cents you'll pay above the source buy price
  - Example: 5 = pay up to 5¢ more per share to get filled faster
- **Max Slippage Cents Sell**: Maximum cents less you'll accept below the source sell price
  - Example: 5 = accept up to 5¢ less per share to get filled faster

#### Order Expiration

- **Expire Minutes Before Event Start**: Minutes before event starts to expire order (if event timing is known)
  - Example: 10 = order expires 10 minutes before game/event starts
- **Fallback TTL Minutes**: If event start time is unknown, expire after this many minutes
  - Example: 60 = order expires 60 minutes after placement

#### Activation

- **Enabled**: Check this box to activate the watcher (uncheck to pause without deleting)

### Step 3: Save Your Watcher

1. Review all your settings
2. Click **"Create Copybot Watcher"**
3. The watcher will now automatically copy trades from the source wallet

### Step 4: Test Your Watcher (Recommended)

After creating a watcher, it's a good idea to test it:

1. Click on the watcher from the list to view its details
2. Scroll to the **"Test Watcher"** section
3. Select a recent trade from the dropdown (shows recent trades from that wallet)
4. Click **"Test Watcher"**
5. **Important**: This will place a REAL LIMIT ORDER on Polymarket
6. You'll see the results: order placed with the computed price, size, and expiration

This helps verify your settings work correctly before the watcher starts copying trades automatically.

[SCREENSHOT: Copybot Watchers list page - take screenshot showing the list of watchers]

[SCREENSHOT: New Copybot Watcher form - take screenshot showing all the form fields with sample values]

[SCREENSHOT: Watcher detail page with Test Watcher section - take screenshot showing the test watcher panel with trade dropdown and test button]

---

## Viewing Trades

The **Polymarket Trades** section shows all trades detected from wallets you're monitoring.

### Understanding the Trades List

Visit: `/admin/polymarket_trades`

The trades list displays:

- **Type**: Buy (green) or Sell (red) indicator
- **Market**: Market title, outcome, and number of shares
- **Amount**: Trade amount in USDC and time ago
- **Event Timing**: Countdown to event start (if available)
- **Status**: Current processing status
  - **enriched**: Trade data has been processed and is ready
  - **copied**: Trade has been copied (order placed)
  - **failed**: Trade processing failed

### Filtering Trades

Use the filters on the right side to find specific trades:

- Filter by status (enriched, copied, failed)
- Filter by side (BUY, SELL)
- Filter by market title
- Filter by wallet address
- Filter by date range

### Viewing Trade Details

Click on any trade to see full details:

- **Trading Details**: Market, outcome, price, shares, and amount
- **Event & Order Timing**: Event start time and order expiration
- **Transaction Info**: Blockchain transaction hash and block number
- **Status & Actions**: Current status and related wallet

[SCREENSHOT: Polymarket Trades list page - take screenshot showing the trades table with various statuses visible]

[SCREENSHOT: Trade detail page - take screenshot showing a trade with all sections expanded, particularly the Trading Details panel]

---

## Managing Orders

The **Orders** section shows all limit orders placed by your watchers.

### Understanding Order Statuses

Visit: `/admin/polymarket_orders`

Orders can have these statuses:

- **OPEN**: Order is active and waiting to be filled
- **PARTIALLY_FILLED**: Order has been partially filled
- **FILLED**: Order has been completely filled
- **CANCELLED**: Order was cancelled
- **EXPIRED**: Order expired without being filled
- **FAILED**: Order placement failed

### Viewing Orders

The orders list shows:

- **Order ID**: Unique identifier for the order
- **Account**: Which trading account placed it
- **Trade**: Link to the original trade that triggered it
- **Status**: Current order status (color-coded)
- **Side**: BUY or SELL
- **Price**: Limit price of the order
- **Size**: Number of shares
- **Filled**: How many shares have been filled
- **Avg Price**: Average fill price (if partially/fully filled)
- **Price Diff**: Difference in cents between order price and source trade price
- **Placed**: When the order was placed

### Refreshing Order Status

To update an order's status:

1. Click on the order to view details
2. Click the **"Refresh Order"** button
3. The system will check Polymarket for the latest order status

Orders are also automatically polled periodically, but you can manually refresh anytime.

[SCREENSHOT: Orders list page - take screenshot showing orders with different statuses (OPEN, FILLED, etc.)]

[SCREENSHOT: Order detail page - take screenshot showing order details with the Refresh button visible]

---

## Quick Reference

### Important URLs

- **Trading Accounts**: `/admin/polymarket_accounts`
- **Copybot Watchers**: `/admin/copybot_watchers`
- **Polymarket Trades**: `/admin/polymarket_trades`
- **Orders**: `/admin/polymarket_orders`
- **Wallet Watchlist**: `/admin/wallets`
- **Webhook Receiver**: `/webhooks/alchemy`

### Common Tasks Checklist

**Initial Setup:**
- [ ] Create a Trading Account
- [ ] Test Trading Account connection
- [ ] Configure Alchemy webhook with webhook receiver URL
- [ ] Add wallet addresses to Alchemy webhook
- [ ] (Optional) Add wallets to Wallet Watchlist

**Creating a Watcher:**
- [ ] Select Trading Account
- [ ] Enter Source Wallet Address (must match Alchemy webhook)
- [ ] Choose Trade Type Filter
- [ ] Set Copy Size Mode and Value
- [ ] (Optional) Configure slippage settings
- [ ] (Optional) Set order expiration settings
- [ ] Enable the watcher
- [ ] Test the watcher with a recent trade

**Monitoring:**
- [ ] Check Polymarket Trades for new detected trades
- [ ] Check Orders for placed and filled orders
- [ ] Refresh order statuses as needed

### Understanding Statuses

**Trade Status:**
- **enriched**: Trade detected and processed, ready to be copied
- **copied**: Trade has been copied (order placed)
- **failed**: Could not process or copy this trade

**Order Status:**
- **OPEN**: Waiting to be filled
- **PARTIALLY_FILLED**: Some shares filled, rest still open
- **FILLED**: Completely filled
- **CANCELLED**: Manually cancelled
- **EXPIRED**: Expired without being filled
- **FAILED**: Order placement failed

### Tips for Success

1. **Start with a test watcher**: Create a watcher with small copy sizes and test it before using larger amounts
2. **Monitor slippage**: Set appropriate slippage values to balance between getting filled and maintaining price accuracy
3. **Check event timing**: For timed events (sports, politics), set expiration to avoid executing after the event starts
4. **Verify webhook setup**: Make sure Alchemy webhooks are working before expecting trades to be detected
5. **Review orders regularly**: Check your orders page to ensure orders are being placed and filled as expected

---

## Getting Help

If you encounter issues:

1. **No trades appearing**: Check that Alchemy webhook is configured correctly and wallet addresses match
2. **Orders not filling**: Review slippage settings and consider increasing them slightly
3. **Connection errors**: Verify your Trading Account credentials and test the connection again
4. **Watcher not copying**: Check that the watcher is enabled and the source wallet address matches your Alchemy webhook

For technical support, contact your platform administrator.

