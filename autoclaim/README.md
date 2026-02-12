# Polymarket Auto-Redeem

Automatically redeems winning Polymarket positions. Runs as a Vercel cron job every 6 hours.

## Deploy

[![Deploy with Vercel](https://vercel.com/button)](https://vercel.com/new/clone?repository-url=https%3A%2F%2Fgithub.com%2Ftoniclabs%2Fautoclaim&env=POLYMARKET_PRIVATE_KEY,POLYMARKET_PROXY_ADDRESS&envDescription=Your%20Polymarket%20wallet%20credentials&project-name=polymarket-autoclaim&repository-name=polymarket-autoclaim)

## Setup

During deployment, you'll be prompted for two required environment variables:

| Variable | Description |
|----------|-------------|
| `POLYMARKET_PRIVATE_KEY` | Private key of the wallet that controls your Polymarket proxy. Export from Magic (Polymarket Settings). |
| `POLYMARKET_PROXY_ADDRESS` | Your Polymarket proxy wallet address (shown in your Polymarket account). |

### Optional

| Variable | Description |
|----------|-------------|
| `CRON_SECRET` | Set in Vercel project settings to secure the cron endpoint. Vercel auto-injects this. |
| `AUTH_TOKEN` | Bearer token for manual POST requests to `/api/redeem`. |
| `RPC_URL` | Custom Polygon RPC. Defaults to `https://polygon.llamarpc.com`. |

## How It Works

1. Fetches your redeemable positions from the Polymarket Data API
2. Filters for winning positions only (verified on-chain via CTF payout data)
3. Batches all redemptions into a single transaction through the proxy wallet factory
4. Runs automatically every 6 hours via Vercel Cron

## Local Development

```bash
cp .env.example .env
# Fill in your credentials
npm install
npm run dev
```

## Manual Trigger

```bash
curl -X POST https://your-app.vercel.app/api/redeem \
  -H "Authorization: Bearer YOUR_AUTH_TOKEN"
```
