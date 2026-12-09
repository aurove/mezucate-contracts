import { getAddress, isAddress } from "ethers";
import type { HardhatRuntimeEnvironment } from "hardhat/types";

const PUBLIC_NETWORKS = new Set(["testnet", "mainnet"]);
const SOURCIFY_API = "https://sourcify.dev/server";

export interface VerifyRequest {
  name: string;
  address: string;
  constructorArguments?: readonly unknown[];
  contract?: string;
  creationTransactionHash?: string;
}

type JsonRecord = Record<string, unknown>;

function parseBooleanEnv(name: string, fallback: boolean): boolean {
  const value = process.env[name]?.trim().toLowerCase();
  if (!value) return fallback;
  if (value === "true" || value === "1") return true;
  if (value === "false" || value === "0") return false;
  throw new Error(`${name} must be true or false; received: ${process.env[name]}`);
}

function parseIntegerEnv(name: string, fallback: number): number {
  const raw = process.env[name]?.trim();
  if (!raw) return fallback;
  const parsed = Number.parseInt(raw, 10);
  if (Number.isNaN(parsed) || parsed < 0) {
    throw new Error(`${name} must be a non-negative integer; received: ${raw}`);
  }
  return parsed;
}

function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function errorMessage(error: unknown): string {
  return error instanceof Error ? error.message : String(error);
}

