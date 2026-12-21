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

# Scoped allowlist: only exclude archive/ (immutable historical records) and .git/.
# Active code and schemas under TARGET_DIR are scanned fail-closed.
# Tight per-file/per-line allowlist for immutable wire-magic constants and generated files:
ALLOWLIST_RE='^(\./)?lib/smalt/aoq/(rdf_projector\.ex:(21|39|208):|generated_aoq_header_layout\.ex:(5|52|58|62):|frame\.ex:(15|60|73):)'
# Rationale:
# - rdf_projector.ex:21,39,208 — canonical v3 wire magic literal "AOQ1" for cimi:frame.magic SHACL contract
# - generated_aoq_header_layout.ex:5,52,58,62 — ggen-generated twin of ontology.ttl (DO NOT EDIT)
# - frame.ex:15,60,73 — canonical v3 wire magic 0x414F5131 (LE bytes "1QOA")

MATCHES="$(grep -rnE --exclude-dir=archive --exclude-dir=.git -- "$PATTERN" "$TARGET_DIR" | grep -vE "$ALLOWLIST_RE" || true)"
if [[ -n "$MATCHES" ]]; then
  echo "$MATCHES"
  echo "REQ-CALVER-04 FAIL: forbidden legacy AoQ alias found in $TARGET_DIR" >&2
  exit 1
fi

echo "REQ-CALVER-04 PASS: zero legacy AoQ aliases in $TARGET_DIR"
exit 0
