import Lake
import Lake.Toml
open Lake DSL
open System (FilePath)

private def runtimeOnly := get_config? runtimeOnly
private def resourceProfile := (get_config? resourceProfile).getD "default"

package externalRustViaAeneas where
  buildDir := FilePath.mk s!".lake/build-{Lean.versionString}-{resourceProfile}"

run_cmd
  unless runtimeOnly == some "true" do
    let aeneas := Lean.mkIdent `aeneas
    Lean.Elab.Command.elabCommand (← `(require $aeneas:ident from git
      "https://github.com/AeneasVerif/aeneas.git" @ "2e3d4488280bb8a95411db81019a7854a784861f" / "backends/lean"))

private def invalidateIfMissing (artifact dir : FilePath) (files : Array String) : IO Unit := do
  let trace := artifact.addExtension "trace"
  if (← trace.pathExists) && (← files.anyM (fun (file : String) => return !(← (dir / file).pathExists))) then
    removeFileIfExists trace

private def buildWithInputTrace (out : FilePath) (build : JobM PUnit) : JobM Unit := do
  -- The runner and FFI embed paths whose contents can change without changing the artifact bytes.
  let inputs ← getTrace
  buildFileUnlessUpToDate' out build
  addTrace inputs

target externalRustBuildSupport pkg : FilePath := do
  let dir := pkg.binDir / "external-rust-build"
  let entryScript := dir / "build.cjs"
  let source := pkg.dir / "native"
  let bundled := #["abi.rs", "compiler-sandbox"]
  let inputs ← #["build.cjs", "abi.rs", "compiler-sandbox.c"].mapM (fun (file : String) =>
    inputBinFile (source / file))
  (Job.mixArray inputs).mapM fun _ => do
    addPlatformTrace
    invalidateIfMissing entryScript dir bundled
    buildFileUnlessUpToDate' entryScript do
      IO.FS.createDirAll dir
      proc { cmd := "cc", args := #["-std=c11", "-O2", "-Wall", "-Wextra", "-Werror",
        (source / "compiler-sandbox.c").toString, "-l:libseccomp.so.2", "-o",
        (dir / "compiler-sandbox").toString] }
      copyFile (source / "abi.rs") (dir / "abi.rs")
      copyFile (source / "build.cjs") entryScript
    for file in bundled do
      addTrace (← computeTrace (dir / file))
    return entryScript

lean_exe externalRustBuild where
  root := `ExternalRustBuild
  needs := #[`@/externalRustBuildSupport]

