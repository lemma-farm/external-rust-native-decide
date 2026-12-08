# Rust functions in Lean

This small downstream package calls two Rust functions from Lean.
[`rust/byte_check.rs`](rust/byte_check.rs) checks whether a byte array has one
element, and [`rust/byte_reverse.rs`](rust/byte_reverse.rs) reverses a byte array.
[`rust-functions.json`](rust-functions.json) registers the two functions.
[`Example.lean`](Example.lean) names them and proves concrete results with
`native_decide`, which runs the generated WebAssembly.

From the repository root, after setting up the [required tools](../README.md#tools):

```sh
cd examples
lake build
```

Lake builds the Rust and Lean artifacts under `.lake/build/external-rust` and
checks the examples.

The [Matei Euler example](matei/) uses the production Rust checker on the
published Euler release cover.
