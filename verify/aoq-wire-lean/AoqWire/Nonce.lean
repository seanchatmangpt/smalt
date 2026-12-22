import ChatmanCore.Watermark

namespace AoqWire.Nonce

def errReplay : UInt16 := 0xE104

structure Nonce where
  leaseEpoch : Nat
  frameSeq   : Nat
  deriving DecidableEq, Repr

/-- Convert an `AoqWire.Nonce` into the canonical `ChatmanCore.Watermark`. -/
def Nonce.toCore (n : Nonce) : ChatmanCore.Watermark :=
  { epoch := n.leaseEpoch, seq := n.frameSeq }

/-- Convert a canonical `ChatmanCore.Watermark` back into an `AoqWire.Nonce`. -/
def Nonce.ofCore (w : ChatmanCore.Watermark) : Nonce :=
  { leaseEpoch := w.epoch, frameSeq := w.seq }

def lt (a b : Nonce) : Bool :=
  decide (ChatmanCore.Watermark.lt a.toCore b.toCore)

structure Watermark where
  last : Nonce
  deriving DecidableEq, Repr

inductive Refusal where
  | replay (code : UInt16) (seen attempted : Nonce)
  deriving DecidableEq, Repr

def admit (w : Watermark) (next : Nonce) : Except Refusal Watermark :=
  match ChatmanCore.Watermark.admit w.last.toCore next.toCore with
  | some c => .ok { last := Nonce.ofCore c }
  | none   => .error (.replay errReplay w.last next)

def coldRestart (w : Watermark) : Watermark :=
  { last := Nonce.ofCore (ChatmanCore.Watermark.coldRestart w.last.toCore) }

theorem coldRestart_strict_mono (w : Watermark) :
    lt w.last (coldRestart w).last = true := by
  unfold lt coldRestart
  exact decide_eq_true (ChatmanCore.Watermark.coldRestart_strict_mono w.last.toCore)

theorem admit_replay_refuses (w : Watermark) (n : Nonce) (h : lt w.last n = false) :
    admit w n = .error (.replay errReplay w.last n) := by
  have hnot : ¬ ChatmanCore.Watermark.lt w.last.toCore n.toCore := by
    simpa [lt] using h
  simp [admit, ChatmanCore.Watermark.admit, hnot]

end AoqWire.Nonce
