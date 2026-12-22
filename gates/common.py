"""Shared substrate-boot + verdict-receipt machinery for the invariant gates.

Pattern source: scripts/bench.py (spawn -> TCP wait -> killpg + lsof sweep)
and scripts/stress/amqp_throughput.py (MIX_ENV=test private ports via
SMALT_TEST_*_PORT env). Stdlib only.

Fail-closed contract: a gate exits 0 only when
  (a) the positive capture against the LIVE substrate passes its verdict, and
  (b) every negative fixture (mutated observation copy) is REFUSED by the
      same verdict function -- proving the gate is non-vacuous.
"""

import json
import os
import signal
import ssl
import socket
import subprocess
import sys
import tempfile
import time

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def resolve_toolchain_env():
    """Return an env dict whose PATH resolves the repo-pinned toolchain.

    BK-35 harness-gap fix: `mix` on ambient PATH resolves to Homebrew
    Elixir 1.19.5 / OTP-28, not the repo-pinned asdf versions from
    .tool-versions — every substrate boot died rc=1 pre-bind and the gate
    verdict was void (all-6-FAIL that looked like defects). Read
    .tool-versions (elixir/erlang lines), prepend the matching asdf install
    bin dirs; fall back to ambient PATH with a LOUD warning if the asdf
    dirs are absent. Prints "toolchain: elixir X / OTP Y (...)" either way.
    """
    env = dict(os.environ)
    elixir_v, erlang_v = None, None
    try:
        with open(os.path.join(REPO, ".tool-versions")) as f:
            for line in f:
                parts = line.split()
                if len(parts) >= 2:
                    if parts[0] == "elixir" and elixir_v is None:
                        elixir_v = parts[1]
                    elif parts[0] == "erlang" and erlang_v is None:
                        erlang_v = parts[1]
    except OSError as e:
        print(f"WARNING [gate] could not read .tool-versions: {e}")

    asdf_dir = os.path.join(os.path.expanduser("~"), ".asdf", "installs")
    prefix_dirs = []
    if elixir_v:
        d = os.path.join(asdf_dir, "elixir", elixir_v, "bin")
        if os.path.isdir(d):
            prefix_dirs.append(d)
    if erlang_v:
        d = os.path.join(asdf_dir, "erlang", erlang_v, "bin")
        if os.path.isdir(d):
            prefix_dirs.append(d)
    if elixir_v and erlang_v and len(prefix_dirs) == 2:
        env["PATH"] = os.pathsep.join(prefix_dirs + [env.get("PATH", "")])
        print(f"toolchain: elixir {elixir_v} / OTP {erlang_v} "
              f"(resolved from .tool-versions -> asdf installs)")
    else:
        # Fall back to ambient PATH, loudly: the spawned mix may not be the
        # pinned one and the gate verdict must be read with that in mind.
        print(f"WARNING [gate] asdf toolchain dirs not found for "
              f"elixir {elixir_v} / erlang {erlang_v}; falling back to "
              f"AMBIENT PATH — substrate-dependent verdict may be VOID "
              f"(BK-35 class). Resolved dirs: {prefix_dirs or 'none'}")
        print(f"toolchain: elixir {elixir_v} / OTP {erlang_v} "
              f"(NOT resolved — ambient PATH fallback)")
    return env


TOOLCHAIN_ENV = resolve_toolchain_env()

# Canonical substrate lifecycle helpers (DX lane cycle 11): gates previously
# carried a third copy of the wait/kill/port-free triplet; thin delegation
# preserves the exact gates semantics (poll 0.05, RuntimeErrors, sweep-all).
sys.path.insert(0, os.path.join(REPO, "scripts", "stress"))
import _substrate  # noqa: E402
HOST = "127.0.0.1"
API_VERSION = "2021-01-01"
RECEIPT_DIR = os.path.join(REPO, "tmp", "invariant-gates")
DRIVER = os.path.join(REPO, "gates", "amqp_invariant_driver.exs")

