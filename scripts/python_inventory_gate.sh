#!/usr/bin/env bash
# GAP-041 python inventory gate. Python in this repo is TOOLING and TESTS only
# (see scripts/PYTHON_INVENTORY.md); it must never be part of the shipped
# runtime. Two fail-closed assertions over ROOT:
#   1. no file under lib/, src/ or rel/ (nor mix.exs) imports or spawns Python:
#      Pythonx, erlport, pyrlang, System.cmd("python..."), {:spawn, "python..."}
#      (prose and comments that merely MENTION the Python SDKs do not match).
#   2. no *.py file is bundled under rel/.
# A non-fatal inventory (count of *.py per top-level directory) is printed.
#
# Usage:
#   scripts/python_inventory_gate.sh [ROOT]     # default ROOT = repo root
#   scripts/python_inventory_gate.sh --self-test
#
# Exit: 0 pass / 1 violation / 2 usage error.
# --self-test is the negative control: exits 0 ONLY when the gate returns 1 on a
# scratch tree with a planted rel/*.py, and again on a planted lib file that
# calls Pythonx, and returns 0 on a clean scratch tree.

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEFAULT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# ERE; keep every alternative anchored on a call/spawn/dep shape, not the word.
PY_IMPORT_RE='Pythonx|erlport|pyrlang|System\.cmd\([[:space:]]*"([^"]*/)?python|\{:spawn(_executable)?,[^}]*python|\{:(pythonx|erlport)[,}]'

scan() {
  local root="$1" bad=0 d out f
  [ -d "$root" ] || { echo "python_inventory_gate: not a directory: $root" >&2; return 2; }

  for d in lib src rel; do
    [ -d "$root/$d" ] || continue
    out="$(grep -rInE -- "$PY_IMPORT_RE" "$root/$d" 2>/dev/null || true)"
    if [ -n "$out" ]; then
      printf 'PYTHON-IMPORT %s\n' "$out"
      bad=$((bad + 1))
    fi
  done
  if [ -f "$root/mix.exs" ]; then
    out="$(grep -nE -- "$PY_IMPORT_RE" "$root/mix.exs" 2>/dev/null || true)"
    if [ -n "$out" ]; then
      printf 'PYTHON-IMPORT %s\n' "$out"
      bad=$((bad + 1))
    fi
  fi

  if [ -d "$root/rel" ]; then
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      printf 'PYTHON-BUNDLED %s\n' "${f#"$root"/}"
      bad=$((bad + 1))
    done < <(find "$root/rel" -type f -name '*.py' 2>/dev/null)
  fi

  # Informational inventory (never fatal).
  echo "inventory (*.py per top-level dir, excluding build/venv/vendor dirs):"
  find "$root" \( -name node_modules -o -name '_build*' -o -name deps -o -name '.venv*' \
      -o -name .git \) -prune -o -type f -name '*.py' -print 2>/dev/null \
    | sed "s#^$root/##" | awk -F/ 'NF==1{print "(root)"; next}{print $1}' \
    | sort | uniq -c | sort -rn | sed 's/^/  /'

  if [ "$bad" -gt 0 ]; then
    echo "python_inventory_gate: FAIL — $bad violation group(s) at $root" >&2
    return 1
  fi
  echo "python_inventory_gate: PASS — runtime tree (lib/ src/ rel/) is Python-free at $root"
  return 0
}

self_test() {
  local scratch rc ok=0
  scratch="$(mktemp -d "${TMPDIR:-/tmp}/python-inventory-gate.XXXXXX")" || exit 2
  mkdir -p "$scratch/lib" "$scratch/rel" "$scratch/scripts"
  : > "$scratch/mix.exs"
  printf 'defmodule A do\n  # mentions the Python SDK only in prose\nend\n' > "$scratch/lib/a.ex"
  : > "$scratch/scripts/tool.py"

  scan "$scratch" >/dev/null 2>&1; rc=$?
  if [ "$rc" -ne 0 ]; then echo "self-test: clean tree should pass (tooling .py allowed), rc=$rc" >&2; ok=1; fi

  : > "$scratch/rel/bundled.py"
  scan "$scratch" >/dev/null 2>&1; rc=$?
  if [ "$rc" -ne 1 ]; then echo "self-test: planted rel/bundled.py not detected, rc=$rc" >&2; ok=1; fi
  rm -f "$scratch/rel/bundled.py"

  printf 'defmodule B do\n  def f, do: Pythonx.eval("1", %%{})\nend\n' > "$scratch/lib/b.ex"
  scan "$scratch" >/dev/null 2>&1; rc=$?
  if [ "$rc" -ne 1 ]; then echo "self-test: planted Pythonx import not detected, rc=$rc" >&2; ok=1; fi

  rm -f "$scratch/lib/a.ex" "$scratch/lib/b.ex" "$scratch/scripts/tool.py" "$scratch/mix.exs"
  rmdir "$scratch/lib" "$scratch/rel" "$scratch/scripts" "$scratch" 2>/dev/null || true

  if [ "$ok" -eq 0 ]; then
    echo "python_inventory_gate self-test: detector fires on planted faults (non-vacuous)"
  fi
  return "$ok"
}

case "${1:-}" in
  --self-test) self_test; exit $? ;;
  -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
  "") scan "$DEFAULT_ROOT"; exit $? ;;
  *) scan "$1"; exit $? ;;
esac
