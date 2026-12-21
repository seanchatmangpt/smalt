# LOOP-0xAUTO v26.12.19 — `ShmRing` and `AdmissionGate` Phase Mapping

Status: architectural mapping (not yet wired as a single pipeline in `smalt`). No `LOOP-0xAUTO`, `0xAUTO`, or `v26.12.19` references exist in `/Users/sac/smalt/` at HEAD `c860b124`.

## 1. Repository Anchors (`/Users/sac/smalt/`)

- Shared-memory ring transport:
  - `lib/smalt/storage/shm_ring.ex` (`Smalt.Storage.ShmRing`, `GenServer`)
  - `native/shm_ring/smalt_shm_port.c` (zero-dependency C11 `MAP_SHARED` POSIX Port, `{:packet, 4}` big-endian framing, `16 MiB` packet limit)
  - Binary installed to `_build/<env>/lib/smalt/priv/smalt_shm_port` (compiled on demand via `ensure_port_compiled!/0`).
- Pure admission gate:
  - `lib/smalt/graphlaw_ex/admission_gate.ex` (`Smalt.GraphlawEx.AdmissionGate`)
- Adjacent existing callers (for seam context only):
  - `lib/smalt/graphlaw_ex/shacl_admission.ex` (`Smalt.GraphlawEx.ShaclAdmission` — mints admission envelopes over the pinned GraphLaw engine via `:gl_engine_digest`)
  - `lib/smalt/aoq/admission.ex` (`Smalt.Aoq.Admission` — micro-batch fold -> `ShaclAdmission.admit/2` -> `AdmissionGate.gate/3`, cap `32` frames/batch)
- Config:
  - `config/config.exs:46-56`: `config :smalt, :graphlaw_ex_gate` defaults to `enabled: false, engine_digest: nil, max_queue: 64, fail_closed: true`.
  - `config/dev.exs:6` and `config/test.exs:20`: override `enabled: true`.

## 2. Phase Mapping Summary

| `LOOP-0xAUTO` Phase | Primary Module / Component | Role | Side Effects |
| --- | --- | --- | --- |
| **Sense** | `Smalt.Storage.ShmRing` (`init/1`, `info/1`, `stats/1`) + `native/shm_ring/smalt_shm_port.c` (`op 1` open, `op 4` stats) | Resolve/open `MAP_SHARED` arena, observe atomic cursors (`head`, `tail`, `len`) and header counters | Creates/truncates arena file when `create: true`; read-only header observation on `stats/1` |
| **Ingest** | `Smalt.Storage.ShmRing` (`push_raw/2`, `push_packet/2`, `pop_raw/1`, `pop_packet/1`) + `smalt_shm_port.c` (`op 2` push, `op 3` pop) | Move fixed-size, 64-byte-aligned frames across the C11 Port boundary into/out of the ring | Advances `head`/`tail` with release/acquire ordering; increments `total_sent`, `total_adm`, `total_ref` |
| **Validate** | `Smalt.GraphlawEx.AdmissionGate` (`gate/3`) | Pure fail-closed verification of method, 5-key envelope, byte-exact payload, payload cap, engine digest, receipt hex format, and optional replay set | None (pure function; caller records accepted receipts post-commit) |

## 3. Phase Contracts

### 3.1 Sense (`Smalt.Storage.ShmRing` arena & telemetry)

- **Directory resolution (`shm_dir/0`)**:
  1. `SMALT_SHM_DIR` if set and non-empty (creates directory if missing).
  2. `/dev/shm` if present and writable (Linux `tmpfs`).
  3. `System.tmp_dir!()` fallback (`$TMPDIR` on macOS Darwin).
- **Arena geometry**:
  - `1024`-byte header offset (`@shm_header_offset`), matching `arcus/internal/ringbuf/shm_ring.go`.
  - `ShmRingHeader` (`384` bytes, `_Static_assert` checked in C):
    - `head` (`_Atomic uint64_t`) at offset `0`
    - `tail` (`_Atomic uint64_t`) at offset `128`
    - `total_sent`, `total_adm`, `total_ref`, `total_pruned`, `total_cleared` (`_Atomic uint64_t`) at offsets `256..288` (trailing 88 bytes padding)
  - Payload region starts at offset `1024`, size `slots * frame_bytes`.
  - Constraints: `slots >= 1` (default `64`), `frame_bytes >= 64` and multiple of `64` (default `4096`).
- **Observation (`stats/1`, `op 4`)**:
  - Reads `head` and `tail` with `memory_order_acquire`, counters with `memory_order_relaxed`.
  - Returns `%{head, tail, len: head - tail, total_sent, total_adm, total_ref, total_pruned, total_cleared}`.
  - Backpressure is directly observable via `len == slots` and rising `total_ref`.
- **Lifecycle**: `start_link/1` defaults to `create: true` and `unlink_on_stop: create?`. Attaching with `create: false` verifies `st.st_size >= 1024 + slots * frame_bytes` (returns `"shm_file_too_small"` otherwise).

### 3.2 Ingest (`Smalt.Storage.ShmRing` framed transport)

