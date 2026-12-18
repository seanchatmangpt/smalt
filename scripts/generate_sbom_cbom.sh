#!/usr/bin/env bash
# Generate CycloneDX 1.6 CBOM/SBOM JSON from mix.lock and exposure_lens policy.
# Phase 0 honesty: stamps PHASE0_WORKSTATION and ga_eligible=false; never claims FIPS 140-3 CMVP.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${1:-$ROOT/var/sbom/smalt-cyclonedx-1.6-cbom.json}"
OPENSSL_BIN="${OPENSSL_BIN:-/usr/bin/openssl}"

mkdir -p "$(dirname "$OUT")"

LOCK_DIGEST="ni:///sha-512;$("$OPENSSL_BIN" dgst -sha512 -binary "$ROOT/mix.lock" | "$OPENSSL_BIN" base64 -A | tr '+/' '-_' | tr -d '=')"
POLICY_TOML="$ROOT/adapters/exposure_lens/generated/exposure_policy.toml"
POLICY_SHA="unavailable"
if [ -f "$POLICY_TOML" ]; then
  POLICY_SHA="$(grep -E '^source_graph_sha512' "$POLICY_TOML" | head -n 1 | cut -d'"' -f2 || echo unavailable)"
fi

cat > "$OUT" <<EOF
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
        { "name": "smalt:mix_lock_digest", "value": "$LOCK_DIGEST" },
        { "name": "smalt:exposure_policy_digest", "value": "$POLICY_SHA" }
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

echo "PASS: wrote CycloneDX 1.6 CBOM/SBOM to $OUT"
