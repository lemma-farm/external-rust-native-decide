module

public meta import Lean

open Lean

namespace ExternalRustViaAeneas

/-- In the binary encoding, each character represents one byte. -/
public def bytesOfLatin1 (s : String) : ByteArray :=
  s.foldl (fun bs c => bs.push c.toUInt8) (ByteArray.emptyWithCapacity s.length)

-- Check the buffer we will quote. Never reopen the path to compute its digest.
private meta def checkDigest (bytes : ByteArray) (digest : String) : IO Unit := do
  let child ← do
    let (stdin, child) ← (← IO.Process.spawn {
      cmd := "sha256sum", stdin := .piped, stdout := .piped }).takeStdin
    stdin.write bytes
    stdin.flush
    pure child
  let result ← child.stdout.readToEnd
  unless (← child.wait) == 0 && result == digest ++ "  -\n" do
    throw <| IO.userError "input SHA-256 mismatch or sha256sum failed"

public section

/-- Snapshot a file relative to the source as an ordinary Lean byte array.
The SHA-256 pin is checked at elaboration and is absent from the logical term. -/
elab "include_bytes " file:str &" sha256 " digest:str : term => do
  if file.getString.contains '\x00' then
    throwError "input path contains NUL"
  let dir := (System.FilePath.mk (← getFileName)).parent.getD "."
  let path := dir / file.getString
  let info ← path.symlinkMetadata
  unless info.type == .file && info.byteSize ≤ 512 * 1024 * 1024 do
    throwError "expected a regular input file of at most 512 MiB"
  let handle ← IO.FS.Handle.mk path .read
  let bytes ← handle.read (info.byteSize.toUSize + 1)
  unless bytes.size == info.byteSize.toNat do
    throwError "input size changed during read"
  checkDigest bytes digest.getString
  if let some s := String.fromUTF8? bytes then
    return mkApp (mkConst ``String.toUTF8) (mkStrLit s)
  let s := bytes.foldl (fun s b => s.push (Char.ofUInt8 b)) ""
  return mkApp (mkConst ``bytesOfLatin1) (mkStrLit s)

end
end ExternalRustViaAeneas
