#!/usr/bin/env bash
set -euo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
work=$(mktemp -d "$here/../.downstream.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
cp -- "$here"/*.lean "$here"/{scan.rs,rust-functions.json} "$here/../../lean-toolchain" "$work/"
cd -- "$work"
if [[ -n ${LAKE_PACKAGES:-} ]]; then
    mkdir -p .lake/packages
    for dependency in "$LAKE_PACKAGES"/*; do
        ln -s -- "$dependency" .lake/packages/
    done
    export MATHLIB_NO_CACHE_ON_UPDATE=1
fi

# Each block covers all byte values or the ASCII subset, including NUL.
node - "${1:-1}" <<'JS'
const fs = require('node:fs');
const crypto = require('node:crypto');
const mib = Number(process.argv[2]);
if (!Number.isInteger(mib) || mib < 1 || mib > 256)
    throw new Error('Expected 1 to 256 MiB per block');
fs.appendFileSync('scan.rs', `\nconst BLOCK: usize = ${mib * 1024 * 1024};\n`);
for (const [name, period] of [['Left', 256], ['Right', 128]]) {
    const bytes = Buffer.alloc(mib * 1024 * 1024);
    for (let i = 0; i < bytes.length; i++) bytes[i] = i % period;
    const hash = crypto.createHash('sha256').update(bytes).digest('hex');
    const id = name.toLowerCase();
    fs.writeFileSync(id + '.bin', bytes);
    fs.writeFileSync(name + 'Data.lean', `module
import all ExternalRustInput
public def ${id}Bytes : ByteArray := include_bytes "${id}.bin" sha256 "${hash}"
`);
}
JS

lake update
time lake build
lib=.lake/build/lib/lean
du -h "$lib"/{LeftData,RightData,Joined}.{olean,olean.private,ir} .lake/build/ir/*Data.c

if [[ ${1:-1} == 256 ]]; then
    cat > TooLarge.lean <<'LEAN'
module
import Checker
meta import Checker
import all LeftData
import all RightData
example : scanBytes ((leftBytes ++ rightBytes).push 0) = false := by native_decide
LEAN
    if lake env lean TooLarge.lean > oversize.log 2>&1; then
        echo "Oversized input discharged a negative goal" >&2
        exit 1
    fi
    grep -F 'input exceeds the runner profile limit' oversize.log
fi

# Test an ordinary downstream import without the input files or their large artifacts.
# Only move files in this disposable workspace, never modify a user's build cache.
mkdir retired
mv left.bin right.bin "$lib"/{LeftData,RightData}.{olean.private,ir} .lake/build/ir/*Data.c retired/
cat > Final.lean <<'LEAN'
module
import Joined
example : ∃ a b, scanBytes a = true ∧ scanBytes (a ++ b) = true := joined
#print axioms joined
LEAN
lake env lean Final.lean > final.log || { cat final.log; exit 1; }
grep -F 'leafAccepted._native.native_decide.' final.log
grep -F 'joinAccepted._native.native_decide.' final.log

mv retired/*.c .lake/build/ir/
mv retired/*.{olean.private,ir} "$lib/"
mv retired/*.bin .

# A same-size replacement must invalidate the build even with the original mtime.
cp right.bin replacement
touch -r left.bin replacement
mv replacement left.bin
if lake build +Joined > stale.log 2>&1; then
    echo "Lake reused a stale input" >&2
    exit 1
fi
grep -F 'input SHA-256 mismatch' stale.log || { cat stale.log; exit 1; }

# Updating the pin permits elaboration, but the Rust checker must still reject the input.
sed -i "s/[0-9a-f]\{64\}/$(sha256sum left.bin | cut -d' ' -f1)/" LeftData.lean
if lake build +Joined > reject.log 2>&1; then
    echo "A different block passed the original check" >&2
    exit 1
fi
grep -F 'Tactic `native_decide` evaluated that the proposition' reject.log || { cat reject.log; exit 1; }
