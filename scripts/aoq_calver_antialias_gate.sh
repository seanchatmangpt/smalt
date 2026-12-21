#!/usr/bin/env bash
# REQ-CALVER-04: Reject legacy AoQ aliases (AoQ1, aoq1_v[0-9], 1QOA, AOQ1)
# in active aoq code/schemas. Supports --dir <path> for scratch RW testing.
set -euo pipefail

TARGET_DIR="${1:-lib/smalt/aoq}"
if [[ "${1:-}" == "--dir" ]]; then
  TARGET_DIR="${2:?missing directory after --dir}"
fi

PATTERN='AoQ1|aoq1_v[0-9]|1QOA|AOQ1'

if [[ ! -e "$TARGET_DIR" ]]; then
  echo "REQ-CALVER-04: target path not found: $TARGET_DIR" >&2
  exit 2
fi

if grep -rnE --exclude-dir=archive --exclude-dir=.git -- "$PATTERN" "$TARGET_DIR"; then
  echo "REQ-CALVER-04 FAIL: forbidden legacy AoQ alias found in $TARGET_DIR" >&2
  exit 1
fi

echo "REQ-CALVER-04 PASS: zero legacy AoQ aliases in $TARGET_DIR"
exit 0
