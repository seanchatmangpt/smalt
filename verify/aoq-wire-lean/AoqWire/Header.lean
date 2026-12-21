namespace AoqWire

abbrev BASE_HEADER_LEN : Nat := 64
abbrev PREFIX_LEN      : Nat := 192
abbrev AAD_LEN         : Nat := 176
abbrev MAX_PAYLOAD_LEN : Nat := 65536
abbrev MORSEL_SIZE     : Nat := 64

abbrev OFF_MAGIC       : Nat := 0x00
abbrev OFF_CALVER      : Nat := 0x04
abbrev OFF_LEASE_EPOCH : Nat := 0x08
abbrev OFF_FRAME_SEQ   : Nat := 0x10
abbrev OFF_PROFILE_ID  : Nat := 0x18
abbrev OFF_FLAGS       : Nat := 0x1A
abbrev OFF_PAYLOAD_LEN : Nat := 0x1C
abbrev OFF_GLEIF_ELF   : Nat := 0x20
abbrev OFF_AEAD_IV     : Nat := 0x24
abbrev OFF_PREFIX_TAG  : Nat := 0x30
abbrev OFF_SLAB_SHA512 : Nat := 0x40
abbrev OFF_LEASE_NONCE : Nat := 0x80
abbrev OFF_LABEL_BIND  : Nat := 0xA0

theorem prefix_eq_three_lines   : PREFIX_LEN = 3 * BASE_HEADER_LEN := by decide
theorem off_lease_epoch_aligned : OFF_LEASE_EPOCH % 8 = 0 := by decide
theorem off_frame_seq_aligned   : OFF_FRAME_SEQ % 8 = 0 := by decide
theorem off_profile_id_aligned  : OFF_PROFILE_ID % 2 = 0 := by decide
theorem off_flags_aligned       : OFF_FLAGS % 2 = 0 := by decide
theorem off_payload_len_aligned : OFF_PAYLOAD_LEN % 4 = 0 := by decide
theorem off_gleif_elf_aligned   : OFF_GLEIF_ELF % 4 = 0 := by decide
theorem aad_eq_prefix_minus_tag : AAD_LEN = PREFIX_LEN - 16 := by decide

def checkAlignment (payloadLen padLen : Nat) : Option Nat :=
  let total := payloadLen + padLen
  if payloadLen ≤ MAX_PAYLOAD_LEN && total % MORSEL_SIZE == 0 then
    some (total / MORSEL_SIZE)
  else
    none

theorem checkAlignment_sound (payloadLen padLen m : Nat)
    (h : checkAlignment payloadLen padLen = some m) :
    payloadLen ≤ MAX_PAYLOAD_LEN ∧ (payloadLen + padLen) % MORSEL_SIZE = 0 := by
  unfold checkAlignment at h
  dsimp only at h
  split at h
  · rename_i hc
    have ⟨hp, hm⟩ := Bool.and_eq_true _ _ |>.mp hc
    exact ⟨of_decide_eq_true hp, by simpa using hm⟩
  · cases h

end AoqWire
