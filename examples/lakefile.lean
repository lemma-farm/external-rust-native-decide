import Lake
open Lake DSL

package examples

require externalRustViaAeneas from ".."

lean_lib RustModels where
  srcDir := ".lake/build/external-rust"
  needs := #[`@:externalRustRegistrations]

@[default_target]
lean_lib Example where
  needs := #[`@:externalRustRegistrations]
