'use strict';

const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const { spawnSync } = require('node:child_process');
const { parseArgs } = require('node:util');

const rustPin = '923c95cdf5ba65cea505aa2ea829f578e1506ed8';
const charonPin = '9e193f0317dacc822cc864c1798b117c70dcf7df';
const aeneasPin = '2e3d4488280bb8a95411db81019a7854a784861f';
// The published x86_64 Linux executable reports the release tag instead of the full commit.
const aeneasRelease = 'aeneas nightly-2026.11.23-2e3d448';
const aeneasReleaseSha256 = '3ac7be3453c280543aa764c50c7fc987df63f915e8275fce99f996ae04127ab7';
const target = 'wasm64-unknown-unknown';
const abi = '__external_rust_abi';
const ident = '[A-Za-z_][A-Za-z0-9_]*';
const rustItem = new RegExp(`^${ident}(?:::${ident})*$`);
const leanModule = new RegExp(`^${ident}(?:\\.${ident})*$`);
const flags = [`--target=${target}`, '-Cdebug-assertions=yes',
  '-Coverflow-checks=yes', '-Cpanic=abort', '-Copt-level=3',
  '-Ztrim-diagnostic-paths=no', '-Zallow-features='];

function requireThat(condition, message) {
  if (!condition) throw new Error(message);
}

function hash(file) {
  const sha = crypto.createHash('sha256');
  const fd = fs.openSync(file, 'r');
  const buffer = Buffer.allocUnsafe(1024 * 1024);
  try {
    let count;
    while ((count = fs.readSync(fd, buffer)) !== 0) sha.update(buffer.subarray(0, count));
    return sha.digest('hex');
  } finally { fs.closeSync(fd); }
}

function filesUnder(dir, filter = () => true) {
  const files = [];
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const file = path.join(dir, entry.name);
    if (entry.isDirectory()) {
      if (filter(entry)) files.push(...filesUnder(file, filter));
    } else if (filter(entry)) files.push(file);
  }
  return files.sort();
}

function stage(source, root, destination) {
  const files = root
    ? filesUnder(root, e => e.isDirectory()
        ? !e.name.startsWith('.') && e.name !== 'target'
        : e.name.endsWith('.rs'))
    : [source];
  requireThat(source.endsWith('.rs') && files.includes(source), 'Expected a Rust crate root inside its source tree');
  root ??= path.dirname(source);
  const inputs = {};
  for (const file of files) {
    const relative = path.relative(root, file);
    requireThat(relative.split(path.sep).every(p => p !== '..' && /^[a-zA-Z0-9_.-]+$/.test(p)),
      `Unsupported staged Rust path: ${relative}`);
    const fd = fs.openSync(file, fs.constants.O_RDONLY | fs.constants.O_NOFOLLOW | fs.constants.O_NONBLOCK);
    const output = path.join(destination, relative);
    try {
      requireThat(fs.fstatSync(fd).isFile(), `Expected a regular Rust source file: ${file}`);
      const bytes = fs.readFileSync(fd);
      requireThat(!bytes.includes(abi), `Reserved syntax in Rust source: ${relative}`);
      fs.mkdirSync(path.dirname(output), { recursive: true });
      fs.writeFileSync(output, bytes, { flag: 'wx' });
      inputs[relative] = crypto.createHash('sha256').update(bytes).digest('hex');
    } finally { fs.closeSync(fd); }
  }
  return { root: path.join(destination, path.relative(root, source)), inputs };
}

function glue(entry, returns) {
  const template = fs.readFileSync(path.join(__dirname, 'abi.rs'), 'utf8');
  if (returns === 'bool') return template + `
fn invoke(bytes: &[u8]) -> u32 {
    let entry: fn(&[u8]) -> bool = crate::${entry};
    u32::from(entry(bytes))
}
`;
  return template + `
fn invoke(bytes: &[u8]) -> u32 {
    let entry: fn(&[u8]) -> Vec<u8> = crate::${entry};
    let result = entry(bytes);
    let len = u32::try_from(result.len()).unwrap();
    OUTPUT.with_borrow_mut(|slot| {
        self::known_std::assert!(slot.is_none());
        *slot = Some(result);
    });
    len
}

#[no_mangle]
pub extern "C" fn output_ptr() -> u32 {
    OUTPUT.with_borrow(|slot| pointer(slot.as_ref().unwrap()))
}
`;
}

