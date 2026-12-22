/-!
  AoqWire.Profile — Wire compliance profiles `0x0014` (`cnsa2Nss`) and `0x0015` (`euNatoHybrid`).

  NOTE (0x0015 aligned on legacy-hash prohibition; PQC-set disjointness intentional):
  - Both here (`euNatoHybrid`) and in `chatman-lean-core/tks/lean/Tks/Profile.lean`
    (`dualHybrid`, line 79), `0x0015` forbids the legacy hash (`allowed .euNatoHybrid .blake3 = false`,
    `theorem blake3_always_forbidden`).
  - `euNatoHybrid` intentionally stays strictly disjoint from `cnsa2Nss` (`0x0014`)
    via `theorem profiles_disjoint` (permitting only `.mlDsa65`, `.mlKem768`, `.slhDsa`),
    whereas `Tks.Profile.dualHybrid` permits the union of `cnsa2Nss` and hybrid PQC algs.
  No `cnsa2Nss` arm or `Audit.lean:68` pin is altered.
-/

namespace AoqWire.Profile

inductive Profile where
  | cnsa2Nss      -- 0x0014
  | euNatoHybrid  -- 0x0015
  deriving DecidableEq, Repr, BEq

def wireId : Profile → UInt16
  | .cnsa2Nss     => 0x0014
  | .euNatoHybrid => 0x0015

inductive Alg where
  | sha512
  | hkdfSha512
  | aes256Gcm
  | aes256Gmac
  | mlKem1024
  | mlDsa87
  | lmsVerifyOnly
  | blake3
  | mlDsa65
  | mlKem768
  | slhDsa
  deriving DecidableEq, Repr, BEq

def allowed : Profile → Alg → Bool
  | .cnsa2Nss, .sha512        => true
  | .cnsa2Nss, .hkdfSha512    => true
  | .cnsa2Nss, .aes256Gcm     => true
  | .cnsa2Nss, .aes256Gmac    => true
  | .cnsa2Nss, .mlKem1024     => true
  | .cnsa2Nss, .mlDsa87       => true
  | .cnsa2Nss, .lmsVerifyOnly => true
  | .cnsa2Nss, _              => false
  | .euNatoHybrid, .blake3    => false
  | .euNatoHybrid, .mlDsa65   => true
  | .euNatoHybrid, .mlKem768  => true
  | .euNatoHybrid, .slhDsa    => true
  | .euNatoHybrid, _          => false

theorem cnsa2_ne_euNato : wireId .cnsa2Nss ≠ wireId .euNatoHybrid := by decide
theorem cnsa2_forbids_blake3   : allowed .cnsa2Nss .blake3 = false := by decide
theorem cnsa2_forbids_mlDsa65  : allowed .cnsa2Nss .mlDsa65 = false := by decide
theorem cnsa2_forbids_mlKem768 : allowed .cnsa2Nss .mlKem768 = false := by decide
theorem cnsa2_forbids_slhDsa   : allowed .cnsa2Nss .slhDsa = false := by decide

theorem profiles_disjoint (a : Alg) :
    ¬ (allowed .cnsa2Nss a = true ∧ allowed .euNatoHybrid a = true) := by
  cases a <;> simp [allowed]

theorem euNato_forbids_blake3 : allowed .euNatoHybrid .blake3 = false := by decide

theorem blake3_always_forbidden (p : Profile) : allowed p .blake3 = false := by
  cases p <;> rfl

end AoqWire.Profile
