# Matei Euler release cover

This example checks the ordered cover of 269 cells for the NonUniqueEuler release. Lake
builds the production Rust checker and its Aeneas model, verifies the release
headers against their pinned digest, and evaluates the checker on those headers
with `native_decide`. The example binds the same Rust entry point, uses the
resulting Lean proof, and prints its axioms. Checking the trajectories and
proving the Euler nonuniqueness theorem are separate targets in NonUniqueEuler.
[Lean example](Matei.lean) · [Rust entry point](https://github.com/lemma-farm/NonUniqueEuler/blob/cae4f51c2493607633a968ff924a9ca5a60635bf/lean/replay/aeneas/reconstruct/wasm_reflection/euler/wasm.rs#L101)

Use the [Euler release setup](https://github.com/lemma-farm/NonUniqueEuler/blob/cae4f51c2493607633a968ff924a9ca5a60635bf/lean/replay/aeneas/reconstruct/wasm_reflection/lake_release/README.md)
with NonUniqueEuler at `cae4f51c2493607633a968ff924a9ca5a60635bf` and GramCert
at `81ecbe515bd0b5b1941a8b52d3f4554bbc9d7fd8`. Initialize Euler's
submodule and install the pinned toolchains and wasm64 standard library as
described there. Download, verify, and extract `euler-rust-inputs-v1.tar.gz`.
The trajectory archive is only needed for targets that verify individual cells.

With `RUST_TOOLCHAIN_DIR` exported, run from the root of this repository:

```sh
bash examples/matei/check.sh /path/to/NonUniqueEuler /path/to/GramCert \
  /path/to/NonUniqueEuler/lean/.lake/compact-release
```

The receipt's predicate is `EulerWasmRelease.check releaseCover = true`.
The [Euler cover proof](https://github.com/lemma-farm/NonUniqueEuler/blob/cae4f51c2493607633a968ff924a9ca5a60635bf/lean/replay/aeneas/reconstruct/wasm_reflection/lake_release/ReleaseCover.lean)
calls the Rust checker through the library's WebAssembly runner.

## Full numerical certificate

With the trajectory archive installed as in the release setup, run the following
in Euler's `lean/replay/aeneas/reconstruct/wasm_reflection/lake_release` directory:

```sh
lake -R -Kbackend=aeneas build releaseCertificate
```

Lean combines the cover, grid and 269 cell verdicts to prove
`releaseValidLayoutsNonempty : EulerCertificate.validLayouts.Nonempty`.
[Certificate proof](https://github.com/lemma-farm/NonUniqueEuler/blob/cae4f51c2493607633a968ff924a9ca5a60635bf/lean/replay/aeneas/reconstruct/wasm_reflection/lake_release/ReleaseCertificate.lean)
