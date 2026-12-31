module
public import Aeneas

@[expose] public section

namespace ExternalRustViaAeneas.Codec

open Aeneas.Std

/-- View the Lean input buffer as an Aeneas slice when its length fits Rust's `usize`. -/
def slice? (input : ByteArray) : Option (Slice U8) :=
  let bytes := input.data.toList.map (fun b => (⟨b.toBitVec⟩ : U8))
  if h : bytes.length ≤ Usize.max then some (Slice.from bytes h) else none

/-- Copy the model's Rust byte vector to a Lean byte buffer. -/
def bytesOfVec (v : alloc.vec.Vec U8) : ByteArray :=
  ⟨(v.val.map fun b => UInt8.ofBitVec b.bv).toArray⟩

/-- Turn an extracted slice function into a total logical model. The fallback covers sizes
outside the Rust domain and unsuccessful model executions. The sandbox separately rejects
execution failures without returning a value. -/
def lift (f : Slice U8 → Result α) (decode : α → β) (fallback : β)
    (input : ByteArray) : β :=
  match slice? input with
  | none => fallback
  | some bytes =>
    match (f bytes).match with
    | .ok value => decode value
    | _ => fallback

theorem lift_ok {f : Slice U8 → Result α} {decode : α → β} {fallback : β}
    {input : ByteArray} {slice : Slice U8} {value : α}
    (hs : slice? input = some slice) (hf : f slice = .ok value) :
    lift f decode fallback input = decode value := by
  simp [lift, hs, hf]

/-- Encoding preserves every byte in order. -/
theorem slice?_roundTrip {input : ByteArray} {slice : Slice U8}
    (h : slice? input = some slice) :
    slice.val.map (fun b => UInt8.ofBitVec b.bv) = input.data.toList := by
  simp only [slice?] at h
  split at h
  · cases h
    simp [List.map_map, Function.comp_def]
  · contradiction

end ExternalRustViaAeneas.Codec
