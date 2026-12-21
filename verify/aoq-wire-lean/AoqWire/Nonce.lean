namespace AoqWire.Nonce

def errReplay : UInt16 := 0xE104

structure Nonce where
  leaseEpoch : Nat
  frameSeq   : Nat
  deriving DecidableEq, Repr

def lt (a b : Nonce) : Bool :=
  (a.leaseEpoch < b.leaseEpoch) ||
    (a.leaseEpoch == b.leaseEpoch && a.frameSeq < b.frameSeq)

structure Watermark where
  last : Nonce
  deriving DecidableEq, Repr

inductive Refusal where
  | replay (code : UInt16) (seen attempted : Nonce)
  deriving DecidableEq, Repr

def admit (w : Watermark) (next : Nonce) : Except Refusal Watermark :=
  if lt w.last next then .ok { last := next }
  else .error (.replay errReplay w.last next)

def coldRestart (w : Watermark) : Watermark :=
  { last := { leaseEpoch := w.last.leaseEpoch + 1, frameSeq := 0 } }

theorem coldRestart_strict_mono (w : Watermark) :
    lt w.last (coldRestart w).last = true := by
  simp [lt, coldRestart]

theorem admit_replay_refuses (w : Watermark) (n : Nonce) (h : lt w.last n = false) :
    admit w n = .error (.replay errReplay w.last n) := by
  simp [admit, h]

end AoqWire.Nonce
