#!/usr/bin/env bash
# Hermetic IFR + external ni:///sha-512; seal wrapper for
# ~/smalt/adapters/exposure_lens.
# Enforces zero blank nodes (rapper + grep -c '_:' || true),
# EYE v11.23.1 forward-chaining closure, ggen 26.11.5 version check,
# and 100-char ni:///sha-512; digest via /usr/bin/openssl (0xE820 bypass).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TTL="${1:-$ROOT/schema/exposure_policy.ttl}"
OUT_TOML="${2:-$ROOT/generated/exposure_policy.toml}"
N3_RULES="$ROOT/rules/exposure_ifr.n3"
EYE_BIN="${EYE_BIN:-/Users/sac/.local/bin/eye}"
RAPPER_BIN="${RAPPER_BIN:-/opt/homebrew/bin/rapper}"
GGEN_BIN="${GGEN_BIN:-/Users/sac/.local/bin/ggen}"
OPENSSL_BIN="${OPENSSL_BIN:-/usr/bin/openssl}"

for bin in "$EYE_BIN" "$RAPPER_BIN" "$GGEN_BIN" "$OPENSSL_BIN"; do
  if [ ! -x "$bin" ]; then
    echo "[0xE605] REFUSED: required tool not found at $bin" >&2
    exit 1
  fi
done

# 0. Verify pinned ggen 26.11.5 (reject older Homebrew builds)
GGEN_VER="$("$GGEN_BIN" --version 2>&1 | head -n 1 || true)"
if ! echo "$GGEN_VER" | grep -qF '26.11.5'; then
  echo "[0xE605] REFUSED: expected ggen 26.11.5, got: $GGEN_VER" >&2
  exit 1
fi
echo "PASS [ggen]: $GGEN_VER"

# 1. Zero blank nodes via rapper (0xE880); guard grep -c with || true for pipefail
NT_TMP="$(mktemp /tmp/exp_nt_XXXXXX.nt)"
DERIVED="$(mktemp /tmp/exp_derived_XXXXXX.n3)"
SORTED_TTL="$(mktemp /tmp/exp_sorted_XXXXXX.ttl)"
trap 'rm -f "$NT_TMP" "$DERIVED" "$SORTED_TTL"' EXIT

"$RAPPER_BIN" -i turtle -o ntriples "$TTL" > "$NT_TMP" 2>/dev/null
BNODE_COUNT="$(grep -cE '(^|[[:space:]])_:' "$NT_TMP" || true)"
if [ "$BNODE_COUNT" -ne 0 ]; then
  echo "[0xE880] REFUSED: detected $BNODE_COUNT blank node triple(s) in $TTL" >&2
  exit 1
fi
echo "PASS [0xE880]: 0 blank nodes in $TTL"

# 2. Zero private HTTP/HTTPS ontology IRIs (0xE881)
# Extract every <http(s)://...> IRI token before filtering the allowlist so an
# allowlisted predicate (e.g. rdf:type, rdfs:seeAlso) cannot mask a private IRI
# in subject or object position, and anchor the prefix match with ^.../.
PRIVATE_HTTP="$(grep -oE '<https?://[^>]*>' "$NT_TMP" \
  | grep -vE '^<http://(www\.w3\.org|purl\.org|spdx\.org|qudt\.org)/' \
  | wc -l | tr -d ' ' || true)"
PRIVATE_HTTP="${PRIVATE_HTTP:-0}"
if [ "$PRIVATE_HTTP" -ne 0 ]; then
  echo "[0xE881] REFUSED: detected $PRIVATE_HTTP private HTTP(S) IRI(s) in $TTL" >&2
  exit 1
fi
echo "PASS [0xE881]: 0 private HTTP(S) IRIs in $TTL"

# 3. EYE v11.23.1 N3 forward-chaining IFR check (0xE812)
"$EYE_BIN" --quiet --nope "$TTL" "$N3_RULES" --pass > "$DERIVED" 2>/dev/null
if grep -qE 'earl:failed|http://www\.w3\.org/ns/earl#failed' "$DERIVED"; then
  echo "[0xE812] REFUSED: EYE IFR failures detected:" >&2
  cat "$DERIVED" >&2
  exit 1
fi
if ! grep -qE 'earl:passed|http://www\.w3\.org/ns/earl#passed' "$DERIVED"; then
  echo "[0xE812] REFUSED: EYE IFR produced zero earl:passed witnesses" >&2
  exit 1
fi
echo "PASS [EYE v11.23.1]: 0 earl:failed, positive witness verified"

# 4. Canonical ni:///sha-512; digest (14-char prefix + 86-char unpadded base64url = 100 chars, 0xE882)
LC_ALL=C sort -u "$NT_TMP" > "$SORTED_TTL"
DIGEST="ni:///sha-512;$("$OPENSSL_BIN" dgst -sha512 -binary "$SORTED_TTL" | "$OPENSSL_BIN" base64 -A | tr '+/' '-_' | tr -d '=')"
if [ "${#DIGEST}" -ne 100 ]; then
  echo "[0xE882] REFUSED: expected 100-char ni:///sha-512; URI, got ${#DIGEST}" >&2
  exit 1
fi
echo "PASS [0xE882]: $DIGEST"

# 5. Emit read-only 0444 generated/exposure_policy.toml
mkdir -p "$(dirname "$OUT_TOML")"
if [ -f "$OUT_TOML" ]; then
  chmod 0644 "$OUT_TOML"
fi

cat > "$OUT_TOML" <<EOF
# Read-only projection (chmod 0444) generated from schema/exposure_policy.ttl.
# Do not edit manually. Any byte drift triggers 0xE811.
[projection_seal]
source_graph_iri = "urn:uuid:0193c8a0-e201-7000-8000-000000000001"
source_graph_sha512 = "$DIGEST"
dcat_enabled = false
blank_nodes = 0
private_http_iris = 0
crypto_mode = "SHA-512-CHAIN-PHASE0"
drift_refusal = "0xE811"
ifr_refusal = "0xE812"

[exposure_policy]
drop_threshold_bps = 500
obs_window_days = 30
auto_renewal_notice_days = 120
materiality_floor_minor = 10000000
software_regime_flag = "PRE_ASU_2025_06_STAGED"
asu_2025_06_mandatory_utc = "2027-12-15T00:00:00Z"
eu_data_act_cutoff_utc = "2027-01-12T00:00:00Z"
contract_scope_class = "ENTERPRISE_MULTI_ENTITY"
crypto_profile_oid = "urn:oid:1.3.6.1.4.1.0.20.2"
key_custody_level = "PHASE0_WORKSTATION"
preservation_hold_active = false
egress_canary_max_leaks = 0
entitlement_mode = "P28_SIL_V3_JUSTFILE"

[verification_standing]
ga_eligible = false
earl_passed = 0
earl_failed = 0
earl_untested = 42
deferred_vectors = ["RW-ERRC-06", "RW-ERRC-10", "RW-ERRC-11", "GAP-APPL-12"]
EOF

chmod 0444 "$OUT_TOML"
echo "PASS [0444]: wrote $OUT_TOML"
