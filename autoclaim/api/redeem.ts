import type { VercelRequest, VercelResponse } from "@vercel/node";
import { ethers, BigNumber } from "ethers";

// ---------------------------------------------------------------------------
// Constants – Polygon PoS
// ---------------------------------------------------------------------------
const RPC_URL = process.env.RPC_URL || "https://polygon.llamarpc.com";

const PROXY_WALLET_FACTORY_ADDRESS =
  "0xaB45c5A4B0c941a2F231C04C3f49182e1A254052";
const USDC_ADDRESS = "0x2791bca1f2de4661ed88a30c99a7a9449aa84174";
const CTF_ADDRESS = "0x4D97DCd97eC945f40cF65F87097ACe5EA0476045";
const NEG_RISK_ADAPTER_ADDRESS =
  "0xd91E80cF2E7be2e162c6513ceD06f1dD0dA35296";

const DATA_API_BASE = "https://data-api.polymarket.com";

// ---------------------------------------------------------------------------
// Minimal ABIs
// ---------------------------------------------------------------------------
const proxyFactoryAbi = [
  {
    constant: false,
    inputs: [
      {
        components: [
          { name: "typeCode", type: "uint8" },
          { name: "to", type: "address" },
          { name: "value", type: "uint256" },
          { name: "data", type: "bytes" },
        ],
        name: "calls",
        type: "tuple[]",
      },
    ],
    name: "proxy",
    outputs: [{ name: "returnValues", type: "bytes[]" }],
    payable: true,
    stateMutability: "payable",
    type: "function",
  },
];

const ctfAbi = [
  "function redeemPositions(address collateralToken, bytes32 parentCollectionId, bytes32 conditionId, uint256[] indexSets)",
  "function payoutNumerators(bytes32 conditionId, uint256 index) view returns (uint256)",
  "function payoutDenominator(bytes32 conditionId) view returns (uint256)",
];

const negRiskAdapterAbi = [
  "function redeemPositions(bytes32 conditionId, uint256[] amounts)",
  "function balanceOf(address owner, uint256 id) view returns (uint256)",
];

// ---------------------------------------------------------------------------
// Types
// ---------------------------------------------------------------------------
interface GammaPosition {
  proxyWallet: string;
  asset: string;
  conditionId: string;
  size: number;
  curPrice: number;
  redeemable: boolean;
  negativeRisk: boolean;
  outcome: string;
  outcomeIndex: number;
  oppositeAsset: string;
  title: string;
}

interface RedeemResult {
  conditionId: string;
  negRisk: boolean;
  txHash: string;
  title: string;
}

