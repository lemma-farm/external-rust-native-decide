import Lean

def main (args : List String) : IO UInt32 := do
  let dir ← IO.appDir
  let tool := dir / "external-rust-build" / "build.cjs"
  (← IO.Process.spawn { cmd := "node", args := #[tool.toString] ++ args.toArray }).wait
