#!/bin/sh
set -eu

if [ "$#" -lt 1 ] || [ "$#" -gt 2 ]; then
    echo "Usage: build_runner.sh OUTPUT_DIR [large]" >&2
    exit 2
fi
profile=${2-default}
case "$profile" in
    default) wasm_pages=8192; large=0 ;;
    large) wasm_pages=16384; large=1 ;;
    *) echo "Unknown runner resource profile: $profile" >&2; exit 2 ;;
esac
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
node=${EXTERNAL_RUST_NODE:-$(realpath -- "$(command -v node)")}
headers=${NODE_INCLUDE_DIR:-$(dirname -- "$(dirname -- "$node")")/include/node}
out=$1
mkdir -p -- "$out"
"${CC:-cc}" -std=c11 -O2 -Wall -Wextra -Werror "$here/launch.c" -o "$out/launch"
"${CC:-cc}" -std=c11 -O2 -Wall -Wextra -Werror -fPIC -shared \
    -DAENEAS_WASM_LARGE="$large" -I"$headers" "$here/sandbox.c" -o "$out/sandbox.node"
cp -- "$here/run.cjs" "$out/run.cjs"
printf '%s\n' "$node" > "$out/node_path"
printf '%s\n' "$profile" > "$out/resource_profile"
cat > "$out/run.sh" <<RUN
#!/bin/sh
set -eu
dir=\${0%/*}
IFS= read -r node < "\$dir/node_path"
exec "\$dir/launch" "\$node" --disable-wasm-trap-handler --wasm-max-mem-pages=$wasm_pages --max-old-space-size=256 "\$dir/run.cjs" "\$@"
RUN
chmod +x -- "$out/run.sh"
