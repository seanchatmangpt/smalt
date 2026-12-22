# ARROW_BLACKBOARD — `GLAWARRW` v2 / `L1BB-3` Slab-Exchange Contract

> **Release Status / Archival Header (`v26.12.21`)**
> - **Standing:** `PARTIAL_ALIVE` | `ga_eligible = false` | `OWNED_LOCAL_UNPLUGGABLE_ONLY`
> - **`smalt` `22547b9c`:** `arrow_blackboard_test.exs` `79/79`
> - **`chatman-lean-core` `ef42a2c`:** `arrow_bb_core` `1+59`, `lib/arrow_bb_core` `92/92`, `0xE811` seal PASS
> - **`planlaw` `1b1c3ce`:** `planlaw-arrow` `30/30`
> - Note: The integration contract below is preserved intact as the historical baseline prior to the `v26.12.21` updates above.

Status: integration contract (not yet wired in `smalt`). No `GLAWARRW` or `L1BB-3` references exist in `/Users/sac/smalt/lib/smalt/` or `/Users/sac/smalt/src/` at the time of writing.

## 1. Repository anchors (`/Users/sac/smalt/`)

- Package: `Smalt.MixProject` (`mix.exs`, app `:smalt`, version `26.11.14`, Elixir `~> 1.20`). No top-level `Cargo.toml`; Rust crates live under `cli/Cargo.toml` (`smaltctl`) and `native/io_uring_journal/Cargo.toml` (`io_uring_journal`).
- Shared-memory ring transport:
  - `lib/smalt/storage/shm_ring.ex` (`Smalt.Storage.ShmRing`, `GenServer`)
  - `native/shm_ring/smalt_shm_port.c` (C11 `MAP_SHARED` POSIX Port, `{:packet, 4}` framing, 16 MiB packet length cap)
  - Existing layout: `1024`-byte header (`head` at offset `0`, `tail` at offset `128`, atomic counters at `256..296`), followed by `slots * frame_bytes` (`frame_bytes >= 64`, multiple of `64`). Default: `slots = 64`, `frame_bytes = 4096`.
  - Directory resolution (`Smalt.Storage.ShmRing.shm_dir/0`): `SMALT_SHM_DIR`, then `/dev/shm` if present and writable, else `System.tmp_dir!()`.
- Existing Arrow IPC surface:
  - `lib/smalt/flight.ex` (`Smalt.Flight`: JSON ticket/GetFlightInfo shim, no gRPC)
  - `lib/smalt/flight/arrow.ex` (`Smalt.Flight.Arrow`: pure-Elixir Arrow IPC stream encoder for settlement rows, `schema_message/0`, `batch_message/1`, `eos/0`)
  - `lib/smalt/flight/fb.ex`, `lib/smalt/flight/row.ex`
- GraphLaw admission surface:
  - `mix.exs`: `{:graphlaw_ex, path: "../graphlaw/graphlaw_ex", only: [:dev, :test]}` and `ash_graphlaw_dep/0` (`ASH_GRAPHLAW_PATH` -> `../ash_graphlaw` -> `vendor/ash_graphlaw` -> optional).
  - `lib/smalt/graphlaw_ex/admission_gate.ex` (`Smalt.GraphlawEx.AdmissionGate`: pure ingress decision gate, 16 MiB `max_payload/0` cap matching `{:packet, 4}`).
  - `lib/smalt/graphlaw_ex/shacl_admission.ex`
  - `lib/smalt/graphlaw/` (`nt_serializer.ex`, `shacl_projection.ex`, `sql_row_gate.ex`, `sql_shape_gen.ex`, `validator.ex`)
- Persistence / store:
  - `lib/smalt/store.ex` (`Smalt.Store`), `src/` (Erlang store partition family compiled via `erlc_paths: ["lib/smalt/pipeline", "src"]`)
  - `native/io_uring_journal/` (Linux `io_uring`/`O_DIRECT` append journal; Darwin uses datasync fallback).

## 2. `GLAWARRW` v2 Wire Header (source: `../graphlaw/src/egress/arrow.rs`)

128-byte fixed little-endian header, `64`-byte aligned, followed by payload and `64`-byte zero-filled trailing pad:

`[128B header][payload][64B zero pad]`

| Offset | Size | Field | Constraint |
| --- | --- | --- | --- |
| `0..8` | 8 | `magic` | Exact `b"GLAWARRW"` |
| `8..10` | 2 | `schema_version` | `0x0002` (u16 LE) |
| `10..12` | 2 | `flags` | bit0 `HasNulls`, bit1 `BigEndian`, bit2 `StrictProjectionOrder`; unknown bits rejected |
| `12..16` | 4 | `batch_count` | u32 LE |
| `16..20` | 4 | `payload_offset` | Must equal `128` (u32 LE) |
| `20..28` | 8 | `payload_byte_len` | u64 LE |
| `28..36` | 8 | `total_byte_len` | Must equal `payload_byte_len + 128 + 64` (checked add) |
| `36..68` | 32 | `triples_digest` | `SHA-512[..32]` over triples-side witness |
| `68..100` | 32 | `columnar_digest` | `SHA-512[..32]` over payload region |
| `100..128` | 28 | `reserved` | Must be all zero bytes on the wire |

Trailing pad: `frame[total_byte_len - 64 .. total_byte_len]` must be all zero bytes.

## 3. `L1BB-3` Slab-Exchange Integration Boundary

1. **Transport**: Reuse `Smalt.Storage.ShmRing` (`lib/smalt/storage/shm_ring.ex` + `native/shm_ring/smalt_shm_port.c`) as the local `MAP_SHARED` slab ring. Each slot carries one complete `GLAWARRW` v2 frame (`[128B header][payload][64B zero pad]`).
2. **Sizing constraints**:
   - `frame_bytes` must be a multiple of `64` and `>= 128 + 64 + max_payload_bytes` (default `4096` bytes only holds payloads up to `3904` bytes).
   - Frames exceeding the C port's `16 MiB` `{:packet, 4}` packet limit (`native/shm_ring/smalt_shm_port.c:118`) and `Smalt.GraphlawEx.AdmissionGate` `max_payload/0` cap are rejected fail-closed.
3. **Producer / consumer obligations**:
   - **Producer (Rust / `graphlaw` or `smalt` Elixir)**: write Arrow IPC stream bytes (e.g., from `Smalt.Flight.Arrow.encode_stream/1`) as payload, compute `columnar_digest = SHA-512(payload)[..32]` and `triples_digest`, zero-fill `reserved` (`100..128`) and trailing 64 bytes, publish slot.
   - **Consumer (`smalt` via `Smalt.Storage.ShmRing`)**: verify `magic`, `schema_version == 0x0002`, known `flags` mask, `payload_offset == 128`, `total_byte_len == payload_byte_len + 192`, zero `reserved`, zero trailing pad, and `columnar_digest` before decoding Arrow IPC or passing bytes into `Smalt.GraphlawEx.AdmissionGate`.
4. **Failure posture**: Fail closed on any header/pad/digest mismatch or oversize frame. No silent truncation, no fallback to unframed raw bytes, no mutation of `Smalt.Store` prior to verification.
5. **Known gaps (unimplemented)**:
   - No `Smalt.Storage.ShmRing` consumer/producer wrapper for `GLAWARRW` v2 exists in `lib/smalt/`.
   - `Smalt.Flight.Arrow` does not currently emit `GLAWARRW` v2 headers or `SHA-512[..32]` digests.
   - `graphlaw_ex` is scoped to `only: [:dev, :test]` in `mix.exs`.
