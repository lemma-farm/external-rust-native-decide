import Lake
open Lake DSL

package largeInput

require externalRustViaAeneas from "../.." with
  NameMap.empty.insert `resourceProfile "large"

lean_lib RustModels where
  srcDir := ".lake/build/external-rust"
  needs := #[`@:externalRustRegistrations]

input_file left where
  path := "left.bin"
  text := false

input_file right where
  path := "right.bin"
  text := false

lean_lib LeftData where
  needs := #[`@/left]

lean_lib RightData where
  needs := #[`@/right]

@[default_target]
lean_lib Joined where
  roots := #[`Checker, `Leaf, `Joined]
  needs := #[`@:externalRustRegistrations]
