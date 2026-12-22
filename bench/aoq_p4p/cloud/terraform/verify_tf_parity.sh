#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../../../.." && pwd)"

GOLDEN_V3="${REPO_ROOT}/test/data/aoq_v3_golden.hex"
GOLDEN_V26="${REPO_ROOT}/test/data/aoq_26_12_21_golden.hex"
EXPECTED_V3_SHA512="4d3078d23f73fdd4ae2e374b1f50345aceb364ba24f780388d44de5e76c9333b4accceffc4765489b0f8e26066221078b58ab50d94eae61d10571c695a4cc863"
EXPECTED_V26_SHA512="baa319a81328c5b2cf49240221a294331723891db0ded9d6d8afb894aabb9e19037fb2370530a984d9bd8d076edb2c3d2c1ae1dedfd5f64a3ad72d1abd0aeea6"

TF_SUMS="${SCRIPT_DIR}/TF_SHA512SUMS.txt"

fail() {
  echo "FAIL: $1" >&2
  exit 1
}

check_golden_sha512() {
  local file="$1"
  local expected="$2"
  local actual

  [[ -f "${file}" ]] || fail "missing golden file: ${file}"
  actual="$(shasum -a 512 "${file}" | awk '{print $1}')"
  [[ "${actual}" == "${expected}" ]] || fail "SHA-512 mismatch for ${file}: expected ${expected}, got ${actual}"
  echo "OK: SHA-512 verified for ${file}"
}

check_golden_sha512 "${GOLDEN_V3}" "${EXPECTED_V3_SHA512}"
check_golden_sha512 "${GOLDEN_V26}" "${EXPECTED_V26_SHA512}"

command -v terraform >/dev/null 2>&1 || fail "terraform binary not found in PATH"

terraform fmt -check -recursive "${SCRIPT_DIR}" || fail "terraform fmt -check failed in ${SCRIPT_DIR}"
echo "OK: terraform fmt -check passed"

terraform -chdir="${SCRIPT_DIR}" validate || fail "terraform validate failed in ${SCRIPT_DIR}"
echo "OK: terraform validate passed"

[[ -f "${TF_SUMS}" ]] || fail "missing checksum manifest: ${TF_SUMS}"
(
  cd "${SCRIPT_DIR}"
  shasum -a 512 -c "$(basename "${TF_SUMS}")"
) || fail "TF_SHA512SUMS.txt verification failed"
echo "OK: TF_SHA512SUMS.txt verified"

echo "PASS: verify_tf_parity.sh"
