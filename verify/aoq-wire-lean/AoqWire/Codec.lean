namespace AoqWire.Codec

def flagKnownMask : UInt16 := 0x000F

inductive WireError where
  | badFlags
  | payloadTooLarge
  deriving DecidableEq, Repr

def validateFlags (flags : UInt16) : Except WireError Unit :=
  if (flags &&& (~~~flagKnownMask)) == 0 then .ok ()
  else .error .badFlags

def validatePayloadLen (len : Nat) : Except WireError Unit :=
  if len ≤ 65536 then .ok ()
  else .error .payloadTooLarge

theorem accept_flag_0x0001 : validateFlags 0x0001 = .ok () := rfl
theorem reject_flag_0xFFF0 : validateFlags 0xFFF0 = .error .badFlags := rfl
theorem accept_len_65536   : validatePayloadLen 65536 = .ok () := rfl
theorem reject_len_65537   : validatePayloadLen 65537 = .error .payloadTooLarge := rfl

end AoqWire.Codec