function isRecord(value: unknown): value is JsonRecord {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function sourcifyApi(): string {
  return (process.env.SOURCIFY_API_URL?.trim() || SOURCIFY_API).replace(/\/$/, "");
}

function isAlreadyVerified(message: string): boolean {
  return /already verified/i.test(message);
}

function isPermanentMismatch(message: string): boolean {
  return /bytecode does not match|does not match the deployed|deployed bytecode mismatch|fail - unable to verify/i.test(
    message,
  );
}

function encodeableArgs(args: readonly unknown[] | undefined): unknown[] {
  if (!args) return [];
  return args.map((value) => {
    if (typeof value === "bigint") return value.toString();
    if (typeof value === "string" && isAddress(value)) return getAddress(value);
    return value;
  });
}

async function runWithRetry(
  hre: HardhatRuntimeEnvironment,
  label: string,
  action: () => Promise<void>,
): Promise<boolean> {
  const attempts = Math.max(1, parseIntegerEnv("VERIFY_RETRIES", 4));
  const retryMs = parseIntegerEnv("VERIFY_RETRY_MS", 8_000);
  let lastMessage = "";

  for (let attempt = 1; attempt <= attempts; attempt += 1) {
    try {
      await action();
      hre.deployments.log(`${label}: verified`);
      return true;
    } catch (error) {
      lastMessage = errorMessage(error);
      if (isAlreadyVerified(lastMessage)) {
        hre.deployments.log(`${label}: already verified`);
        return true;
      }
      if (isPermanentMismatch(lastMessage) || attempt === attempts) {
        hre.deployments.log(`${label}: verification failed: ${lastMessage}`);
        return false;
      }
      hre.deployments.log(
        `${label}: verification attempt ${attempt}/${attempts} failed; retrying in ${retryMs}ms`,
      );
      await sleep(retryMs);
    }
  }

  hre.deployments.log(`${label}: verification failed: ${lastMessage}`);
  return false;
}

export function verificationEnabled(networkName: string): boolean {
  if (!PUBLIC_NETWORKS.has(networkName)) return false;
  if (parseBooleanEnv("SKIP_VERIFY", false)) return false;
  return parseBooleanEnv("VERIFY", true);
}

export function verificationIsStrict(): boolean {
  return parseBooleanEnv("VERIFY_STRICT", false);
}

function chainIdOf(hre: HardhatRuntimeEnvironment): number {
  const chainId = hre.network.config.chainId;
  if (!chainId) throw new Error(`Network ${hre.network.name} has no chainId`);
  return chainId;
}

function blockscoutApiUrl(hre: HardhatRuntimeEnvironment): string {
  const chainId = chainIdOf(hre);
  const custom = hre.config.etherscan.customChains.find((chain) => chain.chainId === chainId);
  if (!custom?.urls.apiURL) {
    throw new Error(`No Mezo Blockscout API URL configured for chain ${chainId}`);
  }
  return custom.urls.apiURL;
}

async function readJson(response: Response): Promise<unknown> {
  const text = await response.text();
  if (!text) return undefined;
  try {
    return JSON.parse(text) as unknown;
  } catch {
    throw new Error(
      `Non-JSON response from ${response.url} (${response.status}): ${text.slice(0, 180)}`,
    );
  }
}

function sourcifyMatch(body: unknown): boolean {
  if (!isRecord(body)) return false;
  const match = body.match ?? body.runtimeMatch;
  if (typeof match === "string") {
    return match !== "" && match.toLowerCase() !== "null" && match !== "none";
  }
  const contract = body.contract;
  if (isRecord(contract)) return sourcifyMatch(contract);
  return false;
}

async function sourcifyLookup(chainId: number, address: string): Promise<boolean> {
  const response = await fetch(`${sourcifyApi()}/v2/contract/${chainId}/${address}`, {
    headers: { Accept: "application/json" },
  });
  const body = await readJson(response);
  if (response.status === 404) return false;
  if (!response.ok) {
    const message = isRecord(body) ? String(body.message ?? JSON.stringify(body)) : String(body);
    throw new Error(`Sourcify lookup failed (${response.status}): ${message}`);
  }
  return sourcifyMatch(body);
}

async function compilerInput(
  hre: HardhatRuntimeEnvironment,
  contract: string,
): Promise<{ compilerVersion: string; stdJsonInput: JsonRecord; contractIdentifier: string }> {
  const buildInfo = await hre.artifacts.getBuildInfo(contract);
  if (!buildInfo) {
    throw new Error(`No Hardhat build-info for ${contract}; compile before verifying`);
  }
  const input = buildInfo.input as unknown as JsonRecord;
  return {
    compilerVersion: buildInfo.solcLongVersion,
    contractIdentifier: contract,
    stdJsonInput: {
      language: input.language,
      sources: input.sources,
      settings: input.settings,
    },
  };
}

async function submitSourcifyV2(
  hre: HardhatRuntimeEnvironment,
  chainId: number,
  address: string,
  contract: string,
  creationTransactionHash?: string,
): Promise<string | undefined> {
  const payload = await compilerInput(hre, contract);
  const body: JsonRecord = {
    stdJsonInput: payload.stdJsonInput,
    compilerVersion: payload.compilerVersion,
    contractIdentifier: payload.contractIdentifier,
  };
  if (creationTransactionHash && /^0x[a-fA-F0-9]{64}$/.test(creationTransactionHash)) {
    body.creationTransactionHash = creationTransactionHash;
  }

  const response = await fetch(`${sourcifyApi()}/v2/verify/${chainId}/${address}`, {
    method: "POST",
    headers: { Accept: "application/json", "Content-Type": "application/json" },
    body: JSON.stringify(body),
  });
  const json = await readJson(response);

  if (response.status === 409) {
    hre.deployments.log(`Sourcify already has ${address}`);
    return undefined;
  }
  if (response.status !== 202 || !isRecord(json) || typeof json.verificationId !== "string") {
    const message = isRecord(json) ? String(json.message ?? JSON.stringify(json)) : String(json);
    throw new Error(`Sourcify v2 submit failed (${response.status}): ${message}`);
  }
  return json.verificationId;
}

async function waitForSourcifyJob(verificationId: string): Promise<void> {
  const timeoutMs = parseIntegerEnv("VERIFY_SOURCIFY_TIMEOUT_MS", 180_000);
  const pollMs = parseIntegerEnv("VERIFY_SOURCIFY_POLL_MS", 3_000);
  const started = Date.now();

  while (Date.now() - started < timeoutMs) {
    const response = await fetch(`${sourcifyApi()}/v2/verify/${verificationId}`, {
      headers: { Accept: "application/json" },
    });
    const json = await readJson(response);
    if (!response.ok || !isRecord(json)) {
      throw new Error(`Sourcify job poll failed (${response.status}): ${JSON.stringify(json)}`);
    }
    if (json.isJobCompleted === false) {
      await sleep(pollMs);
      continue;
    }
    if (isRecord(json.error)) {
      throw new Error(
        `Sourcify verification failed: ${String(json.error.message ?? JSON.stringify(json.error))}`,
      );
    }
    if (sourcifyMatch(json)) return;
    throw new Error(`Sourcify job completed without a match: ${JSON.stringify(json)}`);
  }
  throw new Error(`Sourcify verification timed out after ${timeoutMs}ms (${verificationId})`);
}

function blockscoutImportMessage(json: unknown): string {
  if (!isRecord(json)) return String(json);
  return String(json.message ?? json.result ?? JSON.stringify(json));
}

function isSuccessfulImport(json: unknown, message: string): boolean {
  return isAlreadyVerified(message) || (isRecord(json) && json.status === "1");
}

async function sourcifyContractFiles(
  chainId: number,
  address: string,
): Promise<{ metadata: JsonRecord; sources: Record<string, JsonRecord> }> {
  const response = await fetch(
    `${sourcifyApi()}/v2/contract/${chainId}/${address}?fields=metadata,sources`,
    { headers: { Accept: "application/json" } },
  );
  const json = await readJson(response);
  if (!response.ok || !isRecord(json) || !isRecord(json.metadata) || !isRecord(json.sources)) {
    throw new Error(`Could not fetch Sourcify files for ${address}: ${JSON.stringify(json)}`);
  }
  const sources: Record<string, JsonRecord> = {};
  for (const [path, file] of Object.entries(json.sources)) {
    if (isRecord(file)) sources[path] = file;
  }
  return { metadata: json.metadata, sources };
}

async function importToBlockscout(hre: HardhatRuntimeEnvironment, address: string): Promise<void> {
  const apiUrl = blockscoutApiUrl(hre);
  const lookup = new URL(apiUrl);
  lookup.searchParams.set("module", "contract");
  lookup.searchParams.set("action", "verify_via_sourcify");
  lookup.searchParams.set("addressHash", address);

  const lookupResponse = await fetch(lookup, { headers: { Accept: "application/json" } });
  const lookupJson = await readJson(lookupResponse);
  const lookupMessage = blockscoutImportMessage(lookupJson);
  if (isSuccessfulImport(lookupJson, lookupMessage)) return;

  const { metadata, sources } = await sourcifyContractFiles(chainIdOf(hre), address);
  const form = new FormData();
  form.append("addressHash", address);
  form.append(
    "files[0]",
    new Blob([JSON.stringify(metadata)], { type: "application/json" }),
    "metadata.json",
  );
  let index = 1;
  for (const [path, file] of Object.entries(sources)) {
    const content = typeof file.content === "string" ? file.content : "";
    form.append(`files[${index}]`, new Blob([content], { type: "text/plain" }), path);
    index += 1;
  }

  const post = new URL(apiUrl);
  post.searchParams.set("module", "contract");
  post.searchParams.set("action", "verify_via_sourcify");
  const response = await fetch(post, { method: "POST", body: form });
  const json = await readJson(response);
  const message = blockscoutImportMessage(json);
  if (isSuccessfulImport(json, message)) return;
  if (/invalid http error json response/i.test(message)) {
    throw new Error(
      `Blockscout Sourcify import failed: Mezo's explorer still talks to Sourcify API v1, which is retired. The contract is on Sourcify v2 at ${sourcifyApi()}/v2/contract/${chainIdOf(hre)}/${address}`,
    );
  }
  throw new Error(`Blockscout Sourcify import failed (${response.status}): ${message}`);
}

export async function waitForExplorerIndexing(hre: HardhatRuntimeEnvironment): Promise<void> {
  const delayMs = parseIntegerEnv("VERIFY_DELAY_MS", 2_000);
  if (delayMs === 0) return;
  hre.deployments.log(`Waiting ${delayMs}ms before explorer verification`);
  await sleep(delayMs);
}

async function verifyOnBlockscout(
  hre: HardhatRuntimeEnvironment,
  request: VerifyRequest,
  address: string,
): Promise<boolean> {
  const force = parseBooleanEnv("VERIFY_FORCE", false);
  return runWithRetry(hre, `${request.name} (Blockscout)`, () =>
    hre.run("verify:etherscan", {
      address,
      constructorArgsParams: encodeableArgs(request.constructorArguments),
      contract: request.contract,
      force,
    }),
  );
}

async function verifyOnSourcify(
  hre: HardhatRuntimeEnvironment,
  request: VerifyRequest,
  chainId: number,
  address: string,
): Promise<boolean> {
  try {
    if (await sourcifyLookup(chainId, address)) {
      hre.deployments.log(`${request.name} (Sourcify): already verified (${address})`);
      return true;
    }
    hre.deployments.log(`${request.name} (Sourcify): submitting v2 (${address})`);
    const verificationId = await submitSourcifyV2(
      hre,
      chainId,
      address,
      request.contract!,
      request.creationTransactionHash,
    );
    if (verificationId) {
      hre.deployments.log(`${request.name} (Sourcify): job ${verificationId}`);
      await waitForSourcifyJob(verificationId);
    }
    hre.deployments.log(`${request.name} (Sourcify): verified`);
    return true;
  } catch (error) {
    hre.deployments.log(`${request.name} (Sourcify): verification failed: ${errorMessage(error)}`);
    return false;
  }
}

/**
 * 1. Verify directly on Mezo Blockscout (Hardhat Standard JSON).
 * 2. Verify on Sourcify API v2.
 * 3. Import the Sourcify match into Mezo Blockscout.
 */
export async function verifyOnPublicNetworks(
  hre: HardhatRuntimeEnvironment,
  request: VerifyRequest,
): Promise<boolean> {
  if (!verificationEnabled(hre.network.name)) return true;
  if (!request.address || !isAddress(request.address)) {
    hre.deployments.log(`${request.name}: skipping verification; no contract address`);
    return true;
  }
  if (!request.contract) {
    hre.deployments.log(`${request.name}: skipping verification; missing contract FQN`);
    return false;
  }

  const chainId = chainIdOf(hre);
  const checksum = getAddress(request.address);

  const blockscoutOk = await verifyOnBlockscout(hre, request, checksum);
  const sourcifyOk = await verifyOnSourcify(hre, request, chainId, checksum);

  if (sourcifyOk) {
    try {
      hre.deployments.log(
        `${request.name}: importing Sourcify match ${checksum} into Mezo Blockscout`,
      );
      await importToBlockscout(hre, checksum);
      hre.deployments.log(`${request.name}: Sourcify import submitted`);
    } catch (error) {
      hre.deployments.log(`${request.name}: Sourcify import failed: ${errorMessage(error)}`);
    }
  }

  if (blockscoutOk || sourcifyOk) return true;
  hre.deployments.log(`${request.name}: verification failed on Blockscout and Sourcify`);
  return false;
}

export async function verifyAll(
  hre: HardhatRuntimeEnvironment,
  requests: VerifyRequest[],
): Promise<void> {
  if (!verificationEnabled(hre.network.name)) {
    hre.deployments.log(`Skipping Mezo explorer verification on ${hre.network.name}`);
    return;
  }

  await waitForExplorerIndexing(hre);
  const failed: string[] = [];
  for (const request of requests) {
    const ok = await verifyOnPublicNetworks(hre, request);
    if (!ok) failed.push(request.name);
  }

  if (failed.length === 0) {
    hre.deployments.log("Mezo explorer verification: all contracts submitted");
    return;
  }

  const summary = `Mezo explorer verification failed for: ${failed.join(", ")}`;
  if (verificationIsStrict()) {
    throw new Error(summary);
  }
  hre.deployments.log(
    `${summary}. Deploy continues; re-run with --tags Verify or set VERIFY_STRICT=true.`,
  );
}