interface ProxyCall {
  to: string;
  typeCode: number;
  data: string;
  value: number;
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

/** Retry with exponential backoff */
async function withRetry<T>(
  fn: () => Promise<T>,
  retries = 3,
  delayMs = 1000
): Promise<T> {
  for (let attempt = 0; attempt <= retries; attempt++) {
    try {
      return await fn();
    } catch (err) {
      if (attempt === retries) throw err;
      await new Promise((r) => setTimeout(r, delayMs * (attempt + 1)));
    }
  }
  throw new Error("unreachable");
}

/** Fetch winning redeemable positions from the Data API */
async function fetchRedeemablePositions(
  address: string
): Promise<GammaPosition[]> {
  return withRetry(async () => {
    const url = `${DATA_API_BASE}/positions?user=${address}&redeemable=true&sizeThreshold=0&limit=500`;
    const res = await fetch(url);
    if (!res.ok) throw new Error(`Data API positions failed: ${res.status}`);
    const positions = (await res.json()) as GammaPosition[];
    // Pre-filter: curPrice 0 = definite loser, skip before any RPC calls
    return positions.filter((p) => p.curPrice > 0);
  });
}

/**
 * Check on-chain if the user's outcome is a winner.
 * payoutNumerators(conditionId, outcomeIndex) > 0 means that outcome won.
 */
async function isWinningPosition(
  provider: ethers.providers.Provider,
  position: GammaPosition
): Promise<boolean> {
  const ctf = new ethers.Contract(CTF_ADDRESS, ctfAbi, provider);
  const denominator: BigNumber = await ctf.payoutDenominator(
    position.conditionId
  );
  if (denominator.isZero()) return false; // condition not resolved yet

  const numerator: BigNumber = await ctf.payoutNumerators(
    position.conditionId,
    position.outcomeIndex
  );
  return numerator.gt(0);
}

/** Encode a standard CTF redeem call */
function encodeRedeem(conditionId: string): string {
  const iface = new ethers.utils.Interface(ctfAbi);
  return iface.encodeFunctionData("redeemPositions", [
    USDC_ADDRESS,
    ethers.constants.HashZero,
    conditionId,
    [1, 2], // Redeem both YES and NO — only winners pay out
  ]);
}

/** Encode a neg-risk adapter redeem call */
function encodeRedeemNegRisk(
  conditionId: string,
  amounts: string[]
): string {
  const iface = new ethers.utils.Interface(negRiskAdapterAbi);
  return iface.encodeFunctionData("redeemPositions", [conditionId, amounts]);
}

/** Get neg-risk token balances for both outcomes */
async function getNegRiskBalances(
  provider: ethers.providers.Provider,
  proxyAddress: string,
  position: GammaPosition
): Promise<string[]> {
  const adapter = new ethers.Contract(
    NEG_RISK_ADAPTER_ADDRESS,
    negRiskAdapterAbi,
    provider
  );

  // Order tokens by outcomeIndex: index 0 first, index 1 second
  const token0 =
    position.outcomeIndex === 0 ? position.asset : position.oppositeAsset;
  const token1 =
    position.outcomeIndex === 0 ? position.oppositeAsset : position.asset;

  const bal0: BigNumber = await adapter.balanceOf(proxyAddress, token0);
  const bal1: BigNumber = await adapter.balanceOf(proxyAddress, token1);

  return [bal0.toString(), bal1.toString()];
}

// ---------------------------------------------------------------------------
// Core logic
// ---------------------------------------------------------------------------
export async function redeemAll(): Promise<{
  results: RedeemResult[];
  errors: string[];
}> {
  const privateKey = process.env.POLYMARKET_PRIVATE_KEY;
  const proxyAddress = process.env.POLYMARKET_PROXY_ADDRESS;

  if (!privateKey || !proxyAddress) {
    throw new Error(
      "Missing env vars: POLYMARKET_PRIVATE_KEY and POLYMARKET_PROXY_ADDRESS must be set"
    );
  }

  const provider = new ethers.providers.JsonRpcProvider(RPC_URL);
  const wallet = new ethers.Wallet(privateKey, provider);
  const factory = new ethers.Contract(
    PROXY_WALLET_FACTORY_ADDRESS,
    proxyFactoryAbi,
    wallet
  );

  // 1. Fetch redeemable positions from Data API
  console.log("Fetching redeemable positions...");
  const positions = await fetchRedeemablePositions(proxyAddress);
  console.log(`Found ${positions.length} redeemable position(s)`);
  if (positions.length === 0) {
    return { results: [], errors: [] };
  }

  // 2. Deduplicate by conditionId — keep first position for token info
  const positionsByCondition = new Map<string, GammaPosition>();
  for (const p of positions) {
    if (!positionsByCondition.has(p.conditionId)) {
      positionsByCondition.set(p.conditionId, p);
    }
  }
  console.log(`${positionsByCondition.size} unique market(s) to process\n`);

  // 3. Build proxy calls
  const proxyTxns: ProxyCall[] = [];
  const txnMeta: { conditionId: string; negRisk: boolean; title: string }[] =
    [];
  const errors: string[] = [];

  let idx = 0;
  for (const [conditionId, position] of positionsByCondition) {
    idx++;
    console.log(
      `[${idx}/${positionsByCondition.size}] ${position.title} (negRisk=${position.negativeRisk})`
    );
    try {
      // Check on-chain if this outcome actually won
      console.log("  Checking on-chain payout...");
      const winner = await withRetry(() =>
        isWinningPosition(provider, position)
      );
      if (!winner) {
        console.log("  Skipped — losing position");
        continue;
      }
      console.log("  Confirmed winner");

      if (position.negativeRisk) {
        console.log("  Checking neg-risk balances...");
        const amounts = await withRetry(() =>
          getNegRiskBalances(provider, proxyAddress, position)
        );
        console.log(`  Balances: [${amounts.join(", ")}]`);
        if (amounts.every((a) => a === "0")) {
          console.log("  Skipped — zero balance");
          continue;
        }

        proxyTxns.push({
          to: NEG_RISK_ADAPTER_ADDRESS,
          typeCode: 1,
          data: encodeRedeemNegRisk(conditionId, amounts),
          value: 0,
        });
      } else {
        proxyTxns.push({
          to: CTF_ADDRESS,
          typeCode: 1,
          data: encodeRedeem(conditionId),
          value: 0,
        });
      }

      txnMeta.push({
        conditionId,
        negRisk: position.negativeRisk,
        title: position.title,
      });
      console.log("  Queued for redemption");
    } catch (err: unknown) {
      const msg = err instanceof Error ? err.message : String(err);
      errors.push(`${position.title} (${conditionId}): ${msg}`);
      console.log(`  Error: ${msg}`);
    }
  }

  const results: RedeemResult[] = [];

  if (proxyTxns.length === 0) {
    console.log("\nNo positions with balances to redeem.");
    return { results, errors };
  }

  // 4. Submit batched transaction with dynamic gas pricing + retry
  console.log(`\nSubmitting batch of ${proxyTxns.length} redemption(s)...`);
  try {
    const tx = await withRetry(async () => {
      console.log("Fetching gas price...");
      const gasPrice = await provider.getGasPrice();
      const bufferedGas = gasPrice.mul(120).div(100); // 20% buffer
      console.log(
        `Gas price: ${ethers.utils.formatUnits(bufferedGas, "gwei")} gwei`
      );

      console.log("Sending transaction...");
      return factory.proxy(proxyTxns, { gasPrice: bufferedGas });
    }, 3, 12000); // retry up to 3 times, 12s delay (rate limit says 10s)

    console.log(`Tx submitted: ${tx.hash}`);
    console.log("Waiting for confirmation...");
    await withRetry(() => tx.wait(), 3, 12000);
    console.log("Confirmed!");

    for (const meta of txnMeta) {
      results.push({ ...meta, txHash: tx.hash });
    }
  } catch (err: unknown) {
    const msg = err instanceof Error ? err.message : String(err);
    errors.push(`Batch transaction failed: ${msg}`);
    console.log(`Transaction failed: ${msg}`);
  }

  return { results, errors };
}

// ---------------------------------------------------------------------------
// Vercel serverless handler — supports GET (cron) and POST (manual)
// ---------------------------------------------------------------------------
export default async function handler(
  req: VercelRequest,
  res: VercelResponse
) {
  // Auth: Vercel cron sends CRON_SECRET, manual calls use AUTH_TOKEN
  const cronSecret = process.env.CRON_SECRET;
  const authToken = process.env.AUTH_TOKEN;
  const provided = req.headers.authorization?.replace("Bearer ", "");

  if (req.method === "GET") {
    // Cron invocation — verify CRON_SECRET
    if (cronSecret && provided !== cronSecret) {
      return res.status(401).json({ error: "Unauthorized" });
    }
  } else if (req.method === "POST") {
    // Manual invocation — verify AUTH_TOKEN
    if (authToken && provided !== authToken) {
      return res.status(401).json({ error: "Unauthorized" });
    }
  } else {
    return res.status(405).json({ error: "Method not allowed." });
  }

  try {
    const { results, errors } = await redeemAll();

    return res.status(200).json({
      redeemed: results.length,
      transactions: results,
      errors,
    });
  } catch (err: unknown) {
    const msg = err instanceof Error ? err.message : String(err);
    return res.status(500).json({ error: msg });
  }
}
