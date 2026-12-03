import Lake

open Lake DSL

package downstream

require externalRustViaAeneas from "../.."
private def aeneasLean := get_config? aeneasLean

run_cmd
  if let some path := aeneasLean then
    let aeneas := Lean.mkIdent `aeneas
    let path := Lean.Syntax.mkStrLit path
    Lean.Elab.Command.elabCommand (← `(require $aeneas:ident from $path:str))

lean_lib RustModels where
  srcDir := ".lake/build/external-rust"
  needs := #[`@:externalRustRegistrations]

@[default_target]
lean_lib Smoke where
  needs := #[`@:externalRustRegistrations]
