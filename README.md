# External Rust via Aeneas

A Lean definition can use the Aeneas model of a Rust function for kernel reduction and run the paired WebAssembly artifact during native evaluation. Lake builds both artifacts from one staged Rust crate and records their SHA-256 digests.

The [examples package](examples/) shows the complete setup for a Boolean check and a byte-array transformation.
The [Matei Euler example](examples/matei/) checks the published release cover with the production Rust checker.

## Set up the Lake dependency

Use Lean 4.36.0 and add the package to your `lakefile.lean`. The library's pinned Aeneas Lean backend can also be supplied as a direct workspace dependency named `aeneas`.

```lean
import Lake
open Lake DSL

package example

require externalRustViaAeneas from "../external-rust-native-decide"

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
- `CHARON` is the Charon executable at revision `9e193f0317dacc822cc864c1798b117c70dcf7df`, with `charon-driver` beside it.
- `AENEAS` is the Aeneas executable at revision `2e3d4488280bb8a95411db81019a7854a784861f`.

The [2026-11-23 Linux x86_64 release](https://github.com/AeneasVerif/aeneas/releases/tag/nightly-2026.11.23-2e3d448) contains all three executables. The release identifies Aeneas by tag, so the builder also checks the executable's SHA-256 digest. Source builds must report the full commit hash. Set `AENEAS_VERSION` to that hash when building from the pinned checkout.

To build the Wasm standard library, use a fresh scratch directory with the pinned nightly and its `rust-src` component. Set `RUST_WASM_SYSROOT` to an empty directory for the resulting libraries.

```bash
cargo +nightly-2026-09-17 init --lib --name wasm_sysroot .
cargo +nightly-2026-09-17 build --release --target wasm64-unknown-unknown -Zbuild-std=std,panic_abort
lib="${RUST_WASM_SYSROOT:?}/lib/rustlib/wasm64-unknown-unknown/lib"
mkdir -p "$lib"
cp target/wasm64-unknown-unknown/release/build/*/*/out/*.{rlib,rmeta} "$lib/"
```

From the repository root, run `bash tests/downstream/check.sh` to test both result types, dependency invalidation and rejection of a modified Wasm file.

## Trust boundary

The same Charon invocation emits the LLBC and Wasm artifact. The native runner checks the Wasm digest before executing the buffer in a fresh sandboxed process. The guest has an empty import table and bounded resources. A trap, timeout, invalid result, or digest mismatch terminates native evaluation.

The digest identifies the executed Wasm bytes. Agreement with the Lean model relies on Charon, Aeneas, the compilers, the generated guest entry wrapper, and the byte codecs. The Lake build generates the pairing from one crate. A hand-written `Registration` supplied with `:=` asserts that pairing directly.

A proof by `native_decide` also trusts Lean’s native evaluation axiom and the implementation selected by `implemented_by`. The trusted host includes the build scripts, FFI library, launcher, Node/V8 runner, and sandbox implementation. The FFI checks the child’s exit status and validates the returned bytes before Lean consumes the result. [Native components](native/README.md)

See the [native file guide](native/README.md) for the build and runtime components.
