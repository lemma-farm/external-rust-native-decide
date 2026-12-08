import RustModels.accept_fixture.Registration
import RustModels.reverse_fixture.Registration

external_rust_via_aeneas accepts from_rust accept_fixture::accepts
external_rust_via_aeneas reverseBytes from_rust reverse_fixture::wire::reverse returning bytes

example : accepts = accept_fixture.registration.model := rfl
example : reverseBytes = reverse_fixture.wire.reverse.registration.model := rfl

private def reversedSizeSpec (byte : UInt8) : Nat := (reverseBytes ⟨#[byte]⟩).size

private def reversedSizeAdapter :
    ExternalRustViaAeneas.TypedRegistration UInt8 ByteArray reversedSizeSpec where
  wire := reverse_fixture.wire.reverse.registration
  encode byte := ⟨#[byte]⟩
  decode bytes := bytes.size
  agrees _ := rfl

/-- Size of the reversed one-byte input. -/
external_rust_via_aeneas reversedSize := reversedSizeAdapter typed returning bytes

example : reversedSize = reversedSizeSpec := rfl

theorem acceptsPalindrome : accepts ⟨#[1, 0, 1]⟩ = true := by native_decide
theorem rejectsMismatch : accepts ⟨#[1, 0, 2]⟩ = false := by native_decide
theorem reversesBytes : reverseBytes ⟨#[0, 127, 255]⟩ = ⟨#[255, 127, 0]⟩ := by native_decide
theorem reversesEmpty : reverseBytes ByteArray.empty = ByteArray.empty := by native_decide
theorem reversesTyped : reversedSize 42 = 1 := by native_decide

#print axioms acceptsPalindrome
#print axioms reversesBytes
#print axioms reversesTyped
