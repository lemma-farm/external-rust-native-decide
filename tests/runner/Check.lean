@[extern "lean_external_rust_via_aeneas"]
opaque run (wasm digest : @& String) (input : @& ByteArray) (bytesMode : Bool) : ByteArray

def main (args : List String) : IO Unit := do
  let [wasm, digest] := args | throw (IO.userError "Expected path and digest")
  unless run wasm digest "abc".toUTF8 false == ⟨#[1]⟩ &&
      run wasm digest "abd".toUTF8 false == ⟨#[0]⟩ do
    throw (IO.userError "Unexpected result")
