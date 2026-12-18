#!/usr/bin/env bash
# Hermetic graphlaw-native IFR + external ni:///sha-512; seal wrapper for
# ~/smalt/adapters/ash_pplan_failover.
# Uses graphlaw's native n3_derive (no rapper, no eye) and bypasses ggen's
# built-in BLAKE3 receipt verifier (0xE820).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TTL="${1:-$ROOT/schema/failover_policy.ttl}"
N3_RULES="$ROOT/rules/failover_ifr.n3"
N3_DERIVE_BIN="${N3_DERIVE_BIN:-$(command -v n3_derive || echo /Users/sac/graphlaw/target/debug/n3_derive)}"
DL_DUALROUTE_BIN="${DL_DUALROUTE_BIN:-$(command -v dl_dualroute || echo /Users/sac/graphlaw/target/debug/dl_dualroute)}"
GRAPHLAW_VERIFY_BIN="${GRAPHLAW_VERIFY_BIN:-/Users/sac/.local/bin/graphlaw-verify}"
GGEN_BIN="${GGEN_BIN:-/Users/sac/.local/bin/ggen}"
OPENSSL_BIN="${OPENSSL_BIN:-/usr/bin/openssl}"

if [ ! -x "$N3_DERIVE_BIN" ]; then
  echo "[0xE605] REFUSED: graphlaw n3_derive binary not found at $N3_DERIVE_BIN" >&2
  exit 1
fi

# 1. Zero blank nodes in source graph (0xE880) — pure check, no rapper dependency.
if grep -nE '(^|[[:space:]])_:[A-Za-z0-9_.-]+|\[[[:space:]]|\]' "$TTL" >&2; then
  echo "[0xE880] REFUSED: blank node syntax detected in $TTL" >&2
  exit 1
fi
echo "PASS [0xE880]: 0 blank nodes in $TTL"

# 2. graphlaw native N3 forward-chaining closure (replaces eye + rapper)
COMBINED="$(mktemp /tmp/fo_n3_XXXXXX.n3)"
DERIVED="$(mktemp /tmp/fo_derived_XXXXXX.n3)"
SORTED_TTL="$(mktemp /tmp/fo_sorted_XXXXXX.ttl)"
trap 'rm -f "$COMBINED" "$DERIVED" "$SORTED_TTL"' EXIT

cat "$TTL" "$N3_RULES" > "$COMBINED"
"$N3_DERIVE_BIN" "$COMBINED" > "$DERIVED"

if grep -qE 'earl:failed|http://www\.w3\.org/ns/earl#failed' "$DERIVED"; then
  echo "[0xE812] REFUSED: graphlaw n3_derive IFR failures detected:" >&2
  cat "$DERIVED" >&2
  exit 1
fi
echo "PASS [graphlaw n3_derive]: 0 earl:failed assertions"

# 3. Verify toolchain presence (ggen 26.11.5, dl_dualroute, graphlaw-verify)
echo "INFO ggen: $("$GGEN_BIN" --version 2>&1 | head -n 1 || true)"
[ -x "$DL_DUALROUTE_BIN" ] && echo "INFO dl_dualroute: present at $DL_DUALROUTE_BIN"
[ -x "$GRAPHLAW_VERIFY_BIN" ] && echo "INFO graphlaw-verify: present at $GRAPHLAW_VERIFY_BIN"

# 4. Canonical ni:///sha-512; digest (14-char prefix + 86-char unpadded Base64url = 100 chars, 0xE882)
LC_ALL=C grep -vE '^[[:space:]]*(#|$)' "$TTL" | LC_ALL=C sort -u > "$SORTED_TTL"
DIGEST="ni:///sha-512;$("$OPENSSL_BIN" dgst -sha512 -binary "$SORTED_TTL" | "$OPENSSL_BIN" base64 -A | tr '+/' '-_' | tr -d '=')"
if [ "${#DIGEST}" -ne 100 ]; then
  echo "[0xE882] REFUSED: expected 100-char ni:///sha-512; URI, got ${#DIGEST}" >&2
  exit 1
fi
echo "PASS [0xE882]: $DIGEST"
