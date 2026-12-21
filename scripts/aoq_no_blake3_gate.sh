#!/usr/bin/env bash
# K06 / REQ-NO-BLAKE3: Fail-closed gate rejecting executable/dependency BLAKE3
# in active AOQ surfaces. Supports --dir <path> for isolated temp RW testing.
set -euo pipefail

CUSTOM_DIR=""
if [[ "${1:-}" == "--dir" ]]; then
  CUSTOM_DIR="${2:?missing directory after --dir}"
fi

PATTERN='blake3|b3sum'
# Tight allowlist: formal ban/refusal rule files and the gate itself.
ALLOWLIST_REGEX='(verify/aoq-wire-lean/AoqWire/Profile\.lean|scripts/aoq_no_blake3_gate\.sh)'

if [[ -n "$CUSTOM_DIR" ]]; then
  if [[ ! -e "$CUSTOM_DIR" ]]; then
    echo "REQ-NO-BLAKE3: target path not found: $CUSTOM_DIR" >&2
    exit 2
  fi
  TARGETS=("$CUSTOM_DIR")
else
  TARGETS=("crates/aoq-wire" "lib/smalt/aoq" "verify/aoq-wire-lean")
fi

HITS="$(grep -rniE \
  --exclude-dir=.git \
  --exclude-dir=.lake \
  --exclude-dir=target \
  -- "$PATTERN" "${TARGETS[@]}" 2>/dev/null \
  | grep -vE "$ALLOWLIST_REGEX" || true)"

if [[ -n "$HITS" ]]; then
  echo "REQ-NO-BLAKE3 FAIL [0xE820]: forbidden BLAKE3 reference(s) found:" >&2
  echo "$HITS" >&2
  exit 1
fi

echo "REQ-NO-BLAKE3 PASS: zero non-allowlisted BLAKE3 references in ${TARGETS[*]}"
exit 0
