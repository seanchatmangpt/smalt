#!/usr/bin/env bash
# Hermetic glaw-native IFR + canonical RDFC-1.0 ni:///sha-512; seal wrapper for
# ~/smalt/adapters/ash_pplan_failover.
# Delegates parsing, blank-node check (0xE880), N3 IFR closure (0xE812), and
# canonical RDFC-1.0 SHA-512 digest (0xE882) directly to `glaw policy check`.
# Zero rapper, zero eye, zero BLAKE3, zero target/debug fallbacks.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TTL="${1:-$ROOT/schema/failover_policy.ttl}"
N3_RULES="$ROOT/rules/failover_ifr.n3"
GLAW_BIN="${GLAW_BIN:-$(command -v glaw || true)}"

if [ -z "$GLAW_BIN" ] || [ ! -x "$GLAW_BIN" ]; then
  echo "[0xE605] REFUSED: glaw binary not found on PATH (set GLAW_BIN or install ~/.local/bin/glaw)" >&2
  exit 1
fi
if [ ! -r "$TTL" ]; then
  echo "[0xE605] REFUSED: TTL input not readable: $TTL" >&2
  exit 1
fi
if [ ! -r "$N3_RULES" ]; then
  echo "[0xE605] REFUSED: N3 rules not readable: $N3_RULES" >&2
  exit 1
fi

"$GLAW_BIN" policy check --ttl "$TTL" --rules "$N3_RULES"
