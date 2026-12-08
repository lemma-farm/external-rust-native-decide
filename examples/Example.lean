import RustModels

external_rust_via_aeneas isSingleByte from_rust byte_check::is_single_byte
external_rust_via_aeneas reverseBytes from_rust byte_reverse::reverse returning bytes

example : isSingleByte ⟨#[42]⟩ = true := by native_decide
example : isSingleByte ByteArray.empty = false := by native_decide
example : reverseBytes ⟨#[1, 2, 3]⟩ = ⟨#[3, 2, 1]⟩ := by native_decide
