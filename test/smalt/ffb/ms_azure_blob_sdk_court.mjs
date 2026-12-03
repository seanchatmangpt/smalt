import { createRequire } from "node:module";
import fs from "node:fs";
import path from "node:path";
import net from "node:net";
import tls from "node:tls";
import dns from "node:dns";
import { performance } from "node:perf_hooks";

const port = Number(process.argv[2]);
if (!Number.isInteger(port) || port <= 0) {
  console.error("Usage: node ms_azure_blob_sdk_court.mjs <port>");
  process.exit(2);
}

// --- 0 B External Egress Guard ---
let externalEgressBytes = 0;
const isLoopback = (host) =>
  host === "127.0.0.1" || host === "::1" || host === "localhost" || host === "::ffff:127.0.0.1";

const origNetConnect = net.Socket.prototype.connect;
net.Socket.prototype.connect = function (...args) {
  const opts = typeof args[0] === "object" && args[0] !== null ? args[0] : {};
  const host = opts.host || (typeof args[1] === "string" ? args[1] : "127.0.0.1");
  if (!isLoopback(host)) {
    externalEgressBytes += 1;
    throw new Error(`EXTERNAL_EGRESS_BLOCKED(net): ${host}`);
  }
  return origNetConnect.apply(this, args);
};

const origTlsConnect = tls.connect;
tls.connect = function (...args) {
  const opts = typeof args[0] === "object" && args[0] !== null ? args[0] : {};
  const host = opts.host || (typeof args[1] === "string" ? args[1] : "");
  if (!isLoopback(host)) {
    externalEgressBytes += 1;
    throw new Error(`EXTERNAL_EGRESS_BLOCKED(tls): ${host}`);
  }
  return origTlsConnect.apply(this, args);
};

const origDnsLookup = dns.lookup;
dns.lookup = function (hostname, ...rest) {
  if (!isLoopback(hostname)) {
    externalEgressBytes += 1;
    const cb = rest[rest.length - 1];
    if (typeof cb === "function") {
      cb(new Error(`EXTERNAL_EGRESS_BLOCKED(dns): ${hostname}`));
      return;
    }
    throw new Error(`EXTERNAL_EGRESS_BLOCKED(dns): ${hostname}`);
  }
  return origDnsLookup.call(this, hostname, ...rest);
};

const origFetch = globalThis.fetch;
globalThis.fetch = async function (input, init) {
  const u = new URL(typeof input === "string" ? input : input.url);
  if (!isLoopback(u.hostname)) {
    externalEgressBytes += 1;
    throw new Error(`EXTERNAL_EGRESS_BLOCKED(fetch): ${u.hostname}`);
  }
  return origFetch.call(this, input, init);
};

// --- Offline @azure/storage-blob Resolver ---
const require = createRequire(import.meta.url);
const candidates = [
  process.env.SMALT_AZURE_BLOB_PKG,
  path.resolve(process.cwd(), "verification/ts/node_modules/@azure/storage-blob"),
  path.join(process.env.HOME || "", "Library/pnpm/global/5/.pnpm/@azure+storage-blob@12.28.0/node_modules/@azure/storage-blob"),
].filter(Boolean);

let sdkPath = null;
for (const c of candidates) {
  if (fs.existsSync(c)) {
    sdkPath = c;
    break;
  }
}

if (!sdkPath) {
  console.log("[MISSING-PKG] @azure/storage-blob not found offline");
  process.exit(3);
}

const { BlobServiceClient, StorageSharedKeyCredential } = require(sdkPath);
const account = "devstoreaccount1";
const key = "Eby8vdM02xNOcqFlqUwJPLlmEtlCDXJ1OUzFT50uSRZ6IFsuFq2UVErCz4I6tq/K1SZFPTOtr/KBHBeksoGMGw==";
const cred = new StorageSharedKeyCredential(account, key);

