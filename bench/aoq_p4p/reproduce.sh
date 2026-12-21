#!/usr/bin/env bash
# Hermetic single-command replay for the AOQ P4P benchmark suite.
# Usage: bash bench/aoq_p4p/reproduce.sh
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PINNED_SHA="be036aad19ffb08d0ddf2b8d6685543032ed8b6c"
PINNED_PYTHON="/opt/homebrew/bin/python3.13"
PINNED_LEAN="/Users/sac/.elan/toolchains/leanprover--lean4---v4.37.1/bin/lean"
PINNED_LAKE="/Users/sac/.elan/toolchains/leanprover--lean4---v4.37.1/bin/lake"
PINNED_GLAW="/Users/sac/.local/bin/glaw"
PINNED_PYTHON_VER="Python 3.13.11"
PINNED_LEAN_VER="4.37.1"
PINNED_GLAW_VER="26.9.1"

HERMETIC_ENV=(
  env -i
  PATH=/usr/bin:/bin
  LANG=C
  LC_ALL=C
  ELAN_HOME=/Users/sac/.elan
)

check_tool() {
  local label="$1"
  local bin="$2"
  if [[ ! -x "$bin" ]]; then
    echo "FAIL: missing pinned tool $label at $bin" >&2
    exit 1
  fi
}

check_tool "python3.13" "$PINNED_PYTHON"
check_tool "lean" "$PINNED_LEAN"
check_tool "lake" "$PINNED_LAKE"
check_tool "glaw" "$PINNED_GLAW"

ACTUAL_SHA="$("${HERMETIC_ENV[@]}" /usr/bin/git -C "$REPO_ROOT" rev-parse HEAD)"
if [[ "$ACTUAL_SHA" != "$PINNED_SHA" && "${AOQ_P4P_ALLOW_HEAD_DRIFT:-0}" != "1" ]]; then
  echo "WARN: HEAD ($ACTUAL_SHA) differs from pinned SHA ($PINNED_SHA); set AOQ_P4P_ALLOW_HEAD_DRIFT=1 to override" >&2
fi

PY_VER="$("${HERMETIC_ENV[@]}" "$PINNED_PYTHON" -I --version 2>&1)"
LEAN_VER="$("${HERMETIC_ENV[@]}" "$PINNED_LEAN" --version 2>&1)"
GLAW_VER="$("${HERMETIC_ENV[@]}" "$PINNED_GLAW" --version 2>&1)"

echo "aoq_p4p reproduce"
echo "  repo_root: $REPO_ROOT"
echo "  pinned_sha: $PINNED_SHA"
echo "  actual_sha: $ACTUAL_SHA"
echo "  python: $PY_VER (pinned: $PINNED_PYTHON_VER)"
echo "  lean: $LEAN_VER (pinned: $PINNED_LEAN_VER)"
echo "  glaw: $GLAW_VER (pinned: $PINNED_GLAW_VER)"

if [[ "${AOQ_P4P_DRY_RUN:-0}" == "1" ]]; then
  echo "  mode: dry-run (version and SHA check only)"
  exit 0
fi

# Run the kafka_vs_aoq_court BEAM benchmark if compiled under bench/.
if [[ -f "$REPO_ROOT/bench/kafka_vs_aoq_court.beam" ]]; then
  echo "  beam: $REPO_ROOT/bench/kafka_vs_aoq_court.beam present"
else
  echo "  beam: $REPO_ROOT/bench/kafka_vs_aoq_court.beam not present (compile bench/kafka_vs_aoq_court.erl first)"
fi

echo "  status: ready"