function run(binary, args, options) {
  const result = spawnSync(binary, args, options);
  if (result.error) throw result.error;
  requireThat(result.status === 0, `Command failed (${result.status ?? result.signal}): ${binary} ${args.join(' ')}`);
  return result.stdout;
}

function readDiagnostics(file, shim, staged, successful) {
  const trusted = new Set(fs.readFileSync(shim, 'utf8').split('\n').flatMap((line, i) =>
    ['#[no_mangle]', '#[unsafe(no_mangle)]'].includes(line) ? [i + 1] : []));
  const observed = new Set();
  for (const line of fs.readFileSync(file, 'utf8').trimEnd().split('\n')) {
    if (!line) continue;
    let diagnostic;
    try { diagnostic = JSON.parse(line); }
    catch { console.error(line); continue; }
    if (successful && diagnostic.code?.code === 'unsafe_code') {
      const primary = diagnostic.spans.filter(span => span.is_primary);
      const span = primary[0];
      requireThat(primary.length === 1 &&
        [shim, `/source/${path.relative(staged, shim)}`].includes(span.file_name) &&
        span.expansion === null && span.line_start === span.line_end && trusted.has(span.line_start),
      `Unsafe Rust or an export attribute outside the generated ABI: ${diagnostic.rendered}`);
      observed.add(span.line_start);
    } else if (diagnostic.rendered && diagnostic.spans?.length) {
      process.stderr.write(diagnostic.rendered);
    }
  }
  if (successful) requireThat(observed.size === trusted.size, 'rustc did not report all generated ABI attributes');
}

function normalizeLlbc(file, staged) {
  const source = fs.readFileSync(file, 'utf8');
  for (const [, kind, payload] of source.matchAll(/"(Str|Char)":("(?:[^"\\]|\\.)*")/g)) {
    requireThat([...JSON.parse(payload)].every(c => c >= ' ' && c <= '~' && !'"\'\\'.includes(c)),
      `Unsupported Rust ${kind} literal in the pinned Lean printer`);
  }
  const prefix = JSON.stringify(staged + '/').slice(1, -1);
  fs.writeFileSync(file, source.replaceAll(`"name":{"Local":"${prefix}`, '"name":{"Local":"/source/'));
}

function registration(crate, entry, root, returns, wasm, digest, leanImport, modules) {
  const codec = '_root_.ExternalRustViaAeneas.Codec';
  const adapter = returns === 'bool' ? '_root_.id _root_.Bool.false' : `${codec}.bytesOfVec _root_.ByteArray.empty`;
  const type = returns === 'bool' ? 'Bool' : 'ByteArray';
  const deps = [leanImport ?? `${crate}.Funs`, 'ExternalRustViaAeneas', 'GenericCodec'];
  const header = modules
    ? ['module', ...deps.map(m => `public import ${m}`), '@[expose] public section']
    : deps.map(m => `import ${m}`);
  return `${header.join('\n')}

run_cmd unless System.Platform.numBits == 64 do
  throwError "The WASM64 registration requires a 64-bit Lean platform"

namespace ${crate}

def registration : _root_.ExternalRustViaAeneas.Registration _root_.${type} where
  model := ${codec}.lift _root_.${root} ${adapter}
  wasm := ${JSON.stringify(wasm)}
  digest := "${digest}"

def ${entry.replaceAll('::', '.')}.registration := _root_.${crate}.registration

end ${crate}
`;
}

function hashFiles(dir) {
  return Object.fromEntries(filesUnder(dir).filter(p => fs.statSync(p).isFile())
    .map(p => [path.relative(dir, p), hash(p)]));
}