# Post-WO-32 cordon (43e68a45, v26.10.31): the BEAM no longer binds the
# plaintext ARM front door (9443-class) or the ARM TLS twin (9444-class).
# ControlSupervisor mounts NO listener (lib/smalt/plane/control_supervisor.ex
# moduledoc): the ARM face — including the STS token endpoint
# POST /{tenant}/oauth2/v2.0/token — rides the data-plane TLS twin
# (Smalt.Application.TlsTwinDispatch on :egress_tls_port, enabled here by
# SMALT_TLS_ALL_PLANES=1; TLS-everywhere P14). The gate's "arm" key is that
# face port: an https port serving BOTH the ArmGateway router (oauth2,
# /subscriptions SB management) and the EgressRouter (/kv, blob, ...) via the
# TlsTwinDispatch prefix dispatch. "arm_tls" is RETIRED — no BEAM listener
# exists behind it post-cordon.
PORT_KEYS = ("arm", "egress", "amqp", "event_hubs", "mcp")
ENV_NAMES = {
    # gate "arm" key -> the TlsTwinDispatch https port (:egress_tls_port)
    "arm": "SMALT_TEST_EGRESS_TLS_PORT",
    "egress": "SMALT_TEST_EGRESS_PORT",
    "amqp": "SMALT_TEST_AMQP_PORT",
    "event_hubs": "SMALT_TEST_EVENT_HUBS_PORT",
}
# CA-signed dev pair the TLS twin must serve (verified by http(tls=True);
# without these the twin auto-generates a port-keyed self-signed cert under
# tmp/dev-certs/ which no client can verify).
DEV_CERT = os.path.join(REPO, ".smalt", "tls", "dev-cert.pem")
DEV_KEY = os.path.join(REPO, ".smalt", "tls", "dev-key.pem")
DEV_CA = os.path.join(REPO, ".smalt", "tls", "ca-cert.pem")


def free_port():
    s = socket.socket()
    s.bind((HOST, 0))
    port = s.getsockname()[1]
    s.close()
    return port


def pick_ports():
    return {k: free_port() for k in PORT_KEYS}


def wait_port_free(port, timeout_s=20.0):
    return _substrate.wait_port_free(port, timeout_s=timeout_s)


def spawn_substrate(ports, shared_key=None, tries=3):
    """Boot `mix run --no-halt` under MIX_ENV=test on private ports.

    TOCTOU re-pick retry (lens-3 cycle 2): on a pre-bind substrate exit
    (rc=1) — a sibling lane's ephemeral pick steals one of the freshly probed
    free ports in the pick->bind window (witnessed: `substrate exited rc=1
    before binding :60074`, lock-clamp gate, 2026-10-15, ~50% gate-run flake
    under sibling fan-out load) — kill, re-pick EVERY port fresh, retry.
    `ports` is mutated in place so callers observe the re-picked values.
    """
    last_err = None
    for attempt in range(1, tries + 1):
        if not wait_port_free(ports["arm"]):
            raise RuntimeError(f"arm port {ports['arm']} not free before boot")
        env = dict(TOOLCHAIN_ENV)
        env["MIX_ENV"] = "test"
        for key, var in ENV_NAMES.items():
            env[var] = str(ports[key])
        # WO-32 cordon boot: enable the data-plane TLS twin (the post-cordon
        # ARM face) and pin the CA-signed dev pair so the gate's https client
        # can verify the chain (a port-keyed self-signed auto-cert would make
        # every http(tls=True) call fail chain verification).
        if not (os.path.isfile(DEV_CERT) and os.path.isfile(DEV_KEY)
                and os.path.isfile(DEV_CA)):
            raise RuntimeError(
                "gate TLS twin requires the repo dev cert triple "
                f"({DEV_CERT}, {DEV_KEY}, {DEV_CA}) — run scripts/gen_dev_cert.sh")
        env["SMALT_TLS_ALL_PLANES"] = "1"
        env["SMALT_TLS_CERTFILE"] = DEV_CERT
        env["SMALT_TLS_KEYFILE"] = DEV_KEY
        cmd = [
            "mix", "run", "--no-deps-check", "--no-start", "-e",
            # put_env BEFORE app start: :mcp_port has no SMALT_TEST_* env override
            # (config/test.exs covers arm/arm_tls/egress/amqp/event_hubs only), and
            # another lane's substrate may hold the default 9545.
            f'Application.put_env(:smalt, :mcp_port, {ports["mcp"]}); '
            f'Application.put_env(:smalt, :sb_shared_key, "{shared_key or ""}"); '
            '{:ok, _} = Application.ensure_all_started(:smalt); '
            'Process.sleep(:infinity)',
        ]
        log_path = os.environ.get("SMALT_GATE_LOG")
        tmp_log = None
        if not log_path:
            tmp_log = tempfile.NamedTemporaryFile(
                prefix="smalt-gate-substrate-", suffix=".log", delete=False)
            log_path = tmp_log.name
            logf = tmp_log
        else:
            logf = open(log_path, "w")
        proc = subprocess.Popen(
            cmd,
            cwd=REPO,
            env=env,
            stdout=logf,
            stderr=subprocess.STDOUT,
            start_new_session=True,
            stdin=subprocess.DEVNULL,
        )
        if logf:
            logf.close()
        try:
            try:
                # Post-cordon boot contract: the BEAM binds egress (plaintext
                # 8443-class), amqp/event_hubs (5672/5673-class), mcp and the
                # TLS twin (the "arm" key). It NEVER binds a plaintext ARM
                # port — waiting on one times out (D33 BLOCKED-BOOT witness:
                # `substrate never bound :53068 within 120.0s`, pre-fix run
                # 2026-11-04).
                wait_for_port(ports["egress"], proc)
                wait_for_port(ports["amqp"], proc)
                wait_for_port(ports["arm"], proc)
            except RuntimeError:
                raise
            except BaseException:
                # Teardown on ANY escape (lens-4 cycle 6; mutation court
                # lens-5 cycle 1: guard removal -> 2/2 ORPHAN, handler
                # removal -> 2/2 ORPHAN, unmutated -> 2/2 CLEAN).
                _substrate.kill_substrate(proc, ports=())
                raise
            if tmp_log:
                os.unlink(tmp_log.name)
            return proc
        except RuntimeError as e:
            last_err = e
            # Typed failure classification (lens-4 cycle 1): a pre-bind rc=1
            # is not always a port steal. Read the substrate log: a compile
            # error means the SHARED tree is broken (compile-freeze class) —
            # retrying cannot help, so fail closed immediately with the
            # compile context instead of burning `tries` mix boots.
            log_text = ""
            try:
                with open(log_path) as lf:
                    log_text = lf.read()
            except OSError:
                pass
            if "== Compilation error" in log_text or "(CompileError)" in log_text:
                tail = log_text.strip().splitlines()[-12:]
                raise RuntimeError(
                    "substrate COMPILE-FAILED pre-bind (shared tree broken, "
                    "compile-freeze class; no port retry): ...\n"
                    + "\n".join(tail)) from e
            if tmp_log:
                try:
                    os.unlink(tmp_log.name)
                except OSError:
                    pass
            # Retry teardown: kill ONLY our child's process group — never the
            # lsof sweep. The port we lost was stolen by (or now belongs to)
            # another process; sweeping it would kill a sibling's live holder.
            _substrate.kill_substrate(proc, ports=())
            if attempt == tries:
                raise
            fresh = pick_ports()
            ports.clear()
            ports.update(fresh)
            print(f"[gate] substrate port stolen pre-bind; re-picked all five "
                  f"-> {ports['arm']}/{ports['egress']}/{ports['amqp']} "
                  f"(attempt {attempt + 1}/{tries})")
    raise last_err or RuntimeError("spawn_substrate: exhausted retries")