- **Port protocol**: Erlang Port `{:packet, 4}` (4-byte big-endian length prefix on stdin/stdout). C port enforces `1 <= len <= 16 MiB` (`16 * 1024 * 1024`); violations return `"invalid_packet_length"` and close the port.
- **Operations**:
  - `push_raw/2` (`op 2`): requires `byte_size(frame) == frame_bytes`; else `{:error, {:frame_length_mismatch, actual, expected}}`.
  - `push_packet/2` (`op 2`): encodes `<<plen::32-little, payload::binary, 0::size(pad_len * 8)>>`. Rejects `plen + 4 > frame_bytes` with `{:error, :frame_too_large}`.
  - `pop_raw/1` (`op 3`): returns `{:ok, frame}` or `{:error, :empty}`.
  - `pop_packet/1` (`op 3`): validates `plen + 4 <= frame_bytes` and `byte_size(rest) >= plen`; corrupt framing stops the GenServer with `:corrupt_packet_frame`.
- **Ring backpressure & ordering** (`smalt_shm_port.c:224-257`):
  - Push increments `total_sent`, loads `head` (relaxed) and `tail` (acquire). If `head - tail >= slots`, increments `total_ref` and returns `{:error, :full}` without dropping or overwriting slots.
  - Otherwise copies frame to `payload + (head % slots) * frame_bytes`, increments `head` (release), increments `total_adm`.
  - Pop loads `head` (acquire) and `tail` (relaxed); returns `{:error, :empty}` when equal; otherwise copies frame and increments `tail` (release).
- **RPC failure posture**: 5 s default call timeout (`:port_timeout`); closed/exited port stops the GenServer with `:port_closed` or `{:port_exited, status}`.

### 3.3 Validate (`Smalt.GraphlawEx.AdmissionGate`)

`AdmissionGate.gate(method, envelope, opts \\ [])` returns `:ok` or `{:refused, code, details}`. It performs no ETS writes, no `:persistent_term` writes, and no counter bumps.

Config check (`gate_config/1`): reads `Application.get_env(:smalt, :graphlaw_ex_gate, [])` on every gated call.
- If `enabled: false` (default in `config/config.exs`), short-circuits to `:ok` before validation.
- If the env key is absent, defaults to `enabled: true`.
- `max_queue` is currently unused by the pure gate.

Ordered validation chain (first failure wins):

| Step | Check | Refusal Code | Notes |
| --- | --- | --- | --- |
| 1 | Method filter | — | `GET`, `HEAD`, `OPTIONS` pass ungated. `PUT`, `POST`, `DELETE`, and any unknown method are gated (fail-closed). |
| 2 | Envelope keys | `:smalt_no_receipt` | Must be a map with non-nil, non-false values for `admitted_mutation`, `payload_bytes`, `receipt_sha512` (ABI v2; legacy key `receipt_blake3` deprecated), `engine_digest`, `ocel_frame`. |
| 3 | Payload | `:smalt_payload_mismatch` / `:smalt_oversize` | `payload_bytes` must be binary; must equal `opts[:body]` byte-exactly when supplied; `byte_size(payload_bytes) <= max_request_bytes` (default `16 MiB`, mirroring `GraphlawEx.ABI.max_request_bytes/0` and the C port's `{:packet, 4}` cap). |
| 4 | Engine digest | `:smalt_engine_drift` | Compares `envelope.engine_digest` against `opts[:engine_digest]` (fallback: `:persistent_term.get(opts[:engine_digest_key], nil)`). Present mismatch always refuses. Missing expected digest refuses when `fail_closed: true` (default) and admits when `fail_closed: false` (admit-and-seal for unavailability only). |
| 5 | Receipt format | `:smalt_receipt_invalid` | `receipt_sha512` (SHA-512 ABI v2) must be a binary matching `^[0-9a-f]{128}$` (128-hex lowercase). |
| 6 | Replay check | `:smalt_receipt_replay_fail` | If `opts[:seen_receipts]` is a `%MapSet{}` containing the receipt, refuse. Absent ledger skips check (shallow mode). Wrong ledger type raises `FunctionClauseError`. |

## 4. Boundary Notes & Known Gaps

1. **No direct `ShmRing` -> `AdmissionGate` bridge exists**: `lib/smalt/storage/shm_ring.ex` does not call `AdmissionGate` or `ShaclAdmission`, and `AdmissionGate` has no awareness of `ShmRing`. Any `LOOP-0xAUTO` consumer loop must pop frames via `ShmRing.pop_packet/1` or `ShmRing.pop_raw/1`, obtain/construct the 5-key admission envelope, and call `AdmissionGate.gate/3` before committing to `Smalt.Store`.
2. **Envelope minting is external to `AdmissionGate`**: `AdmissionGate` verifies structure, byte equality, digest equality, hex format, and optional replay; it does not recompute SHA-512 (ABI v2, 128-hex lowercase) digests or invoke SHACL validation. That responsibility lies upstream (e.g., `Smalt.GraphlawEx.ShaclAdmission` / `Smalt.Aoq.Admission`).
3. **Packet size alignment**: Default `ShmRing` `frame_bytes` is `4096` (max packet payload `4092` bytes). Both `smalt_shm_port.c` and `AdmissionGate.max_payload/0` share the `16 MiB` hard ceiling, so `frame_bytes` must be sized explicitly for larger payloads.
4. **C port header counters**: `total_pruned` and `total_cleared` exist in `ShmRingHeader` and are reported by `stats/1`, but `smalt_shm_port.c` never increments them.
5. **Production config default**: `config/config.exs` sets `graphlaw_ex_gate: [enabled: false]`. Environments intending strict `Validate` enforcement must explicitly set `enabled: true` (as `dev.exs` and `test.exs` do) and pin `engine_digest`.
6. **Dependency scoping**: `:graphlaw_ex` is declared `only: [:dev, :test]` in `mix.exs`; `AdmissionGate` itself keeps `@max_payload` mirrored locally so it remains decidable without loading `graphlaw_ex`.
