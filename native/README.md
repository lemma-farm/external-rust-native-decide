# Native files

| File | Role |
| --- | --- |
| [`build.cjs`](build.cjs) | Stages Rust sources, checks toolchain versions, runs extraction and compilation, and writes the artifacts and their registration. |
| [`abi.rs`](abi.rs) | Provides the guest ABI template for passing input bytes to Wasm and returning the result. The builder adds it to the staged crate. |
| [`compiler-sandbox.c`](compiler-sandbox.c) | Applies Landlock, seccomp, and execution limits to Rust preflight, Charon, and Aeneas. |
| [`build_runner.sh`](build_runner.sh) | Builds the launcher and Node addon, bundles the runner, and records the selected Node executable and resource profile for deployment. |
| [`ffi.c`](ffi.c) | Bridges Lean native evaluation to the runner subprocess. It bounds byte transfers and requires a successful exit and a valid response. |
| [`launch.c`](launch.c) | Starts Node with an empty environment and closes inherited descriptors above stderr so the sandbox can identify Node's private descriptors. |
| [`run.cjs`](run.cjs) | Verifies the Wasm digest, activates isolation before compiling the module, rejects imports, and validates the guest ABI and result. |
| [`sandbox.c`](sandbox.c) | Provides the Node addon that sets resource limits, applies seccomp to every runtime thread, and writes the result. |
| [`resource_profile.h`](resource_profile.h) | Shares the default and large profile limits between the Lean FFI and the Node addon. |