function build(source, output, options) {
  const toolchain = fs.realpathSync(options['rust-toolchain']);
  const sysroot = fs.realpathSync(options.sysroot ?? toolchain);
  const rustc = path.join(toolchain, 'bin/rustc');
  const charon = fs.realpathSync(options.charon);
  const driver = fs.realpathSync(path.join(path.dirname(charon), 'charon-driver'));
  const aeneas = fs.realpathSync(options.aeneas);
  const tree = options['source-tree'] ? fs.realpathSync(options['source-tree']) : undefined;
  const targetLibs = path.join(sysroot, 'lib/rustlib', target, 'lib');
  requireThat(fs.readdirSync(targetLibs).some(f => f.startsWith('libstd-') && f.endsWith('.rlib')),
    `Install the pinned ${target} standard library in ${sysroot}`);
  source = path.resolve(source);
  output = path.resolve(output);
  requireThat(/^[ -~]+$/.test(output), 'The output path must use printable ASCII');
  fs.mkdirSync(path.dirname(output), { recursive: true });
  output = path.join(fs.realpathSync(path.dirname(output)), path.basename(output));

  const scratch = fs.mkdtempSync(path.join(path.dirname(output), '.external-rust-build-'));
  try {
    const staged = path.join(scratch, 'source');
    const cwd = path.join(scratch, 'work');
    const publish = path.join(scratch, 'publish');
    fs.mkdirSync(cwd);
    fs.mkdirSync(publish);
    const { root, inputs } = stage(source, tree, staged);
    const env = {
      PATH: path.join(toolchain, 'bin'), LD_LIBRARY_PATH: path.join(toolchain, 'lib'),
      LANG: 'C.UTF-8', HOME: '.', TMPDIR: '.', CHARON_TOOLCHAIN_IS_IN_PATH: '1',
      CHARON_EMIT_ARTIFACTS: '1', SOURCE_DATE_EPOCH: '0',
    };
    for (const [binary, arg, pin] of [
      [rustc, '-Vv', rustPin], [charon, 'version', charonPin], [aeneas, '-version', aeneasPin],
    ]) {
      const version = run(binary, [arg], { env, encoding: 'utf8', timeout: 20000 });
      const officialRelease = binary === aeneas && version.trim() === aeneasRelease &&
        hash(binary) === aeneasReleaseSha256;
      requireThat(officialRelease || version.includes(pin), `Unexpected version from ${binary}: ${version.trim()}`);
    }
    const sandbox = (argv, stderr = 'inherit') => run(path.join(__dirname, 'compiler-sandbox'),
      [options['timeout-seconds'], staged, sysroot, toolchain, charon, driver, aeneas, ...argv],
      { cwd, env, stdio: ['ignore', 'inherit', stderr] });

    const crate = options['crate-name'];
    const entry = options.entry;
    const returns = options.return;
    const rustFlags = [`--edition=${options.edition}`, ...flags];
    const crateFlags = [`--crate-name=${crate}`, ...rustFlags, `--remap-path-prefix=${staged}=/source`,
      ...options['cfg-feature'].map(f => `--cfg=feature="${f}"`)];
    sandbox([rustc, `--sysroot=${sysroot}`, ...crateFlags, '--crate-type=rlib',
      '--forbid=unsafe_code', '--emit=mir', '-o', 'preflight.mir', root]);
    const shim = path.join(path.dirname(root), `${abi}.rs`);
    const abiSource = glue(entry, returns);
    fs.writeFileSync(shim, options.edition === '2024'
      ? abiSource.replaceAll('#[no_mangle]', '#[unsafe(no_mangle)]') : abiSource, { flag: 'wx' });
    fs.appendFileSync(root, `\nmod ${abi};\n`);
    const roots = [...new Set([entry, ...options['extract-root']])];
    const diagnosticFile = path.join(cwd, 'diagnostics.jsonl');
    const diagnostics = fs.openSync(diagnosticFile, 'wx');
    try {
      sandbox([charon, 'rustc', '--preset=aeneas', `--sysroot=${sysroot}`, '--consts=values',
        '--abort-on-error', ...roots.flatMap(e => ['--start-from', `crate::${e}`]),
        '--dest-file=checker.llbc', '--', ...crateFlags, '--crate-type=cdylib',
        '--force-warn=unsafe_code', '--error-format=json', '--emit=link', '-Clink-arg=--strip-all',
        '-Clink-arg=--max-memory=1073741824', '-o', 'checker.wasm', root], diagnostics);
    } catch (error) {
      readDiagnostics(diagnosticFile, shim, staged, false);
      throw error;
    } finally { fs.closeSync(diagnostics); }
    readDiagnostics(diagnosticFile, shim, staged, true);

    const llbc = path.join(cwd, 'checker.llbc');
    normalizeLlbc(llbc, staged);
    const modules = options['lean-modules'];
    sandbox([aeneas, '-backend', 'lean', '-emit-json', '-namespace', crate, '-abort-on-error',
      ...(options.sequential ? ['-sequential'] : []), '-no-progress-bar', '-dest', '.', '-subdir', crate,
      '-split-files', '-use-lean-modules', String(modules), 'checker.llbc']);
    const translated = path.join(cwd, crate);
    requireThat(fs.readdirSync(translated).sort().join('/') === 'Funs.lean/Types.lean',
      'Aeneas emitted unexpected modules or external templates');
    for (const module of ['Funs.lean', 'Types.lean']) {
      const lean = fs.readFileSync(path.join(translated, module), 'utf8');
      requireThat(!/^\s*(?:(?:public|private|noncomputable|unsafe)\s+)*(?:axiom|opaque)\s|\b(?:sorry|admit|sorryAx)\b/m.test(lean),
        `Unexpected external declaration or admission in ${module}`);
    }
    // Aeneas marks the entry wrapping an extracted loop as reducible.
    const extractedRoot = new RegExp(`^/-- \\[${crate}::${entry}\\]:\\n[ \\t]*Source:[^\\n]*\\n[ \\t]*Visibility: public -/\\n(?:@\\[reducible\\]\\n)?(?:divergent )?def ((?:${ident}\\.)*${ident})\\b`, 'gm');
    const matches = [...fs.readFileSync(path.join(translated, 'Funs.lean'), 'utf8').matchAll(extractedRoot)];
    requireThat(matches.length === 1, `Expected a unique translated definition for ${crate}::${entry}`);
    const leanRoot = `${crate}.${matches[0][1]}`;
    const wasm = path.join(publish, 'checker.wasm');
    fs.renameSync(path.join(cwd, 'checker.wasm'), wasm);
    const leanPrefix = options['lean-prefix'];
    const generated = leanPrefix ? publish : path.join(publish, crate);
    if (leanPrefix) {
      for (const module of ['Funs.lean', 'Types.lean']) {
        const source = fs.readFileSync(path.join(translated, module), 'utf8');
        fs.writeFileSync(path.join(generated, module), source.replaceAll(
          new RegExp(`^((?:public )?import )${crate}(?=\\.)`, 'gm'), `$1${leanPrefix}.${crate}`));
      }
    } else {
      fs.renameSync(translated, generated);
    }
    const leanImport = options['lean-import'] ?? (leanPrefix ? `${leanPrefix}.${crate}.Funs` : undefined);
    fs.writeFileSync(path.join(generated, 'Registration.lean'),
      registration(crate, entry, leanRoot, returns, path.join(output, 'checker.wasm'), hash(wasm), leanImport, modules));
    const manifest = {
      rustc: rustPin, charon: charonPin, aeneas: aeneasPin, aeneas_sequential: options.sequential,
      lean_modules: modules,
      target, target_library_sha256: hashFiles(targetLibs),
      tool_sha256: { rustc: hash(rustc), charon: hash(charon), charon_driver: hash(driver), aeneas: hash(aeneas) },
      rust_flags: [...rustFlags, '--force-warn=unsafe_code'], cfg_features: options['cfg-feature'],
      crate, crate_root: path.relative(staged, root), entry, extract_roots: roots, lean_root: leanRoot,
      return: returns, source_sha256: inputs, llbc_sha256: hash(llbc), abi_sha256: hash(shim),
      joint_crate_root_sha256: hash(root), output_sha256: hashFiles(publish),
    };
    fs.writeFileSync(path.join(publish, 'manifest.json'), JSON.stringify(manifest, null, 2) + '\n');

    const previous = path.join(scratch, 'previous');
    const lock = output + '.lock';
    fs.mkdirSync(lock);
    try {
      const current = fs.lstatSync(output, { throwIfNoEntry: false });
      if (current) {
        requireThat(current.isDirectory(), `Expected an artifact directory: ${output}`);
        if (fs.readdirSync(output).length) {
          const prior = JSON.parse(fs.readFileSync(path.join(output, 'manifest.json'), 'utf8'));
          requireThat(prior.crate === crate && prior.charon === charonPin,
            `Refusing to replace an unrelated directory: ${output}`);
        }
        fs.renameSync(output, previous);
      }
      try { fs.renameSync(publish, output); }
      catch (error) {
        if (current) fs.renameSync(previous, output);
        throw error;
      }
    } finally { fs.rmdirSync(lock); }
  } finally { fs.rmSync(scratch, { recursive: true, force: true }); }
}

