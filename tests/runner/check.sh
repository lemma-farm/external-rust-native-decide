#!/usr/bin/env bash
set -euo pipefail

cd -- "$(dirname -- "$0")/../.."
: "${RUST_TOOLCHAIN_DIR:?Set RUST_TOOLCHAIN_DIR to the pinned Rust sysroot}"
work=$(mktemp -d)
trap 'rm -r -- "$work"' EXIT

# Test the transport independently of extraction with two opposite Boolean checkers.
cp native/abi.rs "$work/check.rs"
echo 'fn invoke(bytes: &[u8]) -> u32 { u32::from((bytes == b"abc") != cfg!(other)) }' >> "$work/check.rs"
for name in original other; do
    "$RUST_TOOLCHAIN_DIR/bin/rustc" --edition=2021 --target=wasm64-unknown-unknown \
        --sysroot="${RUST_WASM_SYSROOT:-$RUST_TOOLCHAIN_DIR}" --crate-type=cdylib -Cpanic=abort \
        -Clink-arg=--max-memory=1073741824 --cfg "$name" -o "$work/$name.wasm" "$work/check.rs"
done
digest=$(sha256sum "$work/original.wasm" | cut -d' ' -f1)
lean -c "$work/check.c" tests/runner/Check.lean

no_verdict() {
    if "$@" > "$work/verdict" 2> "$work/error" || [[ -s $work/verdict ]]; then
        echo "Expected failure with no verdict from $*" >&2
        exit 1
    fi
}

for profile in default large; do
    out="$work/$profile"
    bash native/build_runner.sh "$out" "$profile"
    large=0
    if [[ $profile == large ]]; then large=1; fi
    cc -Wall -Wextra -Werror -DRUNNER="\"$out/run.sh\"" tests/runner/check_seals.c -o "$out/probe"
    cc -O2 -fPIC -shared -I"$(lean --print-prefix)/include" -DAENEAS_WASM_LARGE="$large" \
        -DAENEAS_WASM_RUNNER="\"$out/probe\"" native/ffi.c "$work/check.c" -o "$out/ffi.so"
    wasm="$out/check.wasm"
    cp "$work/original.wasm" "$wasm"
    check=(lean --load-dynlib="$out/ffi.so" --run tests/runner/Check.lean "$wasm" "$digest")
    "${check[@]}"

    # A worker whose hard CPU limit prevents sandbox setup must give no verdict.
    (
        ulimit -t 30
        no_verdict "${check[@]}"
        grep -q 'Could not set sandbox resource limits' "$work/error"
    )

    truncate -s "$(( (large ? 512 : 128) * 1024 * 1024 + 1 ))" "$out/input"
    no_verdict "$out/run.sh" "$wasm" "$digest" < "$out/input"
    grep -q 'Input exceeds the sandbox byte limit' "$work/error"

    # A regular input with a nonzero offset simulates EOF before its advertised size.
    printf 'abc' > "$out/input"
    {
        IFS= read -r -n 1
        no_verdict "$out/run.sh" "$wasm" "$digest"
        grep -q 'shrank during read' "$work/error"
    } < "$out/input"

    no_verdict "$out/run.sh" "$out/missing.wasm" "$digest" < /dev/null
    grep -q 'ENOENT' "$work/error"
    cp "$work/other.wasm" "$out/replacement"
    mv "$out/replacement" "$wasm"
    no_verdict "${check[@]}"
    grep -q 'WASM artifact digest mismatch' "$work/error"
    head -c 4 "$work/original.wasm" > "$wasm"
    no_verdict "$out/run.sh" "$wasm" "$digest" < /dev/null
    grep -q 'WASM artifact digest mismatch' "$work/error"
    no_verdict "$out/run.sh" "$wasm" "$(sha256sum "$wasm" | cut -d' ' -f1)" < /dev/null

    # Even a complete Boolean byte must be discarded on an unsuccessful exit.
    printf '%s\n' '#!/bin/sh' 'printf "\001"' 'exit 1' > "$out/probe"
    no_verdict "${check[@]}"
    grep -q 'runner did not exit successfully' "$work/error"
    echo "$profile runner checks passed"
done
