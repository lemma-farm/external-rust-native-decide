"use strict";

const fs = require("node:fs");
const { createHash } = require("node:crypto");
const sandbox = require("./sandbox.node");

const MAX_BYTES = 128 * 1024 * 1024;

function readBounded(fd, limit) {
    const chunks = [];
    let length = 0;
    for (;;) {
        const chunk = Buffer.allocUnsafe(64 * 1024);
        const count = fs.readSync(fd, chunk, 0, chunk.length, null);
        if (count === 0)
            return Buffer.concat(chunks, length);
        length += count;
        if (length > limit)
            throw new RangeError("Input exceeds the sandbox byte limit");
        chunks.push(chunk.subarray(0, count));
    }
}

function readInput(limit) {
    if (limit === MAX_BYTES)
        return readBounded(0, limit);
    const stat = fs.fstatSync(0);
    if (!stat.isFile())
        return readBounded(0, limit);
    if (stat.size > limit)
        throw new RangeError("Input exceeds the sandbox byte limit");
    // The FFI provides a regular memfd positioned at the beginning.
    const input = Buffer.allocUnsafe(stat.size);
    for (let offset = 0; offset < input.length;) {
        const count = fs.readSync(0, input, offset, input.length - offset, null);
        if (count === 0)
            throw new Error("Input file shrank during read");
        offset += count;
    }
    if (fs.readSync(0, Buffer.allocUnsafe(1), 0, 1, null) !== 0)
        throw new Error("Input file grew during read");
    return input;
}

function wasmUint(value) {
    if (!Number.isInteger(value) || value !== (value | 0))
        throw new TypeError("Expected an i32 from the WASM checker");
    return value >>> 0;
}

function run() {
    const [artifact, digest, mode, ...extra] = process.argv.slice(2);
    if (!artifact || !/^[0-9a-f]{64}$/.test(digest) ||
        (mode !== undefined && mode !== "bytes") || extra.length)
        throw new Error("Usage: run.sh ARTIFACT SHA256 [bytes]");

    sandbox.limit();
    const fd = fs.openSync(artifact, fs.constants.O_RDONLY | fs.constants.O_NONBLOCK);
    let code;
    try {
        if (!fs.fstatSync(fd).isFile())
            throw new Error("Expected a regular WASM artifact file");
        code = readBounded(fd, MAX_BYTES);
    } finally {
        fs.closeSync(fd);
    }
    if (createHash("sha256").update(code).digest("hex") !== digest)
        throw new Error("WASM artifact digest mismatch");
    const input = readInput(sandbox.inputLimit);

    // Every thread must be isolated before the engine sees untrusted module bytes.
    sandbox.isolate();
    const module = new WebAssembly.Module(code);
    if (WebAssembly.Module.imports(module).length)
        throw new Error("WASM module has imports");

    const { memory, input_alloc, check, output_ptr } = new WebAssembly.Instance(module).exports;
    if (!(memory instanceof WebAssembly.Memory) ||
        !(memory.buffer instanceof ArrayBuffer) ||
        typeof input_alloc !== "function" || typeof check !== "function")
        throw new Error("Missing required WASM exports or memory is shared");
    const pointer = wasmUint(input_alloc(input.length));
    new Uint8Array(memory.buffer, pointer, input.length).set(input);
    const result = wasmUint(check());

    if (mode === "bytes") {
        if (typeof output_ptr !== "function" || result > MAX_BYTES)
            throw new Error("Invalid WASM output");
        const output = wasmUint(output_ptr());
        sandbox.finish(Buffer.from(memory.buffer, output, result));
    } else {
        if (result !== 0 && result !== 1)
            throw new Error("Invalid WASM Boolean");
        sandbox.finish(Buffer.from([result]));
    }
}

try {
    run();
} catch (error) {
    try {
        fs.writeSync(2, error.message + "\n");
    } finally {
        sandbox.fail();
    }
}
