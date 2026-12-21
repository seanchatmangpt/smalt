#!/usr/bin/env bash
# Lane M10: Run all local AoQ static gates in a hermetic env -i environment.
# Gates:
#   1. scripts/aoq_no_blake3_gate.sh (POS + missing-dir RW)
#   2. scripts/aoq_calver_antialias_gate.sh
#   3. scripts/aoq_egress_fence.sh
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_ROOT"

PINNED_PATH="/opt/homebrew/bin:/usr/bin:/bin"
PINNED_ENV=(
  "PATH=${PINNED_PATH}"
  "HOME=${HOME:-/Users/sac}"
  "LC_ALL=C"
)

echo "=== [1/4] aoq_no_blake3_gate.sh (POS) ==="
env -i "${PINNED_ENV[@]}" bash "${REPO_ROOT}/scripts/aoq_no_blake3_gate.sh"

echo "=== [2/4] aoq_no_blake3_gate.sh (missing-dir RW) ==="
MISSING_DIR="${REPO_ROOT}/__nonexistent_aoq_no_blake3_rw__"
set +e
env -i "${PINNED_ENV[@]}" bash "${REPO_ROOT}/scripts/aoq_no_blake3_gate.sh" --dir "$MISSING_DIR"
RW_RC=$?
set -e
if [[ "$RW_RC" -eq 0 ]]; then
  echo "verify_aoq_local_all FAIL: aoq_no_blake3_gate.sh missing-dir RW exited 0 (expected non-zero)" >&2
  exit 1
fi
echo "verify_aoq_local_all PASS: aoq_no_blake3_gate.sh missing-dir RW exited ${RW_RC}"

echo "=== [3/4] aoq_calver_antialias_gate.sh ==="
env -i "${PINNED_ENV[@]}" bash "${REPO_ROOT}/scripts/aoq_calver_antialias_gate.sh"

echo "=== [4/4] aoq_egress_fence.sh ==="
env -i "${PINNED_ENV[@]}" bash "${REPO_ROOT}/scripts/aoq_egress_fence.sh"

echo "verify_aoq_local_all: ALL GATES PASSED"
exit 0
