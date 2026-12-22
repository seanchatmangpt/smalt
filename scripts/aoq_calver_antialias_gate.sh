#!/usr/bin/env bash
# REQ-CALVER-04: Reject legacy AoQ aliases (AoQ1, aoq1_v[0-9], 1QOA, AOQ1)
# in active aoq code/schemas. Supports --dir <path> for scratch RW testing.
set -euo pipefail
export PATH="/usr/bin:/bin"

if [[ "${1:-}" == "--dir" ]]; then
  TARGET_DIR="${2:?missing directory after --dir}"
elif [[ "$#" -ge 1 ]]; then
  TARGET_DIR="$1"
else
  TARGET_DIR="lib/smalt/aoq"
fi

PATTERN='AoQ1|aoq1_v[0-9]|1QOA|AOQ1'

if [[ -z "$TARGET_DIR" || ! -d "$TARGET_DIR" ]]; then
  echo "REQ-CALVER-04: target directory missing or not a directory: $TARGET_DIR" >&2
  exit 2
fi

set +e
HAS_SCANNABLE_FILES="$(find -H "$TARGET_DIR" \( -name archive -o -name .git \) -prune -o -type f -print -quit 2>/dev/null)"
FIND_RC=$?
set -e
if [[ "$FIND_RC" -ne 0 || -z "$HAS_SCANNABLE_FILES" ]]; then
  echo "REQ-CALVER-04: target directory is empty or unreadable: $TARGET_DIR" >&2
  exit 2
fi

# Scoped allowlist: only exclude archive/ (immutable historical records) and .git/.
# Active code and schemas under TARGET_DIR are scanned fail-closed.
# Tight per-file/per-line allowlist for immutable wire-magic constants and generated files:
ALLOWLIST_RE='^(\./)?lib/smalt/aoq/(rdf_projector\.ex:(21|39|208):|generated_aoq_header_layout\.ex:(5|52|58|62):|frame\.ex:(15|60|73):)'
# Rationale:
# - rdf_projector.ex:21,39,208 — canonical v3 wire magic literal "AOQ1" for cimi:frame.magic SHACL contract
# - generated_aoq_header_layout.ex:5,52,58,62 — ggen-generated twin of ontology.ttl (DO NOT EDIT)
# - frame.ex:15,60,73 — canonical v3 wire magic 0x414F5131 (LE bytes "1QOA")

set +e
RAW_MATCHES="$(grep -rniE --exclude-dir=archive --exclude-dir=.git -- "$PATTERN" "$TARGET_DIR")"
GREP_RC=$?
set -e

if [[ "$GREP_RC" -ge 2 ]]; then
  echo "REQ-CALVER-04 ERROR: grep failed with exit code $GREP_RC" >&2
  exit 2
fi

if [[ -n "$RAW_MATCHES" ]]; then
  set +e
  MATCHES="$(printf '%s\n' "$RAW_MATCHES" | grep -vE "$ALLOWLIST_RE")"
  FILTER_RC=$?
  set -e
  if [[ "$FILTER_RC" -ge 2 ]]; then
    echo "REQ-CALVER-04 ERROR: allowlist filter grep failed with exit code $FILTER_RC" >&2
    exit 2
  fi
else
  MATCHES=""
fi
if [[ -n "$MATCHES" ]]; then
  echo "$MATCHES"
  echo "REQ-CALVER-04 FAIL: forbidden legacy AoQ alias found in $TARGET_DIR" >&2
  exit 1
fi

echo "REQ-CALVER-04 PASS: zero legacy AoQ aliases in $TARGET_DIR"
exit 0
