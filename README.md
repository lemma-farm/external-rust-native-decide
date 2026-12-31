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

## Large inputs

Put each binary block in its own Lean module. For example, for a file containing the three bytes `abc` with no newline, use

```lean
module
import all ExternalRustInput

public def block : ByteArray := include_bytes "block.bin" sha256
  "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
```

`include_bytes` reads a file relative to the Lean source at elaboration time. It checks the same buffer with `sha256sum` and embeds it as a string literal with a pure Lean decoder. Valid UTF-8 uses `String.toUTF8` directly. Other inputs use one character per byte, including NUL. The file and digest play no role in native evaluation or in the theorem. A pin checks reproducibility. It never proves two inputs equal.

Track each file in Lake so that changing only the data invalidates the build. For a module named `Block.lean`, add

```lean
input_file payload where
  path := "block.bin"
  text := false

lean_lib Block where
  needs := #[`@/payload]
```

In the modules that evaluate the checker, use `import all Block` and refer to the **same constant** in both proofs. When joining `a ++ b`, fix the block lengths in the statement as in the [join example](tests/large-input/Joined.lean), or encode and validate a length prefix so the split is unambiguous. After the last use, hide that witness with an existential and export a small theorem. Higher levels should use `module` and ordinary proof imports. Chaining `import all` through proof modules can bring earlier data back into scope. See the [leaf](tests/large-input/Leaf.lean) and [Lake configuration](tests/large-input/lakefile.lean).

The default profile allows 128 MiB of input in 512 MiB of Wasm linear memory. The `large` profile allows **512 MiB of input in 1 GiB of linear memory**. A full input leaves at most 512 MiB for the stack, static data, allocator overhead, working storage and output combined. Count framing and all concatenated blocks toward the input limit. Both profiles cap byte output at 128 MiB. Select the large profile in the client with

```lean
require externalRustViaAeneas from "../external-rust-native-decide" with
  NameMap.empty.insert `resourceProfile "large"
```

Budget disk for the source, private `.olean`, `.ir` and generated C. The public declaration hides the literal body. Keep build artifacts together from one successful build, use trusted build and input directories, and check job exit status. An ordinary downstream import can work without the payload after the last consumer finishes. Lake may still need the sources to check freshness or rebuild. Keep a reproducible copy for replay.

Lake generates Lean modules for registrations. The standalone builder retains its legacy output unless passed `--lean-modules`.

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

From the repository root, run `bash tests/downstream/check.sh` to test both result types, an independent byte-for-byte comparison on fresh random data, dependency invalidation and rejection of a modified Wasm file.

Run `bash tests/runner/check.sh` to check both profiles and the sealed input transport. Run `bash tests/large-input/check.sh` for an end-to-end Rust scan, join, downstream import and stale input checks. Its optional argument is MiB **per block**. Use `256` for a 512 MiB join and a one-byte-over-limit negative test. Allow several GiB of scratch space for that run.

## Trust boundary

The same Charon invocation emits the LLBC and Wasm artifact. The native runner checks the Wasm digest before executing the buffer in a fresh sandboxed process. The guest has an empty import table and bounded resources. A trap, timeout, invalid result, or digest mismatch terminates native evaluation.

The digest identifies the executed Wasm bytes. Agreement with the Lean model relies on Charon, Aeneas, the compilers, the generated guest entry wrapper, and the byte codecs. The Lake build generates the pairing from one crate. A hand-written `Registration` supplied with `:=` asserts that pairing directly.

A proof by `native_decide` also trusts Lean’s native evaluation axiom and the implementation selected by `implemented_by`. The trusted host includes the build scripts, FFI library, launcher, Node/V8 runner, and sandbox implementation. The FFI seals the input against writes and size changes before launching the runner. It checks the child’s exit status and validates the returned bytes before Lean consumes the result. [Native components](native/README.md)

See the [native file guide](native/README.md) for the build and runtime components.

### Comparing proofs

Lean 4.36 introduces one axiom per successful `native_decide` proof. A join retains the axioms from every proof it uses. A comparator restricted to the standard Lean axioms should reject the resulting theorem. For that policy, compare a separate theorem that takes the checked claims as hypotheses.

For a comparator that permits native evaluation, pin the toolchain and use a trusted reference build to record the full names and types of the approved native axioms before retiring private data. Bind that list to the reviewed checker, inputs and definitions. Compare the candidate's transitive dependencies against those approved declarations and the standard axioms. Reject unknown names or changed types. Never authorize an axiom by a name pattern such as `_native.native_decide`, or derive the allowlist from the candidate itself.

The [final import test](tests/large-input/Final.lean) uses `Lean.collectAxioms` to check the exact dependency names for this fixed fixture. This catches changes to the axiom set. An independent comparator also needs to check the declarations in the trusted reference environment.
