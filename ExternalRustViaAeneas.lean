module
public import Lean
public meta import Lean

@[expose] public section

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

/-- Used by the generated native implementation. The FFI terminates evaluation on any execution or
protocol failure. In Boolean mode it validates the child's exit status and requires exactly
one byte equal to 0 or 1 before returning to Lean. -/
@[extern "lean_external_rust_via_aeneas"]
opaque run (wasm digest : @& String) (input : @& ByteArray) (bytesMode : Bool) : ByteArray

def runBool (reg : Registration Bool) (input : ByteArray) : Bool :=
  (run reg.wasm reg.digest input false)[0]! == 1

def runBytes (reg : Registration ByteArray) (input : ByteArray) : ByteArray :=
  run reg.wasm reg.digest input true

declare_syntax_cat externalRustResultMode
syntax "returning " &"bytes" : externalRustResultMode

/-- Bind a generated registration, or a proved codec adapter with `typed`.
The default wire result is a Boolean. Use `returning bytes` for a Rust byte vector. -/
syntax (name := externalRustViaAeneas) (docComment)?
  "external_rust_via_aeneas " ident " := " ident (ppSpace &"typed")? (externalRustResultMode)? : command

macro_rules
  | `($[$doc:docComment]? external_rust_via_aeneas $name := $reg $[typed%$typed]? $[$mode]?) => do
    let invoke ← if mode.isSome then `(runBytes) else `(runBool)
    let (model, impl) ← if typed.isSome then do
      let model ← `(TypedRegistration.spec $reg)
      let impl ← `(fun input => TypedRegistration.decode $reg
        ($invoke (TypedRegistration.wire $reg) (TypedRegistration.encode $reg input)))
      pure (model, impl)
    else
      pure (← `(Registration.model $reg), ← `($invoke $reg))
    `(private def impl := $impl
      $[$doc:docComment]?
      @[implemented_by impl] def $name := $model)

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