target externalRustRunner pkg : FilePath := do
  let dir := pkg.buildDir / "external-rust-runner"
  let runner := dir / "run.sh"
  let source := pkg.dir / "native"
  let profile := resourceProfile
  let configuredHeaders ← IO.getEnv "NODE_INCLUDE_DIR"
  let node ← IO.Process.output { cmd := "which", args := #["node"] }
  if node.exitCode != 0 then error "externalRustViaAeneas requires Node with memory64 support"
  let node ← IO.FS.realPath node.stdout.trimAscii.toString
  let nodePrefix := node.parent.bind FilePath.parent
  let headers := (configuredHeaders.map FilePath.mk).getD
    (nodePrefix.getD "." / "include" / "node")
  let nodeInput ← inputBinFile node
  let headersInput ← inputDir headers false (fun file => file.extension == some "h")
  let inputs ← #["build_runner.sh", "launch.c", "resource_profile.h", "run.cjs", "sandbox.c"].mapM
    (fun (file : String) => inputBinFile (source / file))
  ((Job.mixArray inputs).mix nodeInput |>.mix headersInput).mapM fun _ => do
    addPlatformTrace
    addPureTrace (profile, node.toString, headers.toString) "external Rust runner configuration"
    let bundled : Array String := #["launch", "node_path", "resource_profile", "run.cjs", "sandbox.node"]
    invalidateIfMissing runner dir bundled
    buildWithInputTrace runner do
      proc {
        cmd := "bash"
        args := #[(source / "build_runner.sh").toString, dir.toString, profile]
        env := #[("EXTERNAL_RUST_NODE", some node.toString), ("NODE_INCLUDE_DIR", some headers.toString)] }
    for file in bundled do
      addTrace (← computeTrace (dir / file))
    return runner

target externalRustObject pkg : FilePath := do
  let source ← inputBinFile (pkg.dir / "native" / "ffi.c")
  let header ← inputBinFile (pkg.dir / "native" / "resource_profile.h")
  let runner ← externalRustRunner.fetch
  let lean ← getLeanInstall
  let profile := resourceProfile
  let dir := pkg.buildDir / "external-rust"
  let out := dir / "ffi.o"
  let inputs := runner.zipWith (sync := true) (fun path _ => path) header
  (inputs.zipWith (sync := true) Prod.mk source).mapM fun (runnerPath, sourcePath) => do
    addLeanTrace
    addPlatformTrace
    addPureTrace profile "external Rust FFI configuration"
    buildWithInputTrace out do
      IO.FS.createDirAll dir
      let escaped := (runnerPath.toString.replace "\\" "\\\\").replace "\"" "\\\""
      if escaped.contains '\n' || escaped.contains '\r' then
        error "ExternalRustViaAeneas requires a runner path without newlines"
      proc { cmd := "cc", args := #["-O2", "-Wall", "-Wextra", "-Werror", "-fPIC",
        "-I" ++ lean.includeDir.toString, "-DAENEAS_WASM_LARGE=" ++ (if profile == "large" then "1" else "0"),
        s!"-DAENEAS_WASM_RUNNER=\"{escaped}\"", "-c", sourcePath.toString,
        "-o", out.toString] }
    return out

target externalRustFFI pkg : Dynlib := do
  let obj ← externalRustObject.fetch
  let out := pkg.leanLibDir / "ffi.so"
  obj.mapM fun obj => do
    buildWithInputTrace out do
      IO.FS.createDirAll pkg.leanLibDir
      proc { cmd := "cc", args := #["-shared", obj.toString, "-o", out.toString] }
    return {path := out, name := "ffi"}

@[default_target]
lean_lib ExternalRustViaAeneas where
  moreLinkLibs := #[`@/externalRustFFI]
  precompileModules := true

@[default_target]
lean_lib GenericCodec

@[default_target]
lean_lib ExternalRustInput where
  precompileModules := true

private structure RustFunction where
  crate : String
  root : Option String
  cargo : Option String
  sourceTree : Option String
  entry : String
  returns : String
  features : Array String
  defaultFeatures : Bool

private def jsonOption [Lean.FromJson α] (json : Lean.Json) (key : String) :
    Except String (Option α) :=
  match json.getObjVal? key with
  | .error _ => pure none
  | .ok value => Lean.fromJson? value

private instance : Lean.FromJson RustFunction where
  fromJson? json := do
    let crate ← json.getObjValAs? String "crate"
    let root ← jsonOption json "root"
    let cargo ← jsonOption json "cargo"
    let sourceTree ← jsonOption json "sourceTree"
    let entry ← json.getObjValAs? String "entry"
    let returns ← (·.getD "bool") <$> jsonOption json "returns"
    let features ← (·.getD #[]) <$> jsonOption json "features"
    let defaultFeatures ← (·.getD true) <$> jsonOption json "defaultFeatures"
    return {crate, root, cargo, sourceTree, entry, returns, features, defaultFeatures}

private def requireToolPath (envName : String) : FetchM FilePath := do
  let some path ← IO.getEnv envName
    | error s!"Set {envName} to the pinned tool path"
  IO.FS.realPath path

private def packagePath (pkg : Package) (path : String) : FetchM FilePath := do
  let file := FilePath.mk path
  if file.isAbsolute || file.components.contains ".." then
    error s!"Expected a relative Rust path under {pkg.dir}, got {path}"
  return pkg.dir / file

private partial def rustSourceFiles (dir : FilePath) : IO (Array FilePath) := do
  let mut files := #[]
  for entry in ← dir.readDir do
    if (← entry.path.metadata).type == .dir then
      if !entry.fileName.startsWith "." && entry.fileName != "target" then
        files := files ++ (← rustSourceFiles entry.path)
    else if entry.path.extension == some "rs" then
      files := files.push entry.path
  return files

private def rustSources (dir : FilePath) : FetchM (Job Unit) := do
  let files := (← rustSourceFiles dir).qsort (toString · < toString ·)
  let inputs ← files.mapM (fun file => inputBinFile file)
  return Job.mixArray inputs

private def rustIdentifier (name : String) : Bool :=
  name.toList.head?.any Char.isLower &&
    name.toList.all (fun c => c.isLower || c.isDigit || c == '_')

private def cargoField (table : Toml.Table) (field : Lean.Name) : Option Toml.Value :=
  Toml.RBDict.find? field table

private def cargoTable (parent : Toml.Table) (field : Lean.Name) : FetchM Toml.Table :=
  match cargoField parent field with
  | none => pure {}
  | some (.table _ table) => pure table
  | _ => error s!"Expected Cargo table [{field}]"

private def cargoString (table : Toml.Table) (field : Lean.Name) (default : String) :
    FetchM String :=
  match cargoField table field with
  | none => pure default
  | some (.string _ value) => pure value
  | _ => error s!"Expected Cargo string field {field}"

private def cargoFeatures (table : Toml.Table) (function : RustFunction) :
    FetchM (Array String) := do
  let mut selected := function.features
  if function.defaultFeatures && (cargoField table `default).isSome then
    selected := selected.push "default"
  let mut resolved := #[]
  -- A feature can be visited once before following its local aliases.
  while let some feature := selected.back? do
    selected := selected.pop
    unless resolved.contains feature do
      let some (.array _ values) := cargoField table (.mkSimple feature)
        | error s!"Expected declared Cargo feature {feature}"
      resolved := resolved.push feature
      for value in values do
        let .string _ name := value
          | error s!"Expected local feature names in Cargo feature {feature}"
        selected := selected.push name
  return resolved.qsort (· < ·)

private def cargoInput (manifest : FilePath) (function : RustFunction) :
    FetchM (FilePath × String × Array String) := do
  let dir := manifest.parent.getD "."
  unless manifest.fileName == some "Cargo.toml" do
    error s!"Expected a Cargo.toml path, got {manifest}"
  let text ← IO.FS.readFile manifest
  let .ok table ← (Toml.loadToml (Lean.Parser.mkInputContext text manifest.toString)).toBaseIO
    | error s!"Invalid Cargo manifest {manifest}"
  let dependencyTables := #[`dependencies, Lean.Name.mkSimple "dev-dependencies",
    Lean.Name.mkSimple "build-dependencies"]
  for key in table.keys do
    unless (#[`package, `lib, `features] ++ dependencyTables).contains key do
      error s!"Unsupported Cargo manifest section {key} in {manifest}"
  for field in dependencyTables do
    unless (← cargoTable table field).isEmpty do
      error s!"Cargo dependencies are unsupported in {manifest}"
  let packageTable ← cargoTable table `package
  let library ← cargoTable table `lib
  match cargoField packageTable `build with
  | none =>
    if ← (dir / "build.rs").pathExists then error s!"Cargo build scripts are unsupported in {manifest}"
  | some (.boolean _ false) => pure ()
  | _ => error s!"Cargo build scripts are unsupported in {manifest}"
  unless library.keys.all (fun key => #[`name, `path].contains key) do
    error s!"Only name and path are supported in the Cargo lib table of {manifest}"
  let packageName ← cargoString packageTable `name ""
  let crate ← cargoString library `name (packageName.replace "-" "_")
  if packageName.isEmpty || crate != function.crate then
    error s!"Expected the Cargo library name {function.crate} in {manifest}"
  let edition ← cargoString packageTable `edition ""
  unless edition == "2021" || edition == "2024" do
    error s!"Expected Cargo edition 2021 or 2024 in {manifest}"
  let root ← cargoString library `path "src/lib.rs"
  let root := FilePath.mk root
  if root.isAbsolute || root.components.contains ".." then
    error s!"Expected a library path relative to {manifest}"
  let features ← cargoFeatures (← cargoTable table `features) function
  return (dir / root, edition, features)

/-- Build the Rust entry points declared in the selected Lake package's rust-functions.json. -/
package_facet externalRustRegistrations pkg : FilePath := do
  let plan := pkg.dir / "rust-functions.json"
  let functions : Array RustFunction ←
    match (Lean.Json.parse (← IO.FS.readFile plan)).bind Lean.fromJson? with
    | .ok functions => pure functions
    | .error reason => error s!"Invalid Rust registration plan {plan}: {reason}"
  let crates := functions.map (·.crate)
  unless crates.all rustIdentifier && crates.toList.eraseDups.length == crates.size do
    error s!"Expected unique lowercase Rust crate identifiers in {plan}"
  let support ← (`@externalRustViaAeneas/externalRustBuildSupport : Target FilePath).fetchIn pkg
  let planInput ← inputTextFile plan
  let charon ← requireToolPath "CHARON"
  let aeneas ← requireToolPath "AENEAS"
  let toolchain ← requireToolPath "RUST_TOOLCHAIN_DIR"
  let sysroot ← IO.getEnv "RUST_WASM_SYSROOT"
  let stdlib := (sysroot.map FilePath.mk |>.getD toolchain) / "lib/rustlib/wasm64-unknown-unknown/lib"
  let stdInputs ← inputDir stdlib false (fun _ => true)
  let executables ← #[charon, charon.withFileName "charon-driver", aeneas,
    toolchain / "bin/rustc"].mapM (fun file => inputBinFile file)
  let tools := stdInputs.mix (Job.mixArray executables)
  let buildDir := pkg.buildDir / "external-rust"
  let registrationJobs ← functions.mapM fun function => do
    let (root, tree, edition, features, cargo) ← match function.root, function.cargo with
      | some root, none =>
        let root ← packagePath pkg root
        let tree ← function.sourceTree.mapM (packagePath pkg)
        pure (root, tree, "2021", function.features, none)
      | none, some cargo =>
        if function.sourceTree.isSome then error "Cargo registrations infer the source tree from Cargo.toml"
        let manifest ← packagePath pkg cargo
        let (root, edition, features) ← cargoInput manifest function
        pure (root, manifest.parent, edition, features, some manifest)
      | _, _ => error "Specify one of root or cargo in a Rust registration"
    let source ← inputBinFile root
    let cargoTrace ← cargo.mapM (fun manifest => inputTextFile manifest)
    let moduleFiles ← tree.mapM rustSources
    let output := buildDir / "RustModels" / function.crate
    let manifest := output / "manifest.json"
    let inputs := (planInput.mix source).mix tools
    let inputs := (moduleFiles.map (inputs.mix ·)).getD inputs
    let inputs := (cargoTrace.map (inputs.mix ·)).getD inputs
    (support.zipWith (fun file _ => file) inputs).mapM fun scriptPath => do
      addPureTrace (charon.toString, aeneas.toString, toolchain.toString, sysroot) "pinned Rust tools"
      invalidateIfMissing manifest output #["Funs.lean", "Types.lean", "Registration.lean", "checker.wasm"]
      buildFileUnlessUpToDate' manifest do
        proc { cmd := "node", args := #[scriptPath.toString, root.toString, output.toString,
          "--crate-name", function.crate, "--entry", function.entry, "--return", function.returns,
          "--edition", edition,
          "--lean-modules", "--lean-prefix", "RustModels", "--charon", charon.toString, "--aeneas", aeneas.toString,
          "--rust-toolchain", toolchain.toString] ++
          (tree.map (fun path => #["--source-tree", path.toString])).getD #[] ++
          (sysroot.map (fun path => #["--sysroot", path])).getD #[] ++
          features.flatMap (fun feature => #["--cfg-feature", feature]) }
      return manifest
  let root := buildDir / "RustModels.lean"
  ((Job.mixArray registrationJobs).mix planInput).mapM fun _ => do
    buildFileUnlessUpToDate' root do
      let modelDir := buildDir / "RustModels"
      IO.FS.createDirAll modelDir
      for existing in ← modelDir.readDir do
        if !crates.contains existing.fileName && (← (existing.path / "manifest.json").pathExists) then
          IO.FS.removeDirAll existing.path
      IO.FS.writeFile root <| "module\n" ++
        String.join (crates.toList.map (fun crate => s!"public import RustModels.{crate}.Registration\n"))
    return root
