import ChatmanCore.Bounds

namespace AoqWire.Bounds

/-- Deferred cold-flight byte count under `initcwnd=10`. -/
def deferredColdFlightBytes : Nat := 10547

/-- `initcwnd=10` initial congestion window budget (10 × 1460 MSS). -/
def initcwnd10Bytes : Nat := 14600

theorem deferred_cold_flight_le_initcwnd10 :
    deferredColdFlightBytes ≤ initcwnd10Bytes := by
  decide

/-- W-S4 16 MiB framing chunk count. -/
def ws4ChunkCount : Nat := 256

/-- W-S4 chunk payload size (64 KiB). -/
def ws4ChunkSize : Nat := 65536

/-- W-S4 total frame count including terminal frame. -/
def ws4FrameCount : Nat := 257

/-- W-S4 per-frame header overhead in bytes. -/
def ws4HeaderBytes : Nat := 192

theorem ws4_payload_eq_16mib :
    ws4ChunkCount * ws4ChunkSize = 16777216 :=
  rfl

theorem ws4_header_overhead_eq :
    ws4FrameCount * ws4HeaderBytes = 49344 :=
  rfl

/-- Maximum value of an unsigned 64-bit integer (`2^64 - 1`), reused from `ChatmanCore.Bounds`. -/
abbrev u64Max : Nat := ChatmanCore.Bounds.u64Max

theorem u64Max_eq_pow_sub_one : u64Max = 2 ^ 64 - 1 :=
  ChatmanCore.Bounds.u64Max_eq_pow_sub_one

/-- Overflow-checked `u64` addition, reused from `ChatmanCore.Bounds`. -/
abbrev u64AddChecked (a b : Nat) : Option Nat :=
  ChatmanCore.Bounds.u64AddChecked a b

theorem u64AddChecked_overflow_none {a b : Nat} (h : u64Max < a + b) :
    u64AddChecked a b = none :=
  ChatmanCore.Bounds.u64AddChecked_overflow_none a b h

theorem u64AddChecked_max_succ_none :
    u64AddChecked u64Max 1 = none := by
  decide

theorem u64AddChecked_sound {a b c : Nat} (h : u64AddChecked a b = some c) :
    c = a + b ∧ c ≤ u64Max :=
  ChatmanCore.Bounds.u64AddChecked_sound a b c h

end AoqWire.Bounds
