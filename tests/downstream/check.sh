#!/usr/bin/env bash
set -euo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
: "${CHARON:?Set CHARON to the pinned Charon executable}"
: "${AENEAS:?Set AENEAS to the pinned Aeneas executable}"
: "${RUST_TOOLCHAIN_DIR:?Set RUST_TOOLCHAIN_DIR to the pinned Rust sysroot}"

work=$(mktemp -d "$here/../.downstream.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
cp -R -- "$here/lean-toolchain" "$here/lakefile.lean" "$here/Smoke.lean" "$here/rust-functions.json" "$here/rust" "$work/"
cd -- "$work"
if [[ -n ${LAKE_PACKAGES:-} ]]; then
    # Reuse an existing checkout of the exact transitive dependencies.
    mkdir -p .lake/packages
    for dependency in "$LAKE_PACKAGES"/*; do
        ln -s -- "$dependency" .lake/packages/
    done
    export MATHLIB_NO_CACHE_ON_UPDATE=1
fi
if [[ -n ${AENEAS_LEAN:-} ]]; then
    lake -KaeneasLean="$AENEAS_LEAN" update
else
    lake update
fi

lake build > initial.log 2>&1 || { cat initial.log; exit 1; }
rg -F 'acceptsPalindrome._native.native_decide.' initial.log || { cat initial.log; exit 1; }
rg -F 'reversesBytes._native.native_decide.' initial.log || { cat initial.log; exit 1; }
rg -F 'reversesTyped._native.native_decide.' initial.log || { cat initial.log; exit 1; }
[[ -s .lake/build/external-rust/RustModels/accept_fixture/checker.wasm ]]
[[ -s .lake/build/external-rust/RustModels/reverse_fixture/checker.wasm ]]
lake --no-build build

# Exercise unstructured binary data at an odd length. Compare the raw output too,
# so a shared decoding error on the two sides of the Lean equality cannot pass.
node <<'JS'
const fs = require('node:fs');
const bytes = require('node:crypto').randomBytes(1024 * 1024 + 17);
fs.writeFileSync('random.bin', bytes);
fs.writeFileSync('expected.bin', bytes.reverse());
JS
cat > Random.lean <<LEAN
import Smoke
import ExternalRustInput

def sampleBytes := include_bytes "random.bin" sha256 "$(sha256sum random.bin | cut -d' ' -f1)"
def expectedBytes := include_bytes "expected.bin" sha256 "$(sha256sum expected.bin | cut -d' ' -f1)"
example : reverseBytes sampleBytes = expectedBytes := by native_decide
#eval IO.FS.writeBinFile "actual.bin" (reverseBytes sampleBytes)
LEAN
lake build @externalRustViaAeneas/ExternalRustInput
lake env lean Random.lean
cmp expected.bin actual.bin

# Invalidate the original theorem by changing a transitive Rust input.
cp rust/accept/src/verdict.rs verdict.rs.orig
sed -i 's/input\[0\] == input\[2\]/input[0] != input[2]/' rust/accept/src/verdict.rs
if lake build > stale.log 2>&1; then
    echo "The old theorem survived the Rust source edit" >&2
    exit 1
fi
rg -F 'Tactic `native_decide` evaluated that the proposition' stale.log || { cat stale.log; exit 1; }
mv verdict.rs.orig rust/accept/src/verdict.rs
lake build

# An existing registration must refuse changed Wasm even for a true negative goal.
cat > Refuse.lean <<'LEAN'
import RustModels.accept_fixture.Registration

external_rust_via_aeneas accepts from_rust accept_fixture::accepts
example : accepts ByteArray.empty = false := by native_decide
LEAN
printf 'changed' >> .lake/build/external-rust/RustModels/accept_fixture/checker.wasm
if lake env lean Refuse.lean > corrupt.log 2>&1; then
    echo "Corrupted Wasm discharged a negative goal" >&2
    exit 1
fi
rg -F 'runner did not exit successfully' corrupt.log || { cat corrupt.log; exit 1; }