def wait_for_port(port, proc, timeout_s=120.0):
    return _substrate.wait_for_port(port, proc=proc, timeout_s=timeout_s,
                                    poll=0.05)


def kill_substrate(proc, ports):
    """SIGKILL the process group, then sweep every gate port holder."""
    _substrate.kill_substrate(proc, ports=tuple(ports.values()))


def http(port, method, path, body=None, headers=None, timeout=15, tls=False):
    """Return (status, header-dict, parsed-json-or-raw-text).

    tls=True opens https against the post-cordon ARM face (the TLS twin /
    TlsTwinDispatch port, gate key "arm") with chain verification against the
    repo dev CA (.smalt/tls/ca-cert.pem). check_hostname is disabled: the
    gate connects by IP and the leaf's SAN already carries IP:127.0.0.1 — the
    chain check is the load-bearing verification, never skipped.
    """
    import http.client
    if tls:
        ctx = ssl.create_default_context(cafile=DEV_CA)
        ctx.check_hostname = False
        conn = http.client.HTTPSConnection(HOST, port, context=ctx, timeout=timeout)
    else:
        conn = http.client.HTTPConnection(HOST, port, timeout=timeout)
    data = None
    hdrs = dict(headers or {})
    if body is not None:
        data = body if isinstance(body, (bytes, str)) else json.dumps(body)
        if isinstance(data, str):
            data = data.encode()
        hdrs.setdefault("Content-Type", "application/json")
        hdrs["Content-Length"] = str(len(data))
    try:
        conn.request(method, path, body=data, headers=hdrs)
        resp = conn.getresponse()
        raw = resp.read()
        status = resp.status
        resp_headers = {k.lower(): v for k, v in resp.getheaders()}
    finally:
        conn.close()
    try:
        parsed = json.loads(raw) if raw else None
    except ValueError:
        parsed = raw.decode("utf-8", "replace")
    return status, resp_headers, parsed


