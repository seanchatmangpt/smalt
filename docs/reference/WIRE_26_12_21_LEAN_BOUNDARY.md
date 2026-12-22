# `Smalt.Aoq.Wire261221` — Lean2Ex Extraction Boundary

- **Source (read-only):** `/Users/sac/smalt/lib/smalt/aoq/wire_26_12_21.ex` (235 lines)
- **Extractor authority:** `Lean2Ex.Extractor` (`/Users/sac/chatman-lean-core/lib/lean2ex/lib/lean2ex/extractor.ex`), `Lean2Ex.Refusals` (`/Users/sac/chatman-lean-core/lib/lean2ex/lib/lean2ex/refusals.ex`), `Mix.Tasks.Lean2ex.Extract` (`/Users/sac/chatman-lean-core/lib/lean2ex/lib/mix/tasks/lean2ex.extract.ex`)
- **Standing:** `PARTIAL_ALIVE` | `ga_eligible = false` | `crypto_mode = "SHA-512-CHAIN-PHASE0"` | reverse extractor: `PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT` (design boundary on paper; source file unmodified) | forward emitters: `LEAN_EMIT_PHASE0_NO_TRANS_VALIDATOR` | `DCAT = false` (public W3C ontologies only, zero private HTTP IRIs)

## 1. Why `mix lean2ex.extract` Refuses the Current Module

`Lean2Ex.Extractor.collect_defs/2` walks top-level forms inside `defmodule` sequentially and fails closed on the first disallowed form.

- **Lines 1–24 (`defmodule` + `@moduledoc`)** pass: `@moduledoc`, `@doc`, and `@spec` are in `@ignored_module_attributes`.
- **First trigger — line 26:** `@magic <<0x41, 0x4F, 0x51, 0x00>>` emits **`0xEB01 ERR_LEAN2EX_UNSUPPORTED_AST_NODE`** (`reason: :disallowed_module_form`, `"only pure def definitions are allowed inside defmodule"`).

Because extraction stops at line 26, the table below records every subsequent attribute or form that independently triggers a `lean2ex.extract` refusal if earlier lines are removed.

## 2. Line-by-Line Refusal Audit (Starting at Line 26)

