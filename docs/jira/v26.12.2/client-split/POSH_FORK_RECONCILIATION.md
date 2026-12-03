# POSH Fork Reconciliation

Standing: PARTIAL

Subject: `smalt/posh` (canonical, module `smalt.dev/posh`, go 1.23.4) versus the Athena fork at
`<athena-root>/posh` (same module path, go 1.26.0). Method: `find` file-set diff plus `cmp` and
`diff` per shared file, read-only, this session. Nothing was built or tested (UNVERIFIED below).

## Measured delta

- smalt 234 files, fork 214 files.
- Byte-different shared files: 15.
- Fork-only file: 1 (`internal/armclient/client_test.go`).
- smalt-only files: 22 (3 are scratch, see Exclusions).

## Direction rule

smalt is canonical. Fork-side lines in shared files are mostly older, pre-hardening code
(sleep-based supervision, `http.ListenAndServe`, unbounded body decode). Reconcile means
fork := smalt, except the items under "Fork-only content to upstream first".

## A. Fork missing, copy from smalt verbatim

kv7 dialect (8443 data plane; distinct sub-dialect, never deleted with an ARM strip):

- `internal/dialect/azure/family_translate_kv7.go`
- `internal/dialect/azure/family_translate_kv7_test.go`
- `internal/dialect/azure/kv7_wire_court_test.go` (wire court, port stays verbatim)
- `internal/dialect/azure/contract_codes.go`
- `internal/dialect/azure/error_code_parity_court_test.go`
- `internal/dialect/azure/families.go` (adds the 11 `kv7` route rows, 19 diff lines; fork adds none)
- `internal/dialect/azure/kv7/kv7.go` (see B1 first)

Marketplace:

- `internal/marketplace/marketplace.go`, `marketplace_test.go`
- `internal/marketplace/aws_edp/aws_edp.go`, `aws_edp_test.go`
- `internal/marketplace/azure_macc/azure_macc.go`, `azure_macc_test.go`

Body-limit and receipt:

- `internal/mock/body_limit_test.go`
- `internal/mock/mock.go` (carries the body-limit change; 94 diff lines, see B2)
- `internal/receipt/BLAKE3_PIN.md`, `internal/receipt/chain_link_test.go`
- `internal/receipt/blake3_test.go` (53 diff lines, fork older)
- `cmd/posh/pprof_server_test.go`

## B. Shared files that differ (fork-only lines to review before overwrite)

| File | Fork-only lines | Disposition |
|---|---|---|
| `internal/dialect/azure/kv7/kv7.go` | `statusFor(ErrCode)` helper and `fmt.Errorf("kv7: %d %s", ...)` at the refusal site | B1 |
| `internal/mock/mock.go` | `turnstileMiddleware(mux)` wrap, body re-buffer via `io.ReadAll` + `NopCloser`, error envelope map, `normKey` exists-check | B2 |
| `internal/server/server.go` | `ReadHeaderTimeout: 0`, `SetReadDeadline(time.Now())` | B3 |
| `cmd/posh/main.go` | bare `http.ListenAndServe` (2 sites) | take smalt |
| `internal/dev/supervisor.go`, `supervisor_test.go` | `time.Sleep(35ms)` before SIGTERM, ignored Reload error | take smalt (no-sleep doctrine) |
| `internal/doctor/remediation.go`, `kube_healer.go`, `kube_healer_test.go` | sleep loops around `syscall.Kill(pid,0)` | take smalt after confirming smalt uses a bounded poll, not a sleep |
| `tests/chicago/cross_plane_court_test.go` | terraform LookPath loud skip, on-demand provider build | B4 |
| `KNOWN_DIVERGENCES.md` | KD-05, KD-08, KD-09 rows, "100% wire parity" sentence | B5 |
| `go.mod` | `go 1.26.0` | C |

B1. Diff the two `kv7.go` files. If the fork's `statusFor` is absent from smalt, check whether smalt
maps refusals through `api.NewRefusedEgress` or the contract codes file. If so drop the fork helper;
if not, upstream it as a typed refusal, with no new wire codes (refusal law).

B2. The fork wraps the mux in `turnstileMiddleware` and re-buffers the body. Receipt byte-law: the
turnstile must stamp the RAW payload before `Lower()`. Confirm smalt's `mock.go` still stamps raw
bytes (the body-limit change must not stamp post-limit or post-Lower bytes). Run
`internal/mock/body_limit_test.go` after the copy. Do not take the fork's `mock.go` over smalt's.

B3. `ReadHeaderTimeout: 0` disables the Slowloris guard. Treat as a fork regression; take smalt
unless smalt's value is also 0 (then register a KD row).

B4. Athena-only test content: keep the fork's terraform preflight and on-demand provider build
in the Athena overlay, because the path `adapters/terraform-provider-smalt` exists only in
the Athena tree. Upstreaming it to smalt needs the same loud skip when the adapter dir is absent.

B5. `KNOWN_DIVERGENCES.md` (`posh/`): merge, never overwrite. Keep smalt rows; carry KD-05, KD-08, KD-09
from the fork only if the ids are free in smalt's provider register (DRAFT rows never reserve
ids, first minted wins). Drop the "100% wire parity" sentence unless a court backs it.

## C. Go toolchain

smalt 1.23.4 vs fork 1.26.0. Smalt's `.tool-versions` pins the Elixir/Erlang side only. Decide
once: raise smalt `posh/go.mod` to 1.26.0 (requires the CI and local Go to be at least 1.26.0)
or pin the fork down to 1.23.4. Recommended: raise smalt to match the fork, since the Athena
build already compiles on 1.26.0. Check that `go.sum` and the vendored BLAKE3 pin still resolve
(`BLAKE3_PIN.md`).

## D. Athena-only tests to preserve

- `internal/armclient/client_test.go` is fork-only; `internal/armclient/client.go` exists in
  both. Upstream the test to smalt (it is a plain client test) after it passes there.
- Terraform cross-plane court layer 1 (B4) stays in the Athena overlay.

## E. Exclusions (do not sync)

- `scripts/__pycache__/coverage.cpython-314.pyc`, `tmp/posh/tfrc`: scratch, should not be tracked.
- `internal/dev/supervisor_test.go.append`: stray append file; fold into `supervisor_test.go` or delete.
- `posh/var/andon.jsonl` (nested `posh/posh/var`), `var/andon.jsonl`, `var/dx-events.jsonl`: runtime
  ledgers, gitignore them.

## F. Order of operations

1. Settle C (toolchain).
2. Copy section A files into the fork, excluding `mock.go` and `kv7.go`.
3. Resolve B1 and B2, then copy those two.
4. Copy the remaining B "take smalt" files: `main.go`, `server.go`, `supervisor*.go`, doctor files.
5. Merge B5 and apply B4 as an Athena overlay.
6. Upstream D (`armclient/client_test.go`) to smalt.
7. Gate, run by the coordinator: `go vet ./...` and `go test ./...` in both trees, and the
   kv7 wire court plus the tc-vault-003 receipt-fence harness (core receipt fence, never skipped or tagged dialect).

Import-cycle law holds on copy: the `api` package must not import the `egress` package; grep both
trees after step 2.

## UNVERIFIED

- No Go build or test ran in either tree.
- Whether smalt's doctor files poll or sleep (B-table row 5) was not read, only the diff counts.
- The smalt `mock.go` raw-stamp ordering (B2) was not re-read.
- KD id availability (B5) was not checked against the provider register.
- Fork `go.sum` equivalence not compared.

## See Also

`GAP_CLOSURE_PLAN.md` in this directory, `posh/KNOWN_DIVERGENCES.md`.