async function timed(label, fn) {
  const t0 = performance.now();
  const res = await fn();
  const ms = performance.now() - t0;
  if (ms >= 50.0) {
    throw new Error(`LATENCY_EXCEEDED: ${label} took ${ms.toFixed(2)} ms (>= 50 ms)`);
  }
  return { res, ms };
}

async function runMode(label, serviceUrl) {
  const svc = new BlobServiceClient(serviceUrl, cred);
  const cname = `js-${label}-${Date.now()}`;
  const container = svc.getContainerClient(cname);

  // Warm-up service properties call
  await svc.getProperties();

  await timed(`${label}.createContainer`, () => container.create());
  await timed(`${label}.getContainerProps`, () => container.getProperties());

  const listedContainers = [];
  await timed(`${label}.listContainers`, async () => {
    for await (const c of svc.listContainers({ prefix: `js-${label}` })) {
      listedContainers.push(c.name);
    }
  });
  if (!listedContainers.includes(cname)) {
    throw new Error(`${label}.listContainers missing ${cname}: ${JSON.stringify(listedContainers)}`);
  }

  const blob = container.getBlockBlobClient("dir/file.bin");
  const payload = Buffer.from("node-azure-storage-blob-sovereign-payload");
  await timed(`${label}.uploadData`, () => blob.uploadData(payload));

  const dl = await timed(`${label}.downloadToBuffer`, () => blob.downloadToBuffer());
  if (!dl.res.equals(payload)) {
    throw new Error(`${label}.downloadToBuffer mismatch`);
  }

  // Stage block + commit block list + getBlockList
  const blkBlob = container.getBlockBlobClient("staged.bin");
  const b1 = Buffer.from("part-one-");
  const b2 = Buffer.from("part-two");
  const id1 = Buffer.from("blk-0001").toString("base64");
  const id2 = Buffer.from("blk-0002").toString("base64");

  await timed(`${label}.stageBlock1`, () => blkBlob.stageBlock(id1, b1, b1.length));
  await timed(`${label}.stageBlock2`, () => blkBlob.stageBlock(id2, b2, b2.length));
  await timed(`${label}.commitBlockList`, () => blkBlob.commitBlockList([id1, id2]));

  const blkList = await timed(`${label}.getBlockList`, () => blkBlob.getBlockList("committed"));
  if (!blkList.res.committedBlocks || blkList.res.committedBlocks.length !== 2) {
    throw new Error(`${label}.getBlockList unexpected: ${JSON.stringify(blkList.res)}`);
  }

  const blkDl = await timed(`${label}.downloadBlockBlob`, () => blkBlob.downloadToBuffer());
  if (blkDl.res.toString() !== "part-one-part-two") {
    throw new Error(`${label}.downloadBlockBlob mismatch: ${blkDl.res.toString()}`);
  }

  // Conditional delete({ ifMatch: stale }) -> 412, then valid delete -> 202
  let got412 = false;
  await timed(`${label}.deleteStaleIfMatch412`, async () => {
    try {
      await blob.delete({ conditions: { ifMatch: '"0xDEADBEEF"' } });
    } catch (e) {
      if (e?.statusCode === 412) {
        got412 = true;
      } else {
        throw e;
      }
    }
  });
  if (!got412) {
    throw new Error(`${label}.deleteStaleIfMatch412 did not fail with 412`);
  }

  await timed(`${label}.deleteBlob`, () => blob.delete());
  await timed(`${label}.deleteContainer`, () => container.delete());
}

await runMode("pathstyle", `http://127.0.0.1:${port}/${account}`);
await runMode("rootstyle", `http://127.0.0.1:${port}`);

if (externalEgressBytes !== 0) {
  throw new Error(`EXTERNAL_EGRESS_NONZERO: ${externalEgressBytes}`);
}

console.log(`NODE_AZURE_STORAGE_BLOB_COURT_OK pkg=${sdkPath} egress_bytes=${externalEgressBytes}`);
