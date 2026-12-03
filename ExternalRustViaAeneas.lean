import Lean

open Lean

namespace ExternalRustViaAeneas

initialize
  -- The runtime module itself is elaborated before its companion library is built.
  let some runtime ← (some <$> Lean.findOLean `ExternalRustViaAeneas) <|> pure none
    | pure ()
  let runtime ← IO.FS.realPath runtime
  let some directory := runtime.parent
    | throw <| IO.userError "Cannot locate the ExternalRustViaAeneas runtime directory"
  let library ← IO.FS.realPath (directory / "ffi.so")
  unless library.parent == some directory do
    throw <| IO.userError "ExternalRustViaAeneas expects ffi.so beside its compiled module"
  Lean.loadDynlib library
  -- Plain Lean imports run without Lake's plugin arguments.
  let stem := mkModuleInitializationStem `ExternalRustViaAeneas (some "externalRustViaAeneas")
  let modulePlugin := directory / (stem ++ ".so")
  if ← modulePlugin.pathExists then
    Lean.loadDynlib modulePlugin
  else if let some libDir := directory.parent then
    let native := libDir / s!"lib{stem}.so"
    if ← native.pathExists then
      Lean.loadDynlib native

/-- A trusted pairing of an extracted Lean model with the corresponding Wasm artifact.
Generate this record as part of building both artifacts from the same Rust source. -/
structure Registration (α : Type) where
  model : ByteArray → α
  wasm : String
  digest : String

/-- Adapt a build registration to a Lean specification through explicit wire codecs.
The specification is an index, so it may be noncomputable. -/
structure TypedRegistration (α : Type u) (ω : Type) {β : Type v} (spec : α → β) where
  wire : Registration ω
  encode : α → ByteArray
  decode : ω → β
  agrees : ∀ input, decode (wire.model (encode input)) = spec input

def TypedRegistration.spec {α : Type u} {ω : Type} {β : Type v} {spec : α → β}
    (_ : TypedRegistration α ω spec) : α → β := spec

/-- Used by the generated native implementation. A protocol or execution failure terminates
evaluation. In Boolean mode the validated result consists of exactly one Boolean byte. -/
@[extern "lean_external_rust_via_aeneas"]
opaque run (wasm digest : @& String) (input : @& ByteArray) (bytesMode : Bool) : ByteArray

private def runBool (reg : Registration Bool) (input : ByteArray) : Bool :=
  (run reg.wasm reg.digest input false)[0]! == 1

private def runBytes (reg : Registration ByteArray) (input : ByteArray) : ByteArray :=
  run reg.wasm reg.digest input true

declare_syntax_cat externalRustResultMode
syntax "returning " &"bytes" : externalRustResultMode

/-- Declare a logical checker with a native implementation from a build registration.
The optional `returning bytes` clause selects a byte-array result in place of a Boolean. -/
syntax (name := externalRustViaAeneas) (docComment)?
  "external_rust_via_aeneas " ident " := " ident (externalRustResultMode)? : command

/-- Declare a typed function with a proved codec adapter. The optional `returning bytes`
clause selects a byte-array wire result in place of a Boolean wire result. -/
syntax (name := externalRustViaAeneasTyped) (docComment)?
  "external_rust_via_aeneas " ident " := " ident ppSpace &"typed" (externalRustResultMode)? : command

macro_rules
  | `($[$doc:docComment]? external_rust_via_aeneas $name := $registration typed $[$mode]?) => do
    let invoke ← if mode.isSome then `(runBytes) else `(runBool)
    withFreshMacroScope do
      `(private def impl input :=
          TypedRegistration.decode $registration
            ($invoke (TypedRegistration.wire $registration)
              (TypedRegistration.encode $registration input))
        $[$doc:docComment]?
        @[implemented_by impl] def $name := TypedRegistration.spec $registration)
  | `($[$doc:docComment]? external_rust_via_aeneas $name := $registration $[$mode]?) => do
    let invoke ← if mode.isSome then `(runBytes) else `(runBool)
    withFreshMacroScope do
      `(private def impl := $invoke $registration
        $[$doc:docComment]?
        @[implemented_by impl] def $name := Registration.model $registration)

/-- Use the registration exported by the Lake-built Rust crate and entry point. -/
syntax (name := externalRustFromRust) (docComment)?
  "external_rust_via_aeneas " ident " from_rust " ident ("::" ident)+
  (externalRustResultMode)? : command

macro_rules
  | `($[$doc:docComment]? external_rust_via_aeneas $name from_rust $crate $[::$entries]* $[$mode]?) => do
    let entry := entries.foldl (fun name item => name ++ item.getId)
      crate.getId
    let registration := mkIdentFrom crate (`_root_ ++ entry ++ `registration)
    `($[$doc:docComment]? external_rust_via_aeneas $name := $registration $[$mode]?)

end ExternalRustViaAeneas
