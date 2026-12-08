#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 3 ]]; then
    echo "Usage: bash check.sh EULER_CHECKOUT GRAMCERT_CHECKOUT EXTRACTED_RELEASE_INPUTS" >&2
    exit 2
fi

example=$(realpath -- "$(dirname -- "${BASH_SOURCE[0]}")/Matei.lean")
euler=$(realpath -- "$1")
gramcert=$(realpath -- "$2")
inputs=$(realpath -- "$3")
: "${RUST_TOOLCHAIN_DIR:?Set RUST_TOOLCHAIN_DIR to the pinned Rust sysroot}"

cd -- "$euler/lean/replay/aeneas/reconstruct/wasm_reflection/lake_release"
config=(-Kbackend=aeneas "-Kgramcert=$gramcert" "-Kheaders=$inputs"
    "-KrustToolchain=$RUST_TOOLCHAIN_DIR" "-Ksysroot=${RUST_WASM_SYSROOT:-$RUST_TOOLCHAIN_DIR}")
lake -R "${config[@]}" build releaseCover
lake "${config[@]}" env lean "--root=$(dirname -- "$example")" "$example"
