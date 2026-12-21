namespace AoqWire.CalVer

def expectedMagic : UInt32 := 0x414F5100 -- b"AOQ\0"
def expectedCalver : UInt32 := 0x26122100 -- BCD 26.12.21.00
def legacyMagic1QOA : UInt32 := 0x31514F41
def legacyMagicAOQ1 : UInt32 := 0x414F5131

inductive Error where
  | badMagic
  | legacyMagic1QOA
  | legacyMagicAOQ1
  | legacyOrdinal
  | badCalver
  deriving DecidableEq, Repr

def validateMagic (m : UInt32) : Except Error Unit :=
  if m == expectedMagic then .ok ()
  else if m == legacyMagic1QOA then .error .legacyMagic1QOA
  else if m == legacyMagicAOQ1 then .error .legacyMagicAOQ1
  else .error .badMagic

def validateCalver (v : UInt32) : Except Error Unit :=
  if v == expectedCalver then .ok ()
  else if v < 0x01000000 then .error .legacyOrdinal
  else .error .badCalver

theorem accept_expected_magic  : validateMagic expectedMagic = .ok () := rfl
theorem reject_1QOA            : validateMagic legacyMagic1QOA = .error .legacyMagic1QOA := rfl
theorem reject_AOQ1            : validateMagic legacyMagicAOQ1 = .error .legacyMagicAOQ1 := rfl
theorem accept_expected_calver : validateCalver expectedCalver = .ok () := rfl
theorem reject_legacy_v3       : validateCalver 3 = .error .legacyOrdinal := rfl
theorem reject_legacy_v4       : validateCalver 4 = .error .legacyOrdinal := rfl

end AoqWire.CalVer
