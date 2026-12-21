import AoqWire.Header
import AoqWire.Codec
import AoqWire.CalVer
import AoqWire.Profile
import AoqWire.Nonce
import AoqWire.Envelope
import AoqWire.Bounds

namespace AoqWire.Audit

def standardAxioms : List String :=
  ["propext", "Classical.choice", "Quot.sound"]

inductive AuditError where
  | fuelExhausted (remaining : Nat)
  | unknownConst (id : String)
  | forbiddenAxiom (id : String) (ax : String)
  deriving DecidableEq, Repr

structure ConstNode where
  id      : String
  isAxiom : Bool
  deps    : List String
  deriving DecidableEq, Repr

def collectAxiomsFuel
    (env : String → Option ConstNode) :
    Nat → List String → List String → List String → Except AuditError (List String)
  | 0, _ :: rest, _, _ => .error (.fuelExhausted (rest.length + 1))
  | _, [], _, acc => .ok acc
  | fuel + 1, id :: rest, visited, acc =>
    if id ∈ visited then
      collectAxiomsFuel env fuel rest visited acc
    else
      match env id with
      | none => .error (.unknownConst id)
      | some node =>
        if node.isAxiom then
          collectAxiomsFuel env fuel rest (id :: visited) (id :: acc)
        else
          collectAxiomsFuel env fuel (node.deps ++ rest) (id :: visited) acc

theorem collectAxiomsFuel_zero_nonempty
    (env : String → Option ConstNode) (id : String) (rest visited acc : List String) :
    collectAxiomsFuel env 0 (id :: rest) visited acc = .error (.fuelExhausted (rest.length + 1)) :=
  rfl

#print axioms AoqWire.prefix_eq_three_lines
#print axioms AoqWire.off_lease_epoch_aligned
#print axioms AoqWire.off_frame_seq_aligned
#print axioms AoqWire.CalVer.reject_1QOA
#print axioms AoqWire.CalVer.reject_AOQ1
#print axioms AoqWire.Profile.profiles_disjoint
#print axioms AoqWire.Nonce.coldRestart_strict_mono
#print axioms AoqWire.Envelope.pccfV2_eq_768
#print axioms AoqWire.Bounds.deferred_cold_flight_le_initcwnd10
#print axioms AoqWire.Bounds.ws4_payload_eq_16mib
#print axioms AoqWire.Bounds.ws4_header_overhead_eq
#print axioms AoqWire.Bounds.u64AddChecked_overflow_none
#print axioms AoqWire.Bounds.u64AddChecked_max_succ_none
#print axioms AoqWire.Bounds.u64AddChecked_sound
#print axioms AoqWire.Audit.collectAxiomsFuel_zero_nonempty

end AoqWire.Audit
