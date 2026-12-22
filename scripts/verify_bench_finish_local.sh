#!/usr/bin/env bash
# Lane Z13: Local benchmark-finish verification wrapper.
# Checks:
#   1. Delegates to scripts/verify_v26_12_21_byte_for_byte.sh
#   2. Delegates to scripts/verify_cross_repo_byte_for_byte.sh
#   3. Prints repository HEAD and disk free GiB
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_ROOT"

PINNED_PATH="/opt/homebrew/bin:/usr/bin:/bin"
HOME_DIR="${HOME:-/Users/sac}"

echo "=== [1/3] Delegate to scripts/verify_v26_12_21_byte_for_byte.sh ==="
env -i "PATH=${PINNED_PATH}" "HOME=${HOME_DIR}" "LC_ALL=C" \
  bash "${REPO_ROOT}/scripts/verify_v26_12_21_byte_for_byte.sh"

echo "=== [2/3] Delegate to scripts/verify_cross_repo_byte_for_byte.sh ==="
env -i "PATH=${PINNED_PATH}" "HOME=${HOME_DIR}" "LC_ALL=C" \
  bash "${REPO_ROOT}/scripts/verify_cross_repo_byte_for_byte.sh"

echo "=== [3/3] Repository HEAD and disk free GiB ==="
REPO_HEAD="$(git -C "$REPO_ROOT" rev-parse HEAD)"
echo "HEAD: ${REPO_HEAD}"

DISK_TARGET="/dev/disk3s5"
if ! df -g "$DISK_TARGET" >/dev/null 2>&1; then
  DISK_TARGET="$REPO_ROOT"
fi
DISK_FREE_GIB="$(df -g "$DISK_TARGET" | awk 'NR==2 {print $4}')"
echo "DISK_FREE_GIB (${DISK_TARGET}): ${DISK_FREE_GIB} GiB"

echo "verify_bench_finish_local: ALL CHECKS PASSED"
exit 0
