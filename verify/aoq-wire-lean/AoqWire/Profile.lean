/-!
  AoqWire.Profile — Wire compliance profiles `0x0014` (`cnsa2Nss`) and `0x0015` (`euNatoHybrid`).

  NOTE (verified cross-repo divergence on `0x0015`, unresolved):
  - Here, `allowed .euNatoHybrid .blake3` is `true` (together with `.mlDsa65`, `.mlKem768`, and
    `.slhDsa`, while `cnsa2Nss` algorithms return `false`), making `0x0014` and `0x0015` strictly
    disjoint (`theorem profiles_disjoint`).
  - In `chatman-lean-core/tks/lean/Tks/Profile.lean`, `0x0015` is named `dualHybrid`, sets
    `allowed .dualHybrid .BLAKE3 = false` (line 84), and proves `blake3_always_forbidden` across
    all profiles. It also permits `SHA512`, `MLKEM1024`, `MLDSA87`, `LMS`, and `XMSS` alongside
    `SLHDSA`, `MLDSA65`, and `MLKEM768` (so `0x0014` and `0x0015` are not disjoint there).
  No theorem or `allowed` match arm is altered by this documentation note.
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
  | .euNatoHybrid, .blake3    => true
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

end AoqWire.Profile
