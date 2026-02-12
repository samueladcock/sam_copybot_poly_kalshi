import { config } from "dotenv";
config();

import { redeemAll } from "./api/redeem";

async function main() {
  console.log("Starting local redeem...\n");

  const proxyAddress = process.env.POLYMARKET_PROXY_ADDRESS;
  if (!proxyAddress) {
    console.error("POLYMARKET_PROXY_ADDRESS not set in .env");
    process.exit(1);
  }
  console.log(`Proxy address: ${proxyAddress}\n`);

  const { results, errors } = await redeemAll();

  if (results.length === 0 && errors.length === 0) {
    console.log("Nothing to redeem — no resolved positions with balances.");
    return;
  }

  for (const r of results) {
    console.log(
      `Redeemed: ${r.title} (negRisk=${r.negRisk}) → tx ${r.txHash}`
    );
  }

  if (errors.length > 0) {
    console.log("\nErrors:");
    for (const e of errors) {
      console.log(`  - ${e}`);
    }
  }

  console.log(`\nDone. Redeemed ${results.length} market(s).`);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
