#!/usr/bin/env bash
# K06 / REQ-NO-BLAKE3: Fail-closed gate rejecting executable/dependency BLAKE3
# in active AOQ surfaces. Supports --dir <path> for isolated temp RW testing.
set -euo pipefail
export PATH="/usr/bin:/bin"

CUSTOM_DIR=""
if [[ "${1:-}" == "--dir" ]]; then
  CUSTOM_DIR="${2:?missing directory after --dir}"
fi

PATTERN='blake[-_]?3|b3sum'
# Tight allowlist (line-start anchored): formal ban/refusal rule lines in Profile.lean, Audit.lean:68 negative-control ban rule, and the gate itself.
ALLOWLIST_REGEX='^(verify/aoq-wire-lean/AoqWire/Profile\.lean:(6|7|33|48|55|64|66):|verify/aoq-wire-lean/AoqWire/Audit\.lean:68:|scripts/aoq_no_blake3_gate\.sh:[0-9]+:)'

if [[ -n "$CUSTOM_DIR" ]]; then
  TARGETS=("$CUSTOM_DIR")
else
  TARGETS=("crates/aoq-wire" "lib/smalt/aoq" "verify/aoq-wire-lean")
fi

for target in "${TARGETS[@]}"; do
  if [[ ! -e "$target" ]]; then
    echo "REQ-NO-BLAKE3: target path not found: $target" >&2
    exit 2
  fi
done

set +e
RAW_HITS="$(grep -rniE \
  --exclude-dir=.git \
  --exclude-dir=.lake \
  --exclude-dir=target \
  --exclude-dir=_build \
  --exclude-dir=deps \
  -- "$PATTERN" "${TARGETS[@]}")"
GREP_RC=$?
set -e

if [[ "$GREP_RC" -ge 2 ]]; then
  echo "REQ-NO-BLAKE3 ERROR: grep failed with exit code $GREP_RC" >&2
  exit "$GREP_RC"
fi

if [[ -n "$RAW_HITS" ]]; then
  set +e
  HITS="$(printf '%s\n' "$RAW_HITS" | grep -vE "$ALLOWLIST_REGEX")"
  FILTER_RC=$?
  set -e
  if [[ "$FILTER_RC" -ge 2 ]]; then
    echo "REQ-NO-BLAKE3 ERROR: allowlist filter grep failed with exit code $FILTER_RC" >&2
    exit 2
  fi
else
  HITS=""
fi

if [[ -n "$HITS" ]]; then
  echo "REQ-NO-BLAKE3 FAIL [0xE820]: forbidden BLAKE3 reference(s) found:" >&2
  echo "$HITS" >&2
  exit 1
fi

echo "REQ-NO-BLAKE3 PASS: zero non-allowlisted BLAKE3 references in ${TARGETS[*]}"
exit 0
