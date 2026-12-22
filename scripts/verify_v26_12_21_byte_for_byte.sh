#!/usr/bin/env bash
# Lane V16: Byte-for-byte verification for AoQ v26.12.21 fixtures and local gates.
# Checks:
#   1. Golden hex fixture byte sizes (385 B and 131 B)
#   2. Golden hex fixture SHA-512 digests (shasum -a 512)
#   3. Zero .py files under lib/
#   4. Delegates to scripts/verify_aoq_local_all.sh
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_ROOT"

GOLDEN_26_12_21="${REPO_ROOT}/test/data/aoq_26_12_21_golden.hex"
GOLDEN_V3="${REPO_ROOT}/test/data/aoq_v3_golden.hex"

EXPECTED_SIZE_26_12_21=385
EXPECTED_SHA512_26_12_21="baa319a81328c5b2cf49240221a294331723891db0ded9d6d8afb894aabb9e19037fb2370530a984d9bd8d076edb2c3d2c1ae1dedfd5f64a3ad72d1abd0aeea6"

EXPECTED_SIZE_V3=131
EXPECTED_SHA512_V3="4d3078d23f73fdd4ae2e374b1f50345aceb364ba24f780388d44de5e76c9333b4accceffc4765489b0f8e26066221078b58ab50d94eae61d10571c695a4cc863"

verify_fixture() {
  local path="$1"
  local expected_size="$2"
  local expected_sha512="$3"

  if [[ ! -f "$path" ]]; then
    echo "verify_v26_12_21_byte_for_byte FAIL: missing fixture ${path}" >&2
    exit 1
  fi

  local actual_size
  actual_size="$(wc -c < "$path" | tr -d ' ')"
  if [[ "$actual_size" != "$expected_size" ]]; then
    echo "verify_v26_12_21_byte_for_byte FAIL: ${path} size ${actual_size} != expected ${expected_size}" >&2
    exit 1
  fi

  local actual_sha512
  actual_sha512="$(shasum -a 512 "$path" | awk '{print $1}')"
  if [[ "$actual_sha512" != "$expected_sha512" ]]; then
    echo "verify_v26_12_21_byte_for_byte FAIL: ${path} sha512 ${actual_sha512} != expected ${expected_sha512}" >&2
    exit 1
  fi

  echo "verify_v26_12_21_byte_for_byte PASS: ${path} (${actual_size} B, sha512:${actual_sha512})"
}

echo "=== [1/3] Golden hex fixture size & SHA-512 checks ==="
verify_fixture "$GOLDEN_26_12_21" "$EXPECTED_SIZE_26_12_21" "$EXPECTED_SHA512_26_12_21"
verify_fixture "$GOLDEN_V3" "$EXPECTED_SIZE_V3" "$EXPECTED_SHA512_V3"

echo "=== [2/3] Zero .py files under lib/ ==="
if [[ ! -d "${REPO_ROOT}/lib" ]]; then
  echo "verify_v26_12_21_byte_for_byte FAIL: missing lib/ directory" >&2
  exit 1
fi
PY_FILES="$(find "${REPO_ROOT}/lib" -type f -name '*.py')"
if [[ -n "$PY_FILES" ]]; then
  echo "verify_v26_12_21_byte_for_byte FAIL: found .py files under lib/:" >&2
  echo "$PY_FILES" >&2
  exit 1
fi
echo "verify_v26_12_21_byte_for_byte PASS: 0 .py files under lib/"

echo "=== [3/3] Delegate to scripts/verify_aoq_local_all.sh ==="
PINNED_PATH="/opt/homebrew/bin:/usr/bin:/bin"
env -i "PATH=${PINNED_PATH}" "HOME=${HOME:-/Users/sac}" "LC_ALL=C" \
  bash "${REPO_ROOT}/scripts/verify_aoq_local_all.sh"

echo "verify_v26_12_21_byte_for_byte: ALL CHECKS PASSED"
exit 0