| Lines | Form / Construct | Refusal Code | Extractor Reason & Site | Notes |
| --- | --- | --- | --- | --- |
| 26–35 | `@magic`, `@version`, `@header_bytes`, `@slot256_bytes`, `@max_payload`, `@profile_cnsa2_nss`, `@profile_eu_nato_hybrid`, `@flag_known_mask`, `@pccf_v2_bytes`, `@refusal_pccf_v2_mismatch` | `0xEB01` | `:disallowed_module_form` (`collect_defs/2`) | First trigger is line 26 (`@magic`). Only `:moduledoc`, `:doc`, and `:spec` are ignored. |
| 37–51 | `@type t :: %__MODULE__{...}` | `0xEB01` | `:disallowed_module_form` (`collect_defs/2`) | `:type` is not in `@ignored_module_attributes`. |
| 53–67 | `defstruct [...]` | `0xEB03` | `:forbidden_side_effect` (`collect_defs/2`) | `:defstruct` is in `@forbidden_calls` (maps to `0xEB03 ERR_LEAN2EX_SIDE_EFFECT_FORBIDDEN`, not `0xEB01`). |
| 69–73 | `def magic, do: @magic` / `def version, do: @version` | `0xEB01` | `:disallowed_expr` (`validate_expr/2`) | `@spec` (69, 72) is ignored. Attribute read `@magic` / `@version` is rejected. Even if inlined, bitstring literals `<<...>>` (`{:<<>>, _, _}`) trigger `0xEB01`. |
| 75–88 | `def header_bytes`, `def slot256_bytes`, `def pccf_v2_bytes`, `def refusal_code_pccf_v2_mismatch` | `0xEB01` | `:disallowed_expr` (`validate_expr/2`) | `@spec`/`@doc` (75, 78–81, 84, 87) are ignored. Attribute reads fail; inlined integer literals (`192`, `256`, `768`, `0xE607`) pass. |
| 91–98 | `def decode_hex(hex) when is_binary(hex)` | `0xEB01` | `:disallowed_remote_call` (`check_remote_allowlist/3`) | `@spec` (90) and guard `is_binary(hex)` pass. Line 92 `String.trim/1` and line 94 `Base.decode16/2` are rejected (only `Kernel` is in `@allowed_remote_calls`). |
| 101–103 | `def decode(bin) when is_binary(bin) and byte_size(bin) != @header_bytes` | `0xEB04` | `:disallowed_guard_expr` (`validate_guard/1`) | `@spec` (100), `is_binary/1`, `byte_size/1`, `and`, `!=` pass; `@header_bytes` fails guard validation (`0xEB04 ERR_LEAN2EX_INVALID_GUARD`). Body `{:error, :invalid_length}` is pure. |
| 105–119 | `def decode(<<magic::binary-size(4), ...>>)` | `0xEB01` | `:invalid_param` (`parse_params/2`) | Function parameters must be plain variable identifiers; binary destructuring is rejected. |
| 121–137 | `cond` checks in `decode/1` (`@magic`, `@version`, `@profile_cnsa2_nss`, `@profile_eu_nato_hybrid`, `Bitwise.band/2`, `Bitwise.bnot/1`, `@flag_known_mask`, `@max_payload`) | `0xEB01` | `:disallowed_expr` / `:disallowed_remote_call` (`validate_expr/2`, `check_remote_allowlist/3`) | All `@attr` reads trigger `0xEB01`. `Bitwise` is not in `@allowed_remote_calls` (line 130). |
| 136 | `not valid_gleif_elf?(tag)` | `0xEB01` | `:disallowed_call` (`validate_expr/2`) | `valid_gleif_elf?/1` is `defp` and therefore absent from `local_funs`. |
| 141–155 | `%__MODULE__{...}` struct literal in `decode/1` | `0xEB01` | `:disallowed_expr` (`validate_expr/2`) | Struct construction AST `{:%, _, _}` is not allowlisted; `__MODULE__` is also in `@forbidden_vars` (`0xEB03` if reached as a var). |
| 159–161 | `defp valid_gleif_elf?(<<a, b, c, d>>)` | `0xEB03` | `:forbidden_side_effect` (`collect_defs/2`) | `:defp` is in `@forbidden_calls` (`0xEB03`). Even as `def`, `<<a, b, c, d>>` triggers `0xEB01` (`:invalid_param`). |
| 163 | `defp gleif_char?(b), do: b in ?A..?Z or b in ?0..?9` | `0xEB03` | `:forbidden_side_effect` (`collect_defs/2`) | `:defp` triggers `0xEB03`. Even as `def`, `in` and `..` pass `Extractor` but are unmapped in `map_binop/1` and listed in `@unsupported_binops` (`lean2ex.extract.ex:45`), so `lower_expr/1` (lines 463–473, 573–574) fails closed with `0xEB01` (`{:unsupported_operator, op}`). |
| 166 | `def encode(%__MODULE__{} = h)` | `0xEB01` | `:invalid_param` (`parse_params/2`) | `@spec` (165) is ignored. Match pattern parameter with struct literal is rejected. |
| 168–184 | `cond` checks in `encode/1` (`h.magic`, `h.version`, `h.flags`, `h.kind`, `h.payload_len`, `h.tag`, `@attr`, `Bitwise.*`, `valid_gleif_elf?/1`) | `0xEB01` | `:disallowed_remote_call` / `:disallowed_expr` / `:disallowed_call` | Field-access dot syntax (`h.field`) is rejected as a dynamic remote call. `@attr` reads, `Bitwise` (line 177), and `defp` call (line 183) each trigger `0xEB01`. |
| 188–202 | `<<h.magic::binary-size(4), ...>>` in `encode/1` | `0xEB01` | `:disallowed_expr` (`validate_expr/2`) | Binary construction `{:<<>>, _, _}` and field-access dot expressions are rejected. |
| 211–221 | `def check_alignment(payload_len, pad_len)` | `0xEB01` | `:disallowed_expr` (`validate_expr/2`) | `@doc` (206–209), `@spec` (210), guard (`is_integer/1`, `>=`, `and`), `total = payload_len + pad_len` (214), and `rem(total, 64) == 0` pass. Only `@max_payload` (216) fails; inlining `65_536` makes this function extractable. |
| 228–234 | `def check_pccf_v2(bin) when is_binary(bin)` | `0xEB01` | `:disallowed_expr` (`validate_expr/2`) | `@doc` (223–226), `@spec` (227), guard `is_binary(bin)`, and `byte_size(bin)` pass. Only `@pccf_v2_bytes` (229) and `@refusal_pccf_v2_mismatch` (232) fail; inlining `768` and `0xE607` makes this function extractable. |

### Note on Refusal-Band Precision