try {
  const { values, positionals } = parseArgs({
    options: {
      entry: { type: 'string' }, edition: { type: 'string', default: '2021' }, return: { type: 'string', default: 'bool' },
      'crate-name': { type: 'string' }, charon: { type: 'string' }, aeneas: { type: 'string' },
      'rust-toolchain': { type: 'string' }, sysroot: { type: 'string' }, 'source-tree': { type: 'string' },
      'cfg-feature': { type: 'string', multiple: true, default: [] },
      'extract-root': { type: 'string', multiple: true, default: [] },
      'lean-import': { type: 'string' }, 'lean-prefix': { type: 'string' }, sequential: { type: 'boolean', default: false },
      'lean-modules': { type: 'boolean', default: false },
      'timeout-seconds': { type: 'string', default: '240' },
    },
    allowPositionals: true,
  });
  const required = ['entry', 'crate-name', 'charon', 'aeneas', 'rust-toolchain'];
  requireThat(positionals.length === 2 && required.every(o => values[o]),
    'Usage: externalRustBuild SOURCE OUTPUT --entry ENTRY --crate-name CRATE --charon CHARON --aeneas AENEAS --rust-toolchain TOOLCHAIN');
  requireThat(['2021', '2024'].includes(values.edition), 'Supported Rust editions are 2021 and 2024');
  requireThat(['bool', 'bytes'].includes(values.return), '--return must be bool or bytes');
  requireThat(/^[a-z][a-z0-9_]*$/.test(values['crate-name']), '--crate-name must be a lowercase snake-case identifier');
  requireThat([values.entry, ...values['extract-root']].every(e => rustItem.test(e)),
    '--entry and --extract-root must name Rust items, relative to the crate');
  requireThat(values['cfg-feature'].every(e => /^[A-Za-z0-9_-]+$/.test(e)), 'Invalid --cfg-feature');
  requireThat(!values['lean-import'] || leanModule.test(values['lean-import']), 'Invalid --lean-import');
  requireThat(!values['lean-prefix'] || leanModule.test(values['lean-prefix']), 'Invalid --lean-prefix');
  requireThat(/^\d+$/.test(values['timeout-seconds']) && +values['timeout-seconds'] >= 1 &&
    +values['timeout-seconds'] <= 3600, '--timeout-seconds must be between 1 and 3600');
  build(...positionals, values);
} catch (error) {
  console.error(`Build failed: ${error.message}`);
  process.exitCode = 1;
}
