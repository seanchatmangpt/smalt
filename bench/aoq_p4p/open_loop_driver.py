#!/usr/bin/env python3
"""Open-loop load driver for AOQ P4P benchmarking (Python 3.13 stdlib only).

Measures coordinated-omission-free latency as ``t_resp - t_intended``,
stamps ``topology = "SINGLE_HOST_LOOPBACK"`` and ``aws_3az_comparable = False``,
reports ``p50/p95/p99/p99.9`` latencies, Wilson 95% CI on success rate,
exact ``N``, and the current Git SHA.
"""

from __future__ import annotations

import argparse
import json
import math
import subprocess
import sys
import time
from typing import Callable

TOPOLOGY = "SINGLE_HOST_LOOPBACK"
AWS_3AZ_COMPARABLE = False
WILSON_Z_95 = 1.959963984540054


def get_git_sha() -> str:
    try:
        out = subprocess.check_output(
            ["/usr/bin/git", "rev-parse", "HEAD"],
            stderr=subprocess.DEVNULL,
            text=True,
        ).strip()
        return out if out else "unknown"
    except Exception:
        return "unknown"


def wilson_ci_95(successes: int, total: int, z: float = WILSON_Z_95) -> dict[str, float]:
    """Compute Wilson 95% confidence interval for binomial proportion."""
    if total <= 0:
        return {"low": 0.0, "high": 0.0, "p_hat": 0.0}
    p_hat = successes / total
    z2 = z * z
    denom = 1.0 + z2 / total
    center = (p_hat + z2 / (2.0 * total)) / denom
    half = (z * math.sqrt((p_hat * (1.0 - p_hat) + z2 / (4.0 * total)) / total)) / denom
    return {
        "low": max(0.0, center - half),
        "high": min(1.0, center + half),
        "p_hat": p_hat,
    }


def percentile(sorted_values: list[float], p: float) -> float:
    """Nearest-rank percentile for a non-empty sorted list."""
    if not sorted_values:
        return 0.0
    if p <= 0.0:
        return sorted_values[0]
    if p >= 100.0:
        return sorted_values[-1]
    rank = math.ceil((p / 100.0) * len(sorted_values)) - 1
    rank = max(0, min(len(sorted_values) - 1, rank))
    return sorted_values[rank]


def run_open_loop(
    op: Callable[[int], bool],
    count: int,
    rate_hz: float,
    *,
    git_sha: str | None = None,
) -> dict[str, object]:
    """Execute ``count`` open-loop operations at ``rate_hz``.

    Each operation's intended dispatch time ``t_intended`` is fixed by the
    schedule ``t0 + i * interval_ns``. Latency is stamped as ``t_resp - t_intended``
    so stalls/pauses are never hidden by coordinated omission.
    """
    if count <= 0:
        raise ValueError("count must be positive")
    if rate_hz <= 0:
        raise ValueError("rate_hz must be positive")

    interval_ns = int(1_000_000_000 / rate_hz)
    t0_ns = time.monotonic_ns()

    latencies_ms: list[float] = []
    successes = 0
    failures = 0

    for i in range(count):
        t_intended_ns = t0_ns + i * interval_ns
        now_ns = time.monotonic_ns()
        if now_ns < t_intended_ns:
            time.sleep((t_intended_ns - now_ns) / 1_000_000_000.0)

        try:
            ok = bool(op(i))
        except Exception:
            ok = False

        t_resp_ns = time.monotonic_ns()
        latency_ns = t_resp_ns - t_intended_ns
        latencies_ms.append(latency_ns / 1_000_000.0)

        if ok:
            successes += 1
        else:
            failures += 1

    sorted_lats = sorted(latencies_ms)
    pcts = {
        "p50": round(percentile(sorted_lats, 50.0), 3),
        "p95": round(percentile(sorted_lats, 95.0), 3),
        "p99": round(percentile(sorted_lats, 99.0), 3),
        "p99.9": round(percentile(sorted_lats, 99.9), 3),
    }

    return {
        "topology": TOPOLOGY,
        "aws_3az_comparable": AWS_3AZ_COMPARABLE,
        "n": count,
        "successes": successes,
        "failures": failures,
        "rate_hz": rate_hz,
        "latency_formula": "t_resp - t_intended",
        "percentiles_ms": pcts,
        "p50_ms": pcts["p50"],
        "p95_ms": pcts["p95"],
        "p99_ms": pcts["p99"],
        "p99_9_ms": pcts["p99.9"],
        "wilson_95_ci": wilson_ci_95(successes, count),
        "git_sha": git_sha if git_sha is not None else get_git_sha(),
    }


def run_pause_red_witness(
    count: int = 100,
    rate_hz: float = 1000.0,
    pause_ms: float = 250.0,
    pause_at: int = 50,
) -> dict[str, object]:
    """Red witness: inject a 250 ms pause and assert p99 >= 250 ms."""
    pause_s = pause_ms / 1000.0

    def op(idx: int) -> bool:
        if idx == pause_at:
            time.sleep(pause_s)
        return True

    report = run_open_loop(op, count=count, rate_hz=rate_hz)
    p99 = float(report["p99_ms"])
    assert p99 >= pause_ms, f"RED WITNESS FAILED: expected p99 >= {pause_ms} ms, got {p99} ms"
    report["red_witness"] = {
        "name": "pause_250ms_p99_ge_250ms",
        "pause_ms": pause_ms,
        "pause_at": pause_at,
        "passed": True,
    }
    return report


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="AOQ P4P open-loop load driver")
    parser.add_argument("--red-witness", action="store_true", help="Run 250 ms pause red witness")
    parser.add_argument("--count", type=int, default=100, help="Exact N operations")
    parser.add_argument("--rate-hz", type=float, default=200.0, help="Open-loop arrival rate (Hz)")
    parser.add_argument("--pause-ms", type=float, default=250.0, help="Injected pause duration (ms)")
    args = parser.parse_args(argv)

    if args.red_witness:
        result = run_pause_red_witness(
            count=args.count,
            rate_hz=args.rate_hz,
            pause_ms=args.pause_ms,
            pause_at=args.count // 2,
        )
    else:
        result = run_open_loop(lambda _i: True, count=args.count, rate_hz=args.rate_hz)

    print(json.dumps(result, indent=2, sort_keys=True))
    return 0


if __name__ == "__main__":
    sys.exit(main())
