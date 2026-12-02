#!/usr/bin/env python3
"""dod_check.py — DoD single-source reader (v26.10.30 POSH wave).

Parses dod.yaml (machine-readable Definition of Done) and RUNS each gate:
  - status: alive   → run the gate command, timeout-bounded, compare to
                      expected_exit; print PASS/FAIL.
  - status: planned → no gate; print SKIP loud with reason "planned".
  - gate empty      → SKIP loud with reason "no gate command registered".
  - gate exits 3    → SKIP loud with the gate's typed skip reason (substrate
                      down, pack not landed, ...); counts as SKIP, not FAIL.
Exit contract: 0 iff no FAIL among status:alive rows (SKIPs are loud but not
failures — a court that cannot run is skipped loudly, never a silent pass).
"""
import argparse
import json
import os
import re
import shlex
import subprocess
import sys
from datetime import datetime, timezone

import yaml

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_MANIFEST = os.path.join(REPO, "dod.yaml")
TIMEOUT_DEFAULT = 600  # seconds per gate

GREEN, RED, YELLOW, DIM, NC = "\033[32m", "\033[31m", "\033[33m", "\033[2m", "\033[0m"


def color(code, s):
    return f"{code}{s}{NC}" if sys.stdout.isatty() else s


FORBIDDEN_META = "|;$`><"
ENV_ASSIGN_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")


class GateRefused(ValueError):
    """Gate text uses shell syntax this runner does not interpret."""


def split_gate(gate):
    """Parse a gate string into [(argv, env_overrides), ...] segments.

    Only ' && ' chaining, leading VAR=value words and `cd <dir>` segments are
    understood (no shell is ever spawned). Any of | ; $ ` > < raises
    GateRefused; so does a stray '&' or an empty segment.
    """
    bad = [c for c in FORBIDDEN_META if c in gate]
    if bad:
        raise GateRefused("shell metachar(s) %s not supported without a shell" % "".join(bad))
    segs = []
    for raw in gate.split(" && "):
        try:
            words = shlex.split(raw)
        except ValueError as e:
            raise GateRefused("unparseable segment %r: %s" % (raw, e))
        env = {}
        while words and ENV_ASSIGN_RE.match(words[0]):
            k, _, v = words.pop(0).partition("=")
            env[k] = v
        if not words:
            raise GateRefused("empty segment in gate")
        if any(w and set(w) == {"&"} for w in words):
            raise GateRefused("background '&' not supported")
        segs.append((words, env))
    return segs


def run_segments(segs, timeout):
    """Run segments with shell=False; `cd` sets cwd for later segments.
    Returns (returncode, stdout, stderr) of the first nonzero or the last."""
    cwd = REPO
    proc = None
    for argv, env in segs:
        if argv[0] == "cd":
            if len(argv) != 2:
                return 2, "", "cd requires exactly one directory"
            target = os.path.normpath(os.path.join(cwd, argv[1]))
            if not os.path.isdir(target):
                return 1, "", "cd: no such directory: %s" % argv[1]
            cwd = target
            continue
        full_env = dict(os.environ)
        full_env.update(env)
        try:
            proc = subprocess.run(argv, cwd=cwd, env=full_env, capture_output=True,
                                  text=True, timeout=timeout)
        except FileNotFoundError:
            return 127, "", "command not found: %s" % argv[0]
        if proc.returncode != 0:
            return proc.returncode, proc.stdout, proc.stderr
    if proc is None:
        return 0, "", ""
    return proc.returncode, proc.stdout, proc.stderr


def run_gate(req, timeout):
    """Returns (verdict, detail). verdict in PASS/FAIL/SKIP."""
    gate = (req.get("gate") or "").strip()
    if req.get("status") == "planned":
        return "SKIP", "planned (no gate registered — claim is not ALIVE)"
    if not gate:
        return "SKIP", "no gate command registered"
    try:
        segs = split_gate(gate)
    except GateRefused as e:
        return "FAIL", "gate refused: %s" % e
    try:
        rc, out, err = run_segments(segs, timeout)
    except subprocess.TimeoutExpired:
        return "FAIL", f"gate exceeded {timeout}s timeout"
    exp = req.get("expected_exit", 0)
    tail = ""
    for src in (out, err):
        if src and src.strip():
            tail = src.strip().splitlines()[-1][:160]
    if rc == exp:
        return "PASS", tail or f"exit {rc}"
    if rc == 3:
        return "SKIP", f"loud skip (exit 3): {tail}"
    return "FAIL", f"exit {rc} != expected {exp}: {tail}"


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--manifest", default=DEFAULT_MANIFEST)
    ap.add_argument("--section", default=None, help="run only rows with this section value")
    ap.add_argument("--json-out", default=None, help="write machine-readable results JSON here")
    ap.add_argument("--timeout", type=int, default=TIMEOUT_DEFAULT)
    args = ap.parse_args()

    with open(args.manifest) as f:
        doc = yaml.safe_load(f)
    reqs = doc.get("requirements", [])
    if args.section:
        reqs = [r for r in reqs if r.get("section") == args.section]
    if not reqs:
        print(f"[DOD-FAIL] no requirements matched (section={args.section})", file=sys.stderr)
        return 2

    results = []
    for req in reqs:
        rid = req.get("id", "?")
        verdict, detail = run_gate(req, args.timeout)
        results.append({"id": rid, "section": req.get("section"), "status": req.get("status"),
                        "verdict": verdict, "detail": detail})
        c = {"PASS": GREEN, "FAIL": RED, "SKIP": YELLOW}[verdict]
        print(f"{color(c, verdict):5} {rid:28} {detail}")

    n_pass = sum(1 for r in results if r["verdict"] == "PASS")
    n_fail = sum(1 for r in results if r["verdict"] == "FAIL")
    n_skip = sum(1 for r in results if r["verdict"] == "SKIP")
    n_alive_fail = sum(1 for r in results if r["verdict"] == "FAIL" and r["status"] == "alive")

    print()
    print(f"[DOD] {n_pass} PASS / {n_fail} FAIL / {n_skip} SKIP "
          f"({len(results)} rows, section={args.section or 'all'})")
    if n_alive_fail:
        print(f"[DOD-FAIL] {n_alive_fail} alive-row FAIL(s) — honest baseline recorded")
        rc = 1
    else:
        print("[DOD] no FAIL among status:alive rows")
        rc = 0

    if args.json_out:
        with open(args.json_out, "w") as f:
            json.dump({"at": datetime.now(timezone.utc).isoformat(),
                       "manifest": args.manifest, "section": args.section,
                       "results": results, "summary": {"pass": n_pass, "fail": n_fail,
                                                       "skip": n_skip, "exit": rc}}, f, indent=2)
        print(f"[DOD] results JSON -> {args.json_out}")
    return rc


if __name__ == "__main__":
    sys.exit(main())
