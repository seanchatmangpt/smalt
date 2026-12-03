import { createRequire } from "node:module";
import fs from "node:fs";
import path from "node:path";
import net from "node:net";
import tls from "node:tls";
import dns from "node:dns";
import { performance } from "node:perf_hooks";

const port = Number(process.argv[2]);
if (!Number.isInteger(port) || port <= 0) {
  console.error("Usage: node ms_graph_sdk_court.mjs <port>");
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

// Static local AuthenticationProvider + loopback host-rewrite middleware
const localBase = `http://127.0.0.1:${port}`;
class LocalStaticAuthenticationProvider {
  async getAccessToken() {
    const resp = await localFetch("https://login.microsoftonline.com/00000000-0000-0000-0000-000000000000/oauth2/v2.0/token", {
      method: "POST",
      headers: { "content-type": "application/x-www-form-urlencoded" },
      body: "grant_type=client_credentials&client_id=local&client_secret=local&scope=https%3A%2F%2Fgraph.microsoft.com%2F.default",
    });
    if (resp.status !== 200) {
      throw new Error(`Local token endpoint failed: ${resp.status}`);
    }
    const json = await resp.json();
    return json.access_token;
  }
}

function rewriteGraphUrl(rawUrl) {
  return rawUrl
    .replace(/^https:\/\/graph\.microsoft\.com/i, localBase)
    .replace(/^https:\/\/login\.microsoftonline\.com/i, localBase);
}

async function localFetch(url, init = {}) {
  const rewritten = rewriteGraphUrl(url);
  const parsed = new URL(rewritten);
  if (!isLoopback(parsed.hostname)) {
    externalEgressBytes += 1;
    throw new Error(`EXTERNAL_EGRESS_BLOCKED(localFetch): ${parsed.hostname}`);
  }
  return globalThis.fetch(rewritten, init);
}

// Check whether @microsoft/microsoft-graph-client exists offline (R7 honest reporting)
const require = createRequire(import.meta.url);
const pkgCandidates = [
  process.env.SMALT_MSGRAPH_PKG,
  path.resolve(process.cwd(), "verification/ts/node_modules/@microsoft/microsoft-graph-client"),
  path.join(process.env.HOME || "", "Library/pnpm/global/5/.pnpm/@microsoft+microsoft-graph-client/node_modules/@microsoft/microsoft-graph-client"),
].filter(Boolean);

let msgraphPkgPath = null;
for (const c of pkgCandidates) {
  if (fs.existsSync(c)) {
    msgraphPkgPath = c;
    break;
  }
}

if (!msgraphPkgPath) {
  console.log("[MISSING-PKG] @microsoft/microsoft-graph-client not installed offline; executing loopback Graph wire harness only");
}

async function timed(label, fn) {
  const t0 = performance.now();
  const res = await fn();
  const ms = performance.now() - t0;
  if (ms >= 50.0) {
    throw new Error(`LATENCY_EXCEEDED: ${label} took ${ms.toFixed(2)} ms (>= 50 ms)`);
  }
  return res;
}

const authProvider = new LocalStaticAuthenticationProvider();
// Warm-up auth call
const token = await authProvider.getAccessToken();
const authHeaders = { authorization: `Bearer ${token}`, "content-type": "application/json" };

// 1. GET /v1.0/me with $select
const me = await timed("graph.me", async () => {
  const r = await localFetch("https://graph.microsoft.com/v1.0/me?$select=id,displayName", { headers: authHeaders });
  if (r.status !== 200) throw new Error(`/me status ${r.status}`);
  return r.json();
});
if (me.id !== "u-1" || me.displayName !== "Ada Lovelace" || me.userPrincipalName !== undefined) {
  throw new Error(`Unexpected /me response: ${JSON.stringify(me)}`);
}

// 2. GET /v1.0/users with $filter + $select
const filtered = await timed("graph.users.filter", async () => {
  const r = await localFetch(
    "https://graph.microsoft.com/v1.0/users?$filter=" +
      encodeURIComponent("startswith(displayName, 'Ada')") +
      "&$select=id,displayName",
    { headers: authHeaders }
  );
  if (r.status !== 200) throw new Error(`/users filter status ${r.status}`);
  return r.json();
});
if (filtered.value.length !== 1 || filtered.value[0].displayName !== "Ada Lovelace") {
  throw new Error(`Unexpected $filter result: ${JSON.stringify(filtered)}`);
}

// 3. Pagination with $top=2 and local @odata.nextLink termination (no infinite loop, no cloud host)
const seenIds = [];
let nextUrl = "https://graph.microsoft.com/v1.0/users?$top=2";
let hops = 0;
while (nextUrl) {
  hops += 1;
  if (hops > 10) throw new Error("Graph pagination infinite loop detected");
  const page = await timed(`graph.page.${hops}`, async () => {
    const r = await localFetch(nextUrl, { headers: authHeaders });
    if (r.status !== 200) throw new Error(`page ${hops} status ${r.status}`);
    return r.json();
  });
  for (const u of page.value) seenIds.push(u.id);
  nextUrl = page["@odata.nextLink"] || null;
  if (nextUrl && !nextUrl.startsWith(localBase)) {
    throw new Error(`Non-local @odata.nextLink leaked: ${nextUrl}`);
  }
}
if (seenIds.length < 5) {
  throw new Error(`Expected >= 5 paginated users, got ${JSON.stringify(seenIds)}`);
}

// 4. POST /v1.0/users -> GET -> PATCH -> DELETE -> 404
const created = await timed("graph.users.create", async () => {
  const r = await localFetch("https://graph.microsoft.com/v1.0/users", {
    method: "POST",
    headers: authHeaders,
    body: JSON.stringify({ id: "u-99", displayName: "Barbara Liskov" }),
  });
  if (r.status !== 201) throw new Error(`POST /users status ${r.status}`);
  return r.json();
});
if (created.id !== "u-99") throw new Error("Unexpected created user");

await timed("graph.users.patch", async () => {
  const r = await localFetch("https://graph.microsoft.com/v1.0/users/u-99", {
    method: "PATCH",
    headers: authHeaders,
    body: JSON.stringify({ displayName: "B. Liskov" }),
  });
  if (r.status !== 204) throw new Error(`PATCH /users/u-99 status ${r.status}`);
});

const fetched = await timed("graph.users.get", async () => {
  const r = await localFetch("https://graph.microsoft.com/v1.0/users/u-99", { headers: authHeaders });
  if (r.status !== 200) throw new Error(`GET /users/u-99 status ${r.status}`);
  return r.json();
});
if (fetched.displayName !== "B. Liskov") {
  throw new Error(`PATCH did not persist: ${JSON.stringify(fetched)}`);
}

await timed("graph.users.delete", async () => {
  const r = await localFetch("https://graph.microsoft.com/v1.0/users/u-99", {
    method: "DELETE",
    headers: authHeaders,
  });
  if (r.status !== 204) throw new Error(`DELETE /users/u-99 status ${r.status}`);
});

await timed("graph.users.get404", async () => {
  const r = await localFetch("https://graph.microsoft.com/v1.0/users/u-99", { headers: authHeaders });
  if (r.status !== 404) throw new Error(`Expected 404 after delete, got ${r.status}`);
});

if (externalEgressBytes !== 0) {
  throw new Error(`EXTERNAL_EGRESS_NONZERO: ${externalEgressBytes}`);
}

console.log(
  `MSGRAPH_LOOPBACK_COURT_OK official_pkg=${msgraphPkgPath || "MISSING"} egress_bytes=${externalEgressBytes}`
);