class GateFailure(RuntimeError):
    pass


def run_gate(name, capture, verdict, mutate_fixtures):
    """Fail-closed gate driver shared by every checker.

    capture() -> observations dict from the LIVE substrate.
    verdict(obs) -> (ok: bool, details: list[str]).
    mutate_fixtures(obs) -> list[(fixture_name, mutated_obs)] — each MUST be
    refused by verdict() or the gate is vacuous and fails.
    """
    ports = pick_ports()
    proc = None
    t0 = time.monotonic()
    positive, details, fixtures = "ERROR", [], []
    import base64
    shared_key = base64.b64encode(os.urandom(48)).decode()

    # SIGTERM -> SystemExit (lens-4 cycle 6): a gate killed by an external
    # timeout must run its finally-block teardown, not orphan the substrate
    # (witnessed: a 40-minute PPID-1 beam left by a SIGTERM'd gate, reaped
    # from pgid 70159, 2026-10-15). SIGINT already raises KeyboardInterrupt.
    def _on_sigterm(signum, frame):
        raise SystemExit(128 + signum)

    _old_sigterm = signal.signal(signal.SIGTERM, _on_sigterm)
    try:
        proc = spawn_substrate(ports, shared_key)
        obs = capture(ports, shared_key)
        obs["ports"] = ports
        ok, details = verdict(obs)
        positive = "PASS" if ok else "FAIL"
        print(f"{'PASS' if ok else 'FAIL'} {name}/positive: {details}")

        fixtures = []
        for fname, fobs in mutate_fixtures(obs):
            fok, fdetails = verdict(fobs)
            detected = not fok
            print(f"{'PASS' if detected else 'FAIL'} {name}/fixture:{fname} "
                  f"({'refused' if detected else 'ACCEPTED — VACUOUS GATE'}: {fdetails})")
            fixtures.append({"fixture": fname, "detected": detected,
                             "verdict_details": fdetails})

        verdict_ok = ok and all(f["detected"] for f in fixtures)
    except Exception as exc:
        verdict_ok = False
        positive = "ERROR"
        details = [f"{type(exc).__name__}: {exc}"]
        print(f"ERROR {name}: {details[0]}")
    finally:
        kill_substrate(proc, ports)
        signal.signal(signal.SIGTERM, _old_sigterm)

    receipt = {
        "schema": "smalt-invariant-gate/v1",
        "name": name,
        "date": time.strftime("%Y-%m-%d"),
        "elapsed_s": round(time.monotonic() - t0, 3),
        "subject": {"repo": REPO, "mix_env": "test", "private_ports": ports},
        "positive": positive,
        "positive_details": details if positive != "PASS" else [],
        "fixtures": fixtures,
        "verdict": "PASS" if verdict_ok else "FAIL",
    }
    os.makedirs(RECEIPT_DIR, exist_ok=True)
    path = os.path.join(RECEIPT_DIR, f"{name}-receipt.json")
    with open(path, "w") as f:
        json.dump(receipt, f, indent=2)
    print(f"{name}: receipt {path} verdict={receipt['verdict']}")
    return 0 if verdict_ok else 1


def run_amqp_driver(mode, extra_env, timeout_s=300):
    """Run gates/amqp_invariant_driver.exs; parse its final GATE_JSON line."""
    env = dict(TOOLCHAIN_ENV)
    env["MIX_ENV"] = "test"
    env["SMALT_GATE_MODE"] = mode
    if "SMALT_SB_SHARED_KEY" not in env:
        env["SMALT_SB_SHARED_KEY"] = extra_env.pop(
            "SMALT_SB_SHARED_KEY",
            "Z0FhdGVzLXNoYXJlZC1rZXktbXVzdC1iZS1hdC1sZWFzdC0zMi1ieXRlcy1sb25nIQ==")
    env.update({k: str(v) for k, v in extra_env.items()})
    r = subprocess.run(["mix", "run", "--no-deps-check", "--no-start", DRIVER], cwd=REPO, env=env,
                       capture_output=True, text=True, timeout=timeout_s)
    line = None
    for raw in (r.stdout or "").splitlines():
        if raw.startswith("GATE_JSON "):
            line = raw[len("GATE_JSON "):].strip()
    if line is None:
        raise RuntimeError(
            f"driver mode={mode} produced no GATE_JSON (rc={r.returncode})\n"
            f"stdout tail: {(r.stdout or '')[-800:]}\nstderr tail: {(r.stderr or '')[-800:]}")
    return json.loads(line)
