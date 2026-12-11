#!/usr/bin/env bash
# GAP-041 root clutter gate: fails (exit 1) when the repo ROOT carries stray BEAM
# artifacts: any top-level *.beam or erl_crash.dump. The gate only detects; it
# never deletes anything.
#
# Usage:
#   scripts/root_clutter_gate.sh [ROOT]     # default ROOT = repo root
#   scripts/root_clutter_gate.sh --self-test
#
# Exit: 0 clean / 1 clutter found / 2 usage error.
# --self-test is the negative control: exits 0 ONLY when the detector fires (rc 1)
# on a planted erl_crash.dump AND on a planted *.beam in a scratch dir, and stays
# quiet (rc 0) on an empty scratch dir.

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEFAULT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

scan() {
  local root="$1" hits=0 f
  [ -d "$root" ] || { echo "root_clutter_gate: not a directory: $root" >&2; return 2; }
  for f in "$root"/*.beam "$root"/erl_crash.dump; do
    if [ -e "$f" ]; then
      printf 'CLUTTER %s (%s bytes)\n' "${f#"$root"/}" "$(wc -c < "$f" | tr -d ' ')"
      hits=$((hits + 1))
    fi
  done
  if [ "$hits" -gt 0 ]; then
    echo "root_clutter_gate: FAIL — $hits stray BEAM artifact(s) at $root (detect-only; nothing deleted)" >&2
    return 1
  fi
  echo "root_clutter_gate: PASS — no root *.beam / erl_crash.dump at $root"
  return 0
}

self_test() {
  local scratch rc ok=0
  scratch="$(mktemp -d "${TMPDIR:-/tmp}/root-clutter-gate.XXXXXX")" || exit 2

  scan "$scratch" >/dev/null 2>&1; rc=$?
  if [ "$rc" -ne 0 ]; then echo "self-test: clean dir should pass, got rc=$rc" >&2; ok=1; fi

  : > "$scratch/erl_crash.dump"
  scan "$scratch" >/dev/null 2>&1; rc=$?
  if [ "$rc" -ne 1 ]; then echo "self-test: planted erl_crash.dump not detected, rc=$rc" >&2; ok=1; fi
  rm -f "$scratch/erl_crash.dump"

  : > "$scratch/probe.beam"
  scan "$scratch" >/dev/null 2>&1; rc=$?
  if [ "$rc" -ne 1 ]; then echo "self-test: planted probe.beam not detected, rc=$rc" >&2; ok=1; fi
  rm -f "$scratch/probe.beam"
  rmdir "$scratch" 2>/dev/null || true

  if [ "$ok" -eq 0 ]; then
    echo "root_clutter_gate self-test: detector fires on planted faults (non-vacuous)"
  fi
  return "$ok"
}

case "${1:-}" in
  --self-test) self_test; exit $? ;;
  -h|--help) sed -n '2,13p' "$0"; exit 0 ;;
  "") scan "$DEFAULT_ROOT"; exit $? ;;
  *) scan "$1"; exit $? ;;
esac
