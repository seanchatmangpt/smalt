namespace AoqWire.Envelope

def pccfV2Len : Nat := 12 * 64
def aod2Len   : Nat := 75 * 64

theorem pccfV2_eq_768  : pccfV2Len = 768 := by decide
theorem pccfV2_split   : pccfV2Len = 256 + 512 ∧ pccfV2Len = 704 + 64 := by decide
theorem aod2_eq_4800   : aod2Len = 4800 := by decide

inductive SigScheme where
  | lmsVerifyOnly -- 0x02 verify-only; no sign API
  deriving DecidableEq, Repr

def SigScheme.ofByte : UInt8 → Option SigScheme
  | 0x02 => some .lmsVerifyOnly
  | _    => none

theorem scheme_0x02_only : SigScheme.ofByte 0x02 = some .lmsVerifyOnly := by decide
theorem scheme_0x01_none : SigScheme.ofByte 0x01 = none := by decide

end AoqWire.Envelope