Most triggers in `wire_26_12_21.ex` map to `0xEB01` (`ERR_LEAN2EX_UNSUPPORTED_AST_NODE`). Two exceptions come directly from `Lean2Ex.Extractor.refusal_reason/1`:

- **`0xEB03` (`ERR_LEAN2EX_SIDE_EFFECT_FORBIDDEN`):** `defstruct` (line 53) and `defp` (lines 159, 163) are listed in `@forbidden_calls`.
- **`0xEB04` (`ERR_LEAN2EX_INVALID_GUARD`):** `@header_bytes` in the `when` guard of `decode/1` (line 101) triggers `:disallowed_guard_expr`.

## 3. Clean Paper Split: Pure Core vs. Thin Elixir Shell

### (a) Lean-Emitted Pure Core (`Smalt.Aoq.Wire261221Core` — extractable via `mix lean2ex.extract`)

Rules for this module:
- No module attributes other than `@moduledoc`, `@doc`, and `@spec`.
- No `defstruct`, `@type`, `defp`, `alias`/`import`/`use`, or `%__MODULE__{}`.
- No bitstring literals, binary pattern matching, binary construction, or field-access dot syntax (`h.field`).
- No remote calls outside `Kernel` allowlist (`String`, `Base`, and `Bitwise` stay in the shell).
- Plain variable identifiers as parameters; inline integer constants directly in expressions.
- Use explicit integer comparisons (`>=` / `<=`) instead of `in ?A..?Z` so `Mix.Tasks.Lean2ex.Extract.map_binop/1` lowers directly to Lean boolean operators.

Candidate pure core functions:

| Function | Signature (concept) | Extracted Body / Responsibility |
| --- | --- | --- |
| `header_bytes/0` | `() -> pos_integer()` | Returns `192`. |
| `slot256_bytes/0` | `() -> pos_integer()` | Returns `256`. |
| `max_payload_bytes/0` | `() -> pos_integer()` | Returns `65_536`. |
| `pccf_v2_bytes/0` | `() -> pos_integer()` | Returns `768`. |
| `refusal_code_pccf_v2_mismatch/0` | `() -> non_neg_integer()` | Returns `0xE607`. |
| `valid_profile?/1` | `(profile_id) -> boolean()` | `profile_id == 0x0014 or profile_id == 0x0015` (`0x0014` = `cnsa2-nss`, `0x0015` = `eu-nato-hybrid`). |
| `valid_flags?/1` | `(flags) -> boolean()` | `flags >= 0 and flags <= 0x000F` (equivalent to `Bitwise.band(flags, Bitwise.bnot(0x000F)) == 0` for `uint16` values parsed by the shell; avoids `Bitwise`). |
| `valid_payload_len?/1` | `(payload_len) -> boolean()` | `payload_len >= 0 and payload_len <= 65_536`. |
| `gleif_char?/1` | `(byte) -> boolean()` | `(byte >= 65 and byte <= 90) or (byte >= 48 and byte <= 57)` (public `def`, no `defp`, no `..`/`in`). |
| `valid_gleif_elf?/4` | `(a, b, c, d) -> boolean()` | `gleif_char?(a) and gleif_char?(b) and gleif_char?(c) and gleif_char?(d)`. |
| `validate_header_fields/9` | `(magic_ok, version_ok, profile_id, flags, payload_len, g0, g1, g2, g3) -> :ok \| {:error, atom()}` | Single shared `cond` returning `:invalid_magic`, `:invalid_version`, `:bad_profile`, `:unknown_flags`, `:payload_too_large`, `:bad_gleif_elf`, or `:ok` (eliminates duplicated `cond` between `decode/1` and `encode/1`). |
| `check_alignment/2` | `(payload_len, pad_len) -> :ok \| {:error, :bad_alignment}` | Guard `is_integer` and `>= 0`; checks `rem(payload_len + pad_len, 64) == 0 and payload_len <= 65_536` (inlining `65_536` removes `@max_payload`). |
| `check_pccf_v2_len/1` | `(byte_len) -> :ok \| {:error, {:refusal, 0xE607, :pccf_v2_length_mismatch}}` | `if byte_len == 768, do: :ok, else: {:error, {:refusal, 0xE607, :pccf_v2_length_mismatch}}`. |

### (b) Thin Elixir Binary / OTP Shell (`Smalt.Aoq.Wire261221`)

Retains all BEAM/binary-ergonomic responsibilities and delegates every decision to `Smalt.Aoq.Wire261221Core`:

- **Data shape & types:** `@type t`, `defstruct` (`magic`, `version`, `sequence`, `timestamp`, `flags`, `kind`, `payload_len`, `tag`, `nonce`, `session_id`, `sig_block`, `digest_a`, `digest_b`).
- **Binary constants:** `@magic <<0x41, 0x4F, 0x51, 0x00>>`, `@version <<0x26, 0x12, 0x21, 0x00>>`, plus `magic/0` and `version/0`.
- **Constant forwarding:** `header_bytes/0`, `slot256_bytes/0`, `pccf_v2_bytes/0`, `refusal_code_pccf_v2_mismatch/0` delegating to the pure core.
- **Hex parsing (`decode_hex/1`):** `String.trim/1` + `Base.decode16/2` + delegation to `decode/1`.
- **Binary framing (`decode/1`):**
  1. Check `byte_size(bin) != Core.header_bytes()` -> `{:error, :invalid_length}`.
  2. Pattern-match the 192-byte big-endian binary header, including `<<g0, g1, g2, g3>>` from `tag`.
  3. Call `Core.validate_header_fields(magic == @magic, version == @version, flags, kind, payload_len, g0, g1, g2, g3)`.
  4. On `:ok`, construct and return `{:ok, %__MODULE__{...}}`.
- **Binary packing (`encode/1`):**
  1. Match `%__MODULE__{} = h` and extract `<<g0, g1, g2, g3>> = h.tag`.
  2. Call `Core.validate_header_fields(h.magic == @magic, h.version == @version, h.flags, h.kind, h.payload_len, g0, g1, g2, g3)`.
  3. On `:ok`, pack and return `{:ok, <<...>>}` (192 bytes, big-endian).
- **Alignment check (`check_alignment/2`):** Delegates directly to `Core.check_alignment(payload_len, pad_len)`.
- **`PccfV2` framing (`check_pccf_v2/1`):** Accept `bin when is_binary(bin)` and delegate `Core.check_pccf_v2_len(byte_size(bin))`.

## 4. Boundary Notes & Follow-Up Verification

- **Single source of truth for validation:** Today `decode/1` (lines 120–137) and `encode/1` (lines 167–184) duplicate the same 6-branch `cond`. Moving it to `validate_header_fields/9` removes drift risk.
- **Type lowering caveat in `mix lean2ex.extract`:** `lower_functions/2` currently emits `:int` for parameter and return types. When wiring `Smalt.Aoq.Wire261221Core` into Lean 4 verification, verify the emitted Lean signatures and keep `PARTIAL_ALIVE`, `ga_eligible = false`, `PHASE1_SPEC_ONLY_NO_AUTO_EXTRACT` (reverse extractor), `LEAN_EMIT_PHASE0_NO_TRANS_VALIDATOR` (forward emitters), and `SHA-512-CHAIN-PHASE0` until separate Lean-side proofs and differential checks are run.
- **Digest & ontology ABI v2:** `Lean2Ex.BeamCheck.source_hash/1` and `Mix.Tasks.Lean2ex.Extract.sha512_digest/1` emit full 128-character lowercase hex digests with the `sha512:` prefix only (truncated 64-hex or legacy hash prefixes are rejected under `0xE820`). Provenance Turtle output uses public W3C ontologies only (`rdf:`, `rdfs:`, `xsd:`, `prov:`), `DCAT = false`, and zero private HTTP IRIs.
- **`0x0014` (`cnsa2-nss`) profile purity:** On the `0x0014` (`cnsa2-nss`) profile, the substrate allows `SHA-512`, `AES-256-GCM/GMAC`, `HKDF-SHA-512`, `ML-KEM-1024`, `ML-DSA-87`, and verify-only `LMS`/`XMSS` (`RFC 8554` / `SP 800-208`). Stateless `SLH-DSA` (`FIPS 205`), `ML-DSA-65`, `ML-KEM-768`, and banned legacy hashes are excluded (`0xE820`).
- **Non-interference with `0xE501`:** `check_pccf_v2_len/1` continues to emit `0xE607` (`:pccf_v2_length_mismatch`) only; `0xE501` (`UNGROUNDED_FACT`) is untouched.
- **Field naming reminder:** In `aoq_wire::AoqPrefix`, Elixir `flags` maps to `profile_id` (`0x18..0x1A`) and Elixir `kind` maps to `flags` (`0x1A..0x1C`). The shell preserves the existing Elixir struct field names for API stability.
