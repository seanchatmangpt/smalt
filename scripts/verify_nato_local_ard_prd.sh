#!/usr/bin/env bash
# Verify NATO-Local ARD/PRD doc, 3 IFR rule files (.n3, .dl, .sql), and AoQ static gates.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_ROOT"

PINNED_PATH="/opt/homebrew/bin:/usr/bin:/bin"
PINNED_ENV=(
  "PATH=${PINNED_PATH}"
  "HOME=${HOME:-/Users/sac}"
  "LC_ALL=C"
)
export PATH="${PINNED_PATH}"

REQUIRED_FILES=(
  "docs/reference/SMALT_AOQ_NATO_LOCAL_ARD_PRD_2026_12_21.md"
  "docs/reference/SMALT_AOQ_NATO_LOCAL_IFR_RULES.n3"
  "docs/reference/SMALT_AOQ_NATO_LOCAL_IFR_RULES.dl"
  "docs/reference/SMALT_AOQ_NATO_LOCAL_IFR_RULES.sql"
)

for rel_path in "${REQUIRED_FILES[@]}"; do
  abs_path="${REPO_ROOT}/${rel_path}"
  if [[ ! -f "$abs_path" || ! -s "$abs_path" ]]; then
    echo "verify_nato_local_ard_prd FAIL: missing or empty required file: ${rel_path}" >&2
    exit 1
  fi
done

env -i "${PINNED_ENV[@]}" bash "${REPO_ROOT}/scripts/aoq_no_blake3_gate.sh"
env -i "${PINNED_ENV[@]}" bash "${REPO_ROOT}/scripts/aoq_calver_antialias_gate.sh"

echo "PASS: verify_nato_local_ard_prd (prd=1, ifr_rules=3 [.n3,.dl,.sql], gates=2 [aoq_no_blake3_gate,aoq_calver_antialias_gate])"
exit 0
