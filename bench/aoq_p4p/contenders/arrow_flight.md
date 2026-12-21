# Arrow Flight Contender — Minimal Runnable Harness Spec

- **Lane**: P18 (`Arrow Flight`)
- **Status**: `MISSING_LOCAL`
- **Reason**: `arrow-flight` crate is not present in the offline Cargo cache (`/Users/sac/.cargo/registry/cache` or `/Users/sac/.cargo/registry/src`).
- **Numbers**: None (zero fake numbers recorded).

## Minimal Runnable Harness Spec

When `arrow-flight` is available offline (or in a networked build environment):

1. **Dependency**:
   ```toml
   [dependencies]
   arrow-flight = { version = "53", features = ["flight-sql-experimental"] }
   arrow-array = "53"
   arrow-schema = "53"
   tokio = { version = "1", features = ["rt-multi-thread", "macros"] }
   tonic = "0.12"
   ```

2. **Server**:
   - Bind a `tonic::transport::Server` on `127.0.0.1:0` implementing `arrow_flight::flight_service_server::FlightService`.
   - Implement `do_get` to stream pre-allocated `RecordBatch` payloads matching the `aoq_p4p` benchmark schema.

3. **Client / Benchmark Driver**:
   - Connect via `FlightClient` to the loopback endpoint.
   - Measure end-to-end latency and throughput across fixed batch sizes (`1K`, `64K`, `1M` rows) with warmup iterations excluded.
   - Record raw wall-clock nanoseconds, bytes transferred, and CPU/RSS snapshots to JSON with no synthetic estimates.

4. **Verification**:
   - Run with `cargo test --offline` once `arrow-flight` is vendored or cached locally.
