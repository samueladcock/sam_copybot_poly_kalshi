/**
 * Runner script for AutoRedeemService (called from Rails).
 * Expects POLYMARKET_PRIVATE_KEY and POLYMARKET_PROXY_ADDRESS as env vars.
 * Outputs JSON to stdout for Rails to parse.
 */
import { redeemAll } from "./api/redeem";

async function main() {
  try {
    const { results, errors } = await redeemAll();
    // Output JSON to stdout for Rails to parse
    console.log(JSON.stringify({ success: true, results, errors }));
  } catch (err: unknown) {
    const msg = err instanceof Error ? err.message : String(err);
    console.log(JSON.stringify({ success: false, results: [], errors: [msg] }));
    process.exit(1);
  }
}

main();
