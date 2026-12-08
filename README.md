# External Rust via Aeneas

A Lean definition can use the Aeneas model of a Rust function for kernel reduction and run the paired WebAssembly artifact during native evaluation. Lake builds both artifacts from one staged Rust crate and records their SHA-256 digests.

The [examples package](examples/) shows the complete setup for a Boolean check and a byte-array transformation.

## Set up the Lake dependency

Use Lean 4.35.0 and add the package to your `lakefile.lean`. The library's pinned Aeneas Lean backend can also be supplied as a direct workspace dependency named `aeneas`.

```lean
import Lake
open Lake DSL

package example

require externalRustViaAeneas from "../ExternalRustViaAeneas"

lean_lib RustModels where
  srcDir := ".lake/build/external-rust"
  needs := #[`@:externalRustRegistrations]

@[default_target]
lean_lib Example where
  needs := #[`@:externalRustRegistrations]
```

Add `rust-functions.json` next to your Lake file. Build the client with `lake build`.

```json
[
  {
    "crate": "byte_example",
    "cargo": "rust/Cargo.toml",
    "entry": "check::accepts",
    "returns": "bool",
    "features": []
  }
]
```

The facet accepts one entry per distinct crate ID. Public entries take `&[u8]` and return `bool` or `Vec<u8>`. Use `"returns": "bytes"` for `Vec<u8>`. The Cargo library name must match `crate`, with hyphens in the package name mapped to underscores when `[lib].name` is absent. The manifest must specify edition 2021 or 2024. The builder resolves declared local features and includes `default` unless the plan sets `"defaultFeatures": false`. Supported manifests describe a self-contained library with optional `[lib].path`. Cargo dependencies, build scripts, procedural macros, and workspaces are outside this input format.

For a crate without a manifest, replace `cargo` with `"root": "rust/lib.rs"` and add `"sourceTree": "rust"` if the crate uses multiple files. Direct builds use edition 2021 and treat `features` as explicit cfg flags. The build stages only Rust sources, skipping hidden and `target` directories.

```lean
import RustModels.byte_example.Registration

external_rust_via_aeneas accepts from_rust byte_example::check::accepts
-- Append `returning bytes` for a Vec<u8> result.

example : accepts = byte_example.check.accepts.registration.model := rfl
example : accepts ⟨#[1, 0, 1]⟩ = true := by native_decide
```

Use `import RustModels` for all registrations in the plan. For Lean inputs and outputs other than the wire types, define `ExternalRustViaAeneas.TypedRegistration` with a codec and an agreement proof, then use `external_rust_via_aeneas name := adapter typed`, appending `returning bytes` if required.

## Tools

Use 64-bit Linux with Landlock and seccomp, libseccomp, a C compiler, and Node with memory64 support and matching headers. Node 24.20 is used by the downstream check. If the headers are outside the Node installation prefix, set `NODE_INCLUDE_DIR`. The pinned Rust nightly is `nightly-2026-09-17` with a source-built `wasm64-unknown-unknown` standard library. Set these paths before running Lake.

- `RUST_TOOLCHAIN_DIR` is the Rust sysroot containing `bin/rustc`.
- `RUST_WASM_SYSROOT` optionally selects a separate sysroot with the matching wasm64 libraries.
- `CHARON` is the Charon executable at revision `a58d159210b3a36fedeaba4437bda896a8b12f0d`, with `charon-driver` beside it.
- `AENEAS` is the Aeneas executable at revision `c2d234386474622b6aeda5add0e95ff995f49210`.

## Trust boundary

The same Charon invocation emits the LLBC and Wasm artifact. The native runner checks the Wasm digest before executing the buffer in a fresh sandboxed process. The guest has an empty import table and bounded resources. A trap, timeout, invalid result, or digest mismatch terminates native evaluation.

The generated registration supplies the trusted pairing between the Lean model and the Wasm artifact. Proofs using `native_decide` rely on Lean's native evaluation axiom and the correctness of Aeneas, the compilers, the codec, and the Wasm execution stack.

## Native files

| File | Role |
| --- | --- |
| `native/build.cjs` | Stages Rust sources, checks toolchain versions, runs extraction and compilation, and writes the artifacts and their registration. |
| `native/abi.rs` | Provides the guest ABI template for passing input bytes to Wasm and returning the result. The builder adds it to the staged crate. |
| `native/compiler-sandbox.c` | Applies Landlock, seccomp, and execution limits to Rust preflight, Charon, and Aeneas. |
| `native/build_runner.sh` | Builds the launcher and Node addon, bundles the runner, and records the selected Node executable and resource profile for deployment. |
| `native/ffi.c` | Bridges Lean native evaluation to the runner subprocess. It bounds byte transfers and requires a successful exit and a valid response. |
| `native/launch.c` | Starts Node with an empty environment and closes inherited descriptors above stderr so the sandbox can identify Node's private descriptors. |
| `native/run.cjs` | Verifies the Wasm digest, activates isolation before compiling the module, rejects imports, and validates the guest ABI and result. |
| `native/sandbox.c` | Provides the Node addon that sets resource limits, applies seccomp to every runtime thread, and writes the result. |
| `native/resource_profile.h` | Shares the default and large profile limits between the Lean FFI and the Node addon. |
