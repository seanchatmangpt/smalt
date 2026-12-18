#!/usr/bin/env bash
# Generate CycloneDX 1.6 CBOM/SBOM JSON from mix.lock and exposure_lens policy.
# Phase 0 honesty: stamps PHASE0_WORKSTATION and ga_eligible=false; never claims FIPS 140-3 CMVP.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${1:-$ROOT/var/sbom/smalt-cyclonedx-1.6-cbom.json}"
OPENSSL_BIN="${OPENSSL_BIN:-/usr/bin/openssl}"

LOCK_FILE="$ROOT/mix.lock"
if [ ! -f "$LOCK_FILE" ] || [ ! -r "$LOCK_FILE" ]; then
  echo "FAIL: missing or unreadable mix.lock at $LOCK_FILE" >&2
  exit 1
fi

if [ ! -x "$OPENSSL_BIN" ]; then
  echo "FAIL: openssl binary not executable: $OPENSSL_BIN" >&2
  exit 1
fi

json_escape() {
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  s="${s//$'\t'/\\t}"
  s="${s//$'\r'/\\r}"
  s="${s//$'\n'/\\n}"
  printf '%s' "$s"
}

LOCK_B64="$("$OPENSSL_BIN" dgst -sha512 -binary "$LOCK_FILE" | "$OPENSSL_BIN" base64 -A | tr '+/' '-_' | tr -d '=')"
if [ -z "$LOCK_B64" ]; then
  echo "FAIL: failed to compute SHA-512 digest for $LOCK_FILE" >&2
  exit 1
fi
LOCK_DIGEST="ni:///sha-512;$LOCK_B64"

POLICY_TOML="$ROOT/adapters/exposure_lens/generated/exposure_policy.toml"
POLICY_SHA="unavailable"
if [ -f "$POLICY_TOML" ]; then
  PARSED_SHA="$(grep -E '^source_graph_sha512[[:space:]]*=[[:space:]]*"' "$POLICY_TOML" | head -n 1 | sed -E 's/^source_graph_sha512[[:space:]]*=[[:space:]]*"(([^"\\]|\\.)*)".*/\1/' || true)"
  if [ -n "$PARSED_SHA" ]; then
    POLICY_SHA="$PARSED_SHA"
  fi
fi

LOCK_DIGEST_ESC="$(json_escape "$LOCK_DIGEST")"
POLICY_SHA_ESC="$(json_escape "$POLICY_SHA")"

OUT_DIR="$(dirname "$OUT")"
mkdir -p "$OUT_DIR"
TMP_OUT="$(mktemp "$OUT_DIR/.sbom.tmp.XXXXXX")"
trap 'rm -f "$TMP_OUT"' EXIT

cat > "$TMP_OUT" <<EOF
{
  "bomFormat": "CycloneDX",
  "specVersion": "1.6",
  "version": 1,
  "metadata": {
    "component": {
      "type": "application",
      "name": "smalt",
      "version": "26.12.18",
      "properties": [
        { "name": "smalt:key_custody_level", "value": "PHASE0_WORKSTATION" },
        { "name": "smalt:ga_eligible", "value": "false" },
        { "name": "smalt:fips_140_3_cmvp_validated", "value": "false" },
        { "name": "smalt:mix_lock_digest", "value": "$LOCK_DIGEST_ESC" },
        { "name": "smalt:exposure_policy_digest", "value": "$POLICY_SHA_ESC" }
      ]
    }
  },
  "components": [
    {
      "type": "cryptographic-asset",
      "name": "SHA-512-CHAIN-PHASE0",
      "cryptoProperties": {
        "assetType": "algorithm",
        "algorithmProperties": {
          "primitive": "hash",
          "oid": "2.16.840.1.101.3.4.2.3"
        }
      }
    },
    {
      "type": "cryptographic-asset",
      "name": "PROFILE-EU-NATO-HYBRID",
      "cryptoProperties": {
        "assetType": "protocol",
        "oid": "1.3.6.1.4.1.0.20.2"
      }
    }
  ]
}
EOF

mv -f "$TMP_OUT" "$OUT"
trap - EXIT

echo "PASS: wrote CycloneDX 1.6 CBOM/SBOM to $OUT"
