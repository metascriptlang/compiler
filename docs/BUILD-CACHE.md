# Compiler cache: how reuse works, its rules and its known limits

What the compiler cache shares between builds, worktrees and jobs, why each boundary is where
it is, and what is measured to be wrong today. Source owns the details; this file owns the
rules, the reasons and the measurements.

## Two layers

| Layer | Where | Who shares it |
|---|---|---|
| Local project cache | `out/debug/.cache` or `out/release/.cache` under the working directory, unless a root is chosen (see Controls) | one working directory, one job |
| Global store | `$HOME/.metascript/cache/` (`USERPROFILE` on Windows) unless a root is chosen: `store/`, `headers/`, `prelude/`, `stdunit/`, `stamps/`, `cc/`, `build/` | every worktree and job that resolves the same root |

The local cache holds per-file fingerprints, emitted C, objects and link records for one tree.
The global store holds native objects keyed by content, header records and the prelude pack, so
a second worktree restores what the first compiled instead of compiling it again.

Restore and publish copy an object with std `copyFile`, which clones it where the filesystem can
(`clonefile` on APFS, `FICLONE` on Linux filesystems with reflinks) and copies the bytes elsewhere.
A clone is copy-on-write, so a later write to either file never reaches the other; a hard link
would share one file, and a compiler that rewrites its output in place would change the stored
object under every tree. Measured 2026-10-30 with a 500 MB file: macOS APFS 1 ms cloned against
1424 ms copied by the compiler before; the gate host `oci-u` is ext4, has no reflinks and copies
(50 MB in 42 ms).

Code: `src/utils/cachePaths.ms` (`localCacheDir`, `globalCacheRoot`: the one place a root is
resolved), `src/compiler/options.ms` (`applyCacheConfig`), `src/compiler/cache.ms` (`initCache`, `objectStoreKey`,
`nativeStoreSource`, `moduleStoreSource`, `storeManifest`, `restoreModuleObject`,
`publishToStore`, `collectGlobalCache`), `src/utils/stampDirs.ms` (`collectStaleEntries`,
`markUsed`), `src/checker/preludePack.ms` (`packBase`, `packRoot`).
Package downloads in `$HOME/.metascript/cache/extracted` belong to the package manager
(`src/compiler/package/cache.ms`), and `$HOME/.metascript/cache/gate-results` belonged to the
deleted `tools/gate.sh` (`RESULTS`, corpus passes a gate recorded for its `--select`); no tool of the
tree reads it now;
neither is part of the compiler cache, and neither moves with a chosen global root. `objects/` is
written by older compilers only, and `gate-ctl` by gates before the records.

## What a worktree reuses from another

- **Generated modules** are keyed by the emitted C content (`moduleStoreSource`), so the same
  module compiled in another worktree is restored even though its path differs.
- **Native sources** (`@compile` C files) are keyed by their absolute path plus content
  (`nativeStoreSource`), so a C file is reused only by a build that names the same absolute
  path. Two worktrees each holding a copy of a C file compile it once each.
- **The prelude pack** is shared by every compiler build that reads the same pack format; a
  foreign compiler stamp is a miss, never a deletion. See §The prelude pack for its key and
  what it must hold.
- **Two checkouts of one tree** emit the same C: module, instance and type names are rooted
  (`rootedModuleKey`, `src/codegen/c/names.ms`), so no absolute path reaches a name. Measured on
  rtx (2026-12-01, tree `a20a06711ba` built by the candidate, self-build `--emit=c`, 623 modules,
  at `/tmp/pm2/a` and `/tmp/pm2/bb/cc/dd`): without `--trimpath` 461 of 623 files differ and
  every difference is a `#line` line (0 differ once those lines are dropped); with `--trimpath`
  0 of 623 differ. One checkout built twice is byte-identical. Pinned by
  `src/test/c/pathIndependence.ms`. The lowered units (`MSC_LOWER_UNITS`) are not path
  independent: their file name, header and claim names carry the absolute module path, so a unit
  written at one path misses at another (read from `src/compiler/transam/lowered.ms`, not yet run).
- **A restored object is the object a cold build in that directory writes.** Measured on rtx
  (2026-12-02, host msc `ef8b28e0fdf`, a two-module project built at `a/`, then at `bb/cc` through
  the same `--global-cache-dir`, then cold at `bb/cc` through a fresh one, objects compared by stem
  with `cmp`): in the default debug build 48 of 55 restored objects differed from the cold ones and
  every difference was one string, the directory of the first build (`DW_AT_comp_dir`, the compile
  directory clang records under `-g`); two cold builds at one path were byte-equal (105 of 105), so
  nothing else varied. With `--trimpath` 53 of 53 were equal (the prefix map covers the directory) and
  with `--release` 55 of 55 (no `-g`). The store key held no directory because it drops `-I` paths and
  roots are tokenised only under `--trimpath`. A debug object key now names the compile directory
  as the build's prefix maps map it, or by the `-fdebug-compilation-dir` value (`compileDirKey`, `src/compiler/cc.ms`),
  so a debug build at another path compiles its std and runtime objects again instead of restoring
  ones that name another checkout; `--trimpath` keeps sharing them. Pinned by
  `src/test/c/debugRestoreEqualsCold.ms` (Linux only): red on `ef8b28e0fdf` (debug test fails, release
  passes), 2 of 2 green on the candidate, and `trimpathLinkReuse.ms` still 3 of 3. Not measured: the
  cost of the lost cross-directory sharing in a debug build (the 23 to 0 native sources of
  [BUILD-PERF.md](BUILD-PERF.md) "Measured 2026-10-08" no longer holds for a debug build at another path), macOS and Windows objects (a Windows run at
  `d87` showed the same name-only differences in a first, unsound comparison and was not repeated),
  and whether the linked-image restore differs once the objects are equal (no debug image restored
  at another path in these runs: `linkRestored=0`). The Zig cache keys a C object by its source
  through path prefixes and the argument list, and its `cc` invocation sets no compile directory
  (`src/Compilation.zig` `updateCObject`, commit `16d31ceed5`), so the reference has the same gap and
  gives no mechanism to follow; rustc and Go remap by opt-in flag, which is `--trimpath` here.
  The first form of that key returned no directory whenever any prefix map was present, though
  `--trimpath` maps only the project root. Measured on rtx (2026-12-07, host msc `b0f951fdd31`,
  `src/test/c/restoredObjectCompileDir.ms`): under `--trimpath` with the build started from a directory
  outside the root, the program restored through the store differed from the cold build in 826559
  bytes, and from a directory inside the root in 768061; on the candidate both are 0 bytes
  (`strings` diff empty) and the pin passes, as do `debugRestoreEqualsCold.ms`, `trimpathLinkReuse.ms`
  and the concurrent-publish check with its native group started outside the root (6 rounds, 0
  failures). The key follows the reference's rule: it applies the debug prefix maps to the cwd
  before hashing it and hashes a fixed compilation directory as given. Not measured: macOS and
  Windows, and the cost of the lost sharing between directories no map covers.

- **A build graph command** (`systemCommand`, `writeFiles` in `build.ms`) is keyed by its tool,
  its arguments and the content of its inputs, each input path relative to the project root
  (`runCommand`, `src/compiler/build/execute.ms`), so a copy of the project at another path
  reuses its output from `build/o/`. The inputs a depfile names are recorded relative to the root
  too and checked in the reusing tree, not in the tree that ran the command
  (`src/test/projectConfigCommands.ms`, "a copy of the project reuses …").
- **A build graph executable** is keyed with its project root unless it is built with `--trimpath`
  (`executable({ trimpath: true })`; `isTrimpath`, `runCompile` in `src/compiler/build/execute.ms`),
  because without it the objects and the image name the directory they were built in. A
  `--trimpath` executable is keyed by its sources (each path relative to the root), flags and
  compiler, so a copy of the project at another path restores it. `tools/build/compiler.ms` does not
  build its compilers that way yet: a host `msc` older than this option cannot read it. Measured on rtx
  (2026-12-11, candidate `--danger --lto=off`, `src/test/projectConfigCommands.ms`
  `executableRootChecks`): a small executable, debug and ReleaseFast, built at `rootOne` is
  `reused` at `rootTwo/deeper` through one global store and the two files are equal byte for byte;
  the same executable without `trimpath` is built again; the cases fail on the host `msc` without
  the option. Not measured: the whole compiler restored at a second path (its second `msc` node
  time), independent builds of it equal at two roots, macOS and Windows. Other measurements in
  [PACKAGE.md](PACKAGE.md) "Reuse".
- **A linked image** is stored under `build/` keyed by its objects and link flags
  (`linkStoreKey`, `src/compiler/cache.ms`) and restored when the same tree lost `out/`
  ("(link restored)"). Without `--trimpath` another path never hits it: its objects name the
  directory they were built in. With `--trimpath` (since 53586efd2bb) the project and `_dispatch`
  objects are byte-equal at two paths and name neither directory, so a second checkout through the
  same global store restores the linked image. The pin is `src/test/c/trimpathLinkReuse.ms` (Linux
  only): "under --trimpath the second checkout restores the linked image" asserts the second
  build prints `restored the linked image from the store`, the next test compares the objects with
  `cmp` and `grep -F` for the directory, and the control builds without the flag and asserts an
  object still names its directory. An earlier measurement on rtx (2026-12-01, before the fix) had
  restored the image in neither mode at another directory. The pin passed on rtx (2026-12-01,
  candidate of `aa9823b7176`): 3 tests in 26 s.

Measured on installed v0.3.2 (tree `5d2c1980d`, macOS arm64, Apple clang 21, fresh `HOME` and
local caches): a second root building `console.log(42)` with the first root's global store
compiled 0 native sources instead of 23; a test run with a new local cache compiled 49
generated files and restored all 97 native objects. Table and commands:
[BUILD-PERF.md](BUILD-PERF.md) "Measured 2026-10-08".

## Rules

- **One job, one local cache.** Never point two concurrent jobs at one `MSC_CACHE_DIR` or one
  `out/`, and never copy another job's `out/`: the local cache is a mutable record of one tree,
  and two writers race on it (two `msc test` in the same tree already do, see
  [TESTING.md](TESTING.md)). Share through the global store instead; it is keyed by content.
- **Do not wipe `out/` or the global store to get a clean run.** Wiping re-pays every native
  compile and triggers the cold-build link race. For a cold measurement, give the job a fresh
  `MSC_CACHE_DIR` and a fresh `HOME` (or `MSC_NO_GLOBAL_CACHE=1`); that leaves everyone
  else's cache alone.
- **A miss is not a bug to optimize away.** Path, compiler and support trees, target, memory
  mode, flags and header resolution are in the key because a hit across them could produce a
  different program. Removing one of them from a key needs a measurement that output stays
  identical across it.
- **A host build is keyed by this machine's CPU.** A build through the bundle that names no target
  compiles with `-march=native` (`-mcpu=native` on arm64), a text that is the same on two machines, so
  `selectNativeToolchain` adds `-DMSC_HOST_CPU_<digest>`, a digest of what clang reads to resolve
  `native` (`src/compiler/hostCpu.ms`, `hostCpuSignature`), and every key the flags reach changes with
  the CPU. Without it a cache restored on another CPU model (a CI cache, a home directory moved to
  another machine) would link objects that CPU may not run. Measured 2026-11-13 from the `-D` in the
  cc1 lines of `hello.ms` (`CC_PRINT_OPTIONS`): rtx `428fc0ec74eb7a7b` (`znver5`), d87
  `1655ae3e0c377ad2` (`skylake`), m1m `2865d2307a45c0d3` (`apple-m1`), each the same in a debug, a
  release and a `--passC` build; a build naming `--cpu` or `--abi=musl` carries none. Not covered:
  `--cc=zig`, which detects the host CPU itself and gets no marker, and a `-march=native` an author
  passes to another compiler through `--passC`. Not measured: a store actually restored across two
  machines.
- **A hit is only as correct as its recorded inputs.** A header that appears later is an input
  only through a literal `__has_include` name; see below.
- **A lowered unit that does not fit is a miss, not an error.** `MSC_LOWER_UNITS_MODE` has one
  value, `rw`, and any other is an error naming it. A unit that is missing, unreadable, fails its
  seal or names another format, module, source, config or compiler is a counted miss of its module.
  A compile-time input that changed (an env variable, a `define()`, a file read, a process run)
  changes the module's checked tree, which every `rw` build checks again and hashes into the unit's
  key; the IC cases `comptimeEnvRead`, `comptimeProcessRun` and `comptimeDefineWatch` pin it.

## The std unit

The modules every program loads first (the std prelude closure, 84 on a hello world) are checked
once per compiler, std tree and configuration, and later processes load that result instead of
checking them again, as an upstream crate's metadata is compiled once and read by every crate that
uses it. The unit is one file, `stdunit/<format>/<hash>.su` in the global store, holding the
checked trees, every symbol, type and context those checks made, and the process-wide tables they
filled; the hash only names the file, and the full key text in its header is compared exactly.

- **Key**: the compiler binary, the source text of every module the unit checked, the std path, backend,
  resolver search paths and aliases, target, memory mode, strict null checks, app mode, the define
  table (which holds the `build.ms` directory when there is one, so such a project has its own
  unit), global imports, module passes, the compiler and package name roots, and the prelude module
  list with each module's rooted name. The project root is not in the key: it names only modules
  outside the compiler and package roots, and a prelude module there brings its rooted name and
  source hash. Programs without a `build.ms` in any directory share one unit. A file the prelude
  does not read (a runtime C header, `vendor/`) does not change the key, so the key no longer walks
  the support trees: on RTX, 2026-11-10, keying a hello check took 8.0 ms before and 0.3 ms after
  (5 runs each), and 478 ms before on d87 Windows (not remeasured there).
- **Collected** by age: a unit no build loaded or wrote for 24 hours is removed by
  `collectGlobalCache` (§Collection); a load refreshes the unit's age through `markUsed`.
- **Written** only by a one-shot `msc build` or `msc check` in a fresh process whose prelude checked
  without an error or warning, ran no macro or compile-time code, read no file at compile time and
  left no check in flight; anything else is a counted refusal named on the `stdUnit:` line of
  `--time`. A watch session (`msc build --watch`, `--hcr`) loads it on its first build and never
  writes it, so the unit it finds is one a one-shot build with the same options wrote; an LSP
  session and an embedded interpreter neither write nor load it. A prelude module edited under a
  watch session rebuilds the session from scratch (`watch: rebuilding from scratch: <module> of
  the prelude changed`), with or without a unit: before 2026-11-12 that build failed with errors a
  cold build of the same sources does not report.
- **Loaded** whole into fresh objects before anything is applied, so a torn, foreign or mismatched
  file is a counted miss and the build checks std from source and writes the unit again.
- **Every field has a role**: the row codec and the unit declare a role for every field of
  `Symbol`, `Type`, `Node`, `CheckerContext` and the classes they reach, typed
  `{ [K in keyof T]-?: FieldRole }`, so a field added without one does not compile.

Verified with `MSC_IC_VERIFY=1`, which builds the same sources cold in a child process and compares
every C unit and diagnostic. RTX Linux, 2026-11-09, candidate `def04849e61`: every single-file
corpus program in one project, 2172 builds, 2167 loading the unit, `verify-differs=0`
(the 5 others stop before the check; one, `derivedClassArgumentIsOneInstance`, fails the same way
on `main`); the compiler itself, unit written then loaded, both `verify: 507 C units and 461
diagnostics equal a cold build`. `src/test/ic/run.ms` check `stdUnit` pins writing, loading, a torn
file, a foreign key, two directories without a `build.ms` sharing one unit, a runtime file added
beside a copied compiler (hit) and an edited prelude module (miss), the off switch, a watch session
that loads the unit and stays warm after a body edit, and a prelude module edited under that session.
RTX Linux, 2026-11-12, a candidate of `5289f2340c37`: the 22 cases of `src/test/ic/cases/` with the
global cache on for their warm sessions and a unit written by a one-shot `--hcr` build: 22 sessions
loaded it, every step equal to its cold build, 30 `verify` verdicts equal, and the same 5 rebuilds
from scratch as without the unit.
RTX Linux, 2026-11-10, a candidate of `aca9dd8f231` with the project root out of the key: every
10th single-file corpus program, each in its own directory, 220 builds wrote 1 unit and all 220
loaded it, 219 `verify` equal; `numberTextComptime` fails its cold build whenever std is checked from
source, with or without the unit (inbox `2026-10-31-raiser-prelude-function-reads-a-field-from-a-w-register`).

Measured on the same host, which was shared and noisy (medians of 5): `msc check` of a hello world
347 ms without the unit, 248 ms with it; `msc build --emit=c` of it 1090 ms and 962 ms
(`MSC_FLOWS` total); `msc check src/index.ms` 8309 ms and 8054 ms, within noise. Loading costs
110 to 230 ms of a 12 MB file, most of it linking 106k checked nodes (`MSC_STD_UNIT_PHASES=1`
prints the split), so a hit still pays about 0.4 of the std check. Not measured: macOS, Windows,
a quiet host.

The first build of a watch session (`msc build main.ms --hcr --watch-replay`, a two-line program,
3 runs each, 2026-11-12): graph load and check 1454 to 1515 ms without the unit and 490 to 633 ms
with it on RTX under load, the whole build 5.3 to 5.7 s and 4.3 to 4.9 s; on d87 Windows 1904 to
1924 ms and 1060 to 1070 ms, the whole build 4.5 s and 3.7 s. A later build of the session is
unchanged (it never checked std again).

Code: `src/checker/stdUnit.ms` (`stdUnitKeyText`, `writeStdUnit`, `loadStdUnit`, `applyStdUnit`),
`src/checker/rowCodec.ms` (`RowWriter`, `RowReader`, the field-role tables),
`src/checker/orchestrator.ms` (`planStdUnit`, `writeUnitAfterPrelude`).

## The prelude pack

Each prelude a process checks on its own (the Raiser's `.rms` prelude the macro evaluator runs
from; the build backend's for a check with no module graph, as the language server makes, or with
extra global imports) is stored as one pack, `prelude/<format>/<key>.pk`. A graph build never
reads or writes the build backend's pack, because its graph already holds the prelude modules and
the std unit holds their check (§Who reads the pack).

The file name hashes
the std path, backend extension, global imports, the define table and the compiler binary's
hash (`preludePackKey`); the first line inside holds the binary's hash and the content hash of
the whole std tree (`preludePackStamp`, from `compilerStamp` and `stdTreeStamp`), and a pack
whose line differs is a miss. Two compilers with different binaries or different std trees
never read each other's pack.

A pack's rows name a module under `dirname(stdPath)`, the root of its key's own std path
(`//S/std/…`), and any other module by its absolute path, so a pack written by one process reads
in any other process with the same key (`stdModuleNameRoots`). Format `MSPK15` named them under
the module-name roots the process's last compile had set, which are not in the key. The race
this caused: the gate runs one handoff test binary as 12 shards on one pack key. The shard
holding `vmLoopLimitPerCompile.ms` compiled with roots set and wrote the Raiser prelude's pack
with `//S/` rows. A shard compiling through `compileProjectToCWithStd`, which sets no roots,
then read that pack and threw at `resolvePortableModulePath` (`a stored row names
//S/std/core/system/index.ms, but this build has no root for it`). The Raiser prelude stayed in
its building state, so every later `@comptime` in that shard failed too: 154 new handoff reds in
gate `q1217091554-rtx` (2026-12-17). Reproduced on rtx with main `41c92152155c`'s handoff binary,
a fresh store per case: shard 0 alone, 163 passed; shard 2 then shard 0 on one store, 102 passed
and 61 failed. With `MSPK16`, on rtx, the same sequence: shard 2, 322 passed, and shard 0, 163 passed.
The pin is `checker/preludePack.ms` "a pack written after a compile set the module-name roots
reads in a process that set none", and its twin for a writer under another root.

A pack must hold every table the fresh check leaves in its context, because the evaluator adds
std modules to a loaded prelude later (`loadPreludeStdModule`, a macro body calling
`std/fs readFileBytes` on `--target=js`), and such a module resolves its imports through the
prelude's export registry. Format `MSPK13` held no export registry, so the late module checked
its imports of prelude modules against an empty one: the second `msc check` of a JS program
whose macro calls `readFileBytes`, on the same global cache, failed with `the Raiser tier of
std/fs declares 'readFileBytes' as (string) => Result<<inferring>, IoError>`, while the first
passed. The installed msc (`746ddd7bf0c`) fails that way with itself alone; an alternate
compiler is not needed. `MSPK14` stores each export registry entry (`Z` rows) and rebuilds it on
load. The inbox card `2026-11-22-a-candidate-msc-reads-a-raiser-entry-the-installed-msc-wrote-in-the-shared-global-cache.md`
blamed a store entry keyed without the compiler or std identity; no such entry was found.

Measured on rtx Linux, 2026-11-22, host msc `746ddd7bf0c` (A) and a candidate of this tree (C),
`msc check main.ms` with a fresh `MSC_CACHE_DIR` per run and one fresh `HOME` per sequence:

| Sequence on one global cache | `--target=js` | `--target=c` |
|---|---|---|
| A, A | OK 1376 ms, then the error above in 137 ms | OK 1996 ms, OK 365 ms |
| C, C, C | OK 1270 ms, OK 138 ms, OK 138 ms | OK 2020 ms, OK 352 ms, OK 353 ms |
| C, B, C, B and B, C, B, C | every run OK; each compiler's first run cold (1251 to 1310 ms), later ones warm (136 to 142 ms) | the same (2023 to 2087 ms cold, 324 to 341 ms warm) |

B is the candidate binary beside a copy of std whose `readFileBytes` takes a second parameter in
all three tiers, so B and C share the compiler stamp and differ only in std; each missed the
other's packs and wrote its own (6 files in `MSPK14` after the C/B sequence). The pin is
`src/test/handoff/preludePackParity.ms`: the export registry read back equals the fresh one, and
`std/fs` loaded into a read-back `.rms` prelude gives `readFileBytes` the type it has after the
fresh check. On d87 Windows, 2026-11-22, a candidate of this tree: 3 of 3 pass; with the `MSPK13`
reader put back, 2 fail (`row count 5812 against 3422`; `after the pack: (string) =>
Result<<inferring>, IoError>, after the fresh check: (string) => Result<Buffer, IoError>`). Not measured: macOS,
Windows, Void's program on the candidate (it reproduced on this Mac with candidate
`20c2fd8fa6d` alone, 2026-11-22), and the std unit, which does not hold the Raiser prelude.

### Who reads the pack

Measured on rtx Linux, 2026-11-30, host msc `8c8e59c52f5` (the tree's installed compiler), load
average about 19 (shared, noisy), `msc build <file> --emit=c --time` or `msc check`, a fresh global
store and local cache per project, `MSC_NO_PRELUDE_PACK=1` and `MSC_NO_STD_UNIT=1` as the switches
(script `preludeMeasure.sh` of the `cache-reuse-prelude` tree, 3 runs each; medians, ms):

| Project, store warm | `preludeMods` (graph load of std) | `.pk` | std unit load | check |
|---|---|---|---|---|
| hello, both on | 6 | not read | 333 to 385 | 4 |
| hello, pack off | 170 | not read | 250 to 460 | 4 |
| hello, unit off | 7 | not read | none | 625 |
| 50 modules, both on / pack off | 5 / 101 | not read | 255 / 262 | 8 / 10 |
| a program with `@comptime`, both on | 4 | hit, load 58 | 241 to 267 | 66 |
| the same, pack off | 108 | none (fresh check) | 256 to 278 | 181 |
| the same, unit off | 6 | hit, load 50 to 102 | none | 645 to 1388 |
| `msc check src/index.ms`, both on / pack off | 497 / 620 | hit, load 54 to 61 / none | 247 / 244 to 394 | 8714 / 8987 to 14497 |

So with the std unit warm the pack was worth the graph seed (95 to 165 ms a build, every build; replaced by §Import records) and,
in a build that runs compile-time code, the Raiser prelude (about 110 ms). The unit is worth
little on a hello world (graph load and check 517 to 810 ms with it and the pack off, 644 to 659
with neither) and 1 to 3 s on the compiler (11434 to 14044 ms unit off, 10529 to 10672 warm). The unit does not replace the pack in those two flows: it is keyed
from the graph, which the seed exists to build, and it is written only by a process whose prelude
ran no compile-time code, so it never holds the Raiser prelude. A cold store pays the pack's key
(`stdTreeStamp`, 118 ms on a hello world, 318 ms on the compiler) on top of the check, where the
unit's key costs 0.3 ms. Not measured: the language server and extra global imports (read from
`transam/index.ms` `dbPrelude` and `orchestrator.ms` `checkModuleGraph`), macOS, Windows.

### Why the unit does not hold the Raiser prelude

Measured on rtx Linux, 2026-12-01, candidate of `aa9823b7176` (4 warm runs each, load 8 to 10,
throwaway scripts, not kept, medians): a build with
`@comptime` or a `build.ms` module pass checks 56 ms after the engine's `.rms` prelude loads from the
pack (load 50 ms) and 150 ms with `MSC_NO_PRELUDE_PACK=1` (a fresh check of that prelude); the std unit
of the build's own `.cms` prelude loads in 235 ms. `msc lsp` with `initialize` and one `didOpen`
(installed `8c8e59c52`): publish 125 ms with a pack hit, 320 ms on a miss, 740 ms on the first run
(which writes the pack). A graph build with no compile-time code never reads the pack (hello: pack
`hit=0`, unit load 260 ms). So a unit holding the `.rms` closure would load in about the unit's
rate, not the pack's, and the two flows above would be slower than today.

The unit also cannot hold a second closure as written: `applyStdUnit` replays into the process's
own tables (identifier cache names, item module ids numbered from 0 and compared by
`moduleItemId`, the Maybe cache, union variants, defaults, hooks, held-beyond, ops, link state,
dispatch and export registries), and `planStdUnit` plans nothing in a process that already ran a
graph check (`processFreshness`), which is the state in which the engine builds its prelude. The
pack holds the engine's world apart (its own `IdentCache`, its own dispatch registry, and capture and
replay of constructor routines, dispatch and union variants). Not measured: macOS, Windows.

Code: `src/checker/preludePack.ms` (`preludePackKey`, `preludePackStamp`, `writePreludePack`,
`tryLoadPreludePack`), `src/checker/checkPass.ms` (`buildPreludeUnderDefines`,
`loadPreludeStdModule`).

## Module segments (opt-in)

`MSC_SEGMENTS=1` enables process-boundary replay beyond the std unit. Code and refusal policy:
`src/checker/moduleSegment.ms` (`GraphSegments`, `importsReady`, `writeGroup`), with canonical
symbol/type identity in `src/checker/rowCodec.ms` (`HomeTable`, `homeSymbols`).

Constructor variants cannot all share declaration-home naming: a retained std unit contained a
caller-minted Buffer variant whose raw declaration key collided with a signature minted at home.
The home-aligned variant refusal is repaired without admitting that collision. Buffer/Number
cold comparisons, caller/generic controls, native execution and self-host receipts are recorded in
[TESTING.md, Constructor home identity and Buffer reuse](TESTING.md#edit-loop-check-costs).
Caller-minted variants remain conservative misses; this is not universal constructor persistence.

A matching key/header does not establish valid object rows: changing one BooleanLiteral payload
byte from `1` to `2`, without changing the header or length, produced a restored program printing
`false` instead of cold `true`. After the scalar repair, C and JS both miss, rewrite the segment,
print `true`, and restore the repaired segment on the following no-op. The native contract is
`src/test/handoff/artifactScalarFields.ms`; measurements and receipts are in
[TESTING.md, Malformed object-row scalar replay](TESTING.md#edit-loop-check-costs).
This proves the tested scalar-grammar/width boundary, not whole-artifact integrity. A later
byte-preserving change from `1` to the valid boolean token `0` still restored **1** module and
printed `false` on both C and JS, while cold printed `true`; JS emission also differed from cold.
The focused framing check now rejects that mutation on both backends. See `publishRows` and
`checkedRowPayload` in `src/utils/stampDirs.ms`, used by both disk loaders before object decoding;
the serialized row/identity/ownership guards are unchanged.

The output-integrity algorithm follows Go 1.22.2, commit
`dddf0ae40fa0c1223aba191d73a44425a08e1035`, `src/cmd/go/internal/cache/cache.go`
`GetBytes` (line 283): recompute SHA-256 and turn a mismatch into a miss. The local hash-memo
footer idiom is in `src/compiler/cache.ms` (`readSealed`/`writeSealed`). The tracked framing
fixture retains the original cold-byte and diagnostic oracle; a re-sealed malformed boolean
still misses at the object-row guard. Commands, code tree and measured limits are recorded in
[TESTING.md](TESTING.md#edit-loop-check-costs).

A digest detects an altered payload with an unchanged seal, not an authorized writer producing
wrong data or an attacker recomputing the seal. It does not establish input-key completeness,
determinism, concurrent publication, self-host/corpus coverage or a speed gain. User-module K2
remains opt-in; this focused proof is not default-on or full K2 certification.

The current sealed-row compiler consumer passed two complete cold comparisons (572 C units,
611 diagnostics each), then a native self-build/source-check chain. The warm replay restored
272 modules, wrote none and kept 192; five engine refusals remained. The same-path/host manifests
and sealed-byte accounting were checked. Measurements and exclusions: [TESTING.md, Current
sealed-row large graph and native self-host](TESTING.md#edit-loop-check-costs). This is not a
cross-path/host, concurrent-writer, full-suite or speed verdict.

A separate bounded two-writer sample (`src/test/ic/run.ms`, `artifactWriters`) passed on RTX
Linux with two admitted CPUs. For one absolute fixture project, both writers attempted the
same unit key; one unit and two module keys remained. Their outputs and the final reader's
outputs matched the cache-off cold build: 14 C files or one JS file, with the existing ordered
diagnostic oracle; the JS also printed `true`. The reader restored both modules, wrote none
and hit the unit; independent host-side hashing verified all six stored seals across C/JS.
Commands, checked tree and costs are in [TESTING.md](TESTING.md#edit-loop-check-costs).
This sample starts both children before draining, but does not force publication-critical-section
overlap or certify arbitrary torn reads, other hosts/paths, full-suite coverage or speed.

Why allow a checked dependency at all: losing one artifact need not invalidate an unchanged
importer's result. The `checkedGroup` fixture evicts one member of a safe import cycle, checks
both members, then restores its importer; C and JS bytes equal cold. Why keep eligibility
transitive: `checkedInputs` changes an external fold input through an otherwise serializable
intermediate module. It restores no importer; an unsafe-homing mutant restores one and produces
C different from cold. Artifact presence alone is not evidence of equal dependency results.
A check that ran a macro or a fold is stored like any other when it read no file, variable or process at compile time and called no host function outside the pure set: the expansion is in the stored tree and the bodies the run entered are recorded inputs (`segmentMacroExpansion`; the compiler's own check restored 496 modules, up from 490, and `MSC_IC_VERIFY=1` found 672 C units and 674 diagnostics equal a cold build, rtx 2026-12-10). One that reads a file, a variable, a define or a process, asks the clock, or mints constructor variants is still refused by name; no engine state is persisted.

A capture window is not necessarily the owner of every routine it creates: collecting another
member's exports within an import cycle can mint that member's enum stringifier. `enumInCycle`
varies both entry orders and requires complete replay after each no-op. The original cross-member
case emitted correct cold-equivalent C but restored only one of three modules because nobody
serialized the stringifier definition. Ownership is resolved in `writeGroup`, not inferred from
the window that happened to observe registration. Reference: Nim `15dd34468`,
`compiler/modulegraphs.nim` (`setToStringProc`), stamps the generated routine's owning module.
Measurements and exclusions are in [TESTING.md, Edit-loop check costs](TESTING.md#edit-loop-check-costs).

Reference anchors: Nim `15dd34468`, `compiler/modulegraphs.nim` (`getModule`) and
`compiler/pipelines.nim` (`compilePipelineModule`), retain module identity before NIF loading; Rust `1e166996026`,
`compiler/rustc_middle/src/dep_graph/graph.rs` (`try_mark_previous_green`), does not propagate
green through a red dependency. Measurements, source fingerprints, tested scope and exclusions:
[TESTING.md, Checked-dependency segment pins](TESTING.md#edit-loop-check-costs).
No default-on, concurrent-writer, whole-corpus or controlled speed claim follows from these pins.

## Payload seals

A store entry is checked against a digest of its payload before it is used, so a payload that
changed after it was published (a flipped byte, a truncation, a file another writer replaced)
with its framing intact is a miss, never a hit. Text records are published through
`publishRows` and read through `checkedRowPayload` (`src/utils/stampDirs.ms`): the record ends
with `\nH\t<sha256 of the rest>`, and a record whose digest does not match is refused before it
is parsed. A binary payload is bound by the content digest (`hashFileContent`, a 64-bit content
hash and the byte length) recorded beside it, the digest the local `.cfp`/`.fp` records already
use.

| Store | Seal | A damaged payload | Pin |
|---|---|---|---|
| Std unit `.su`, segments `.seg`, lowered units | `publishRows` | counted miss on the `stdUnit:` / `segments:` line; units `load` refuses by name | `handoff/artifactIntegrity.ms`, `c/unitIntegrity.ms` |
| Global object store `store/<key>/<stem>.m` + `.o` | `.m` sealed by `publishRows` and carries `o<TAB><digest>` of the `.o`; the copy restored into the local cache is hashed before it is renamed in, and that digest becomes its `.cfp`/`.fp` record | counted miss `store manifest does not match its seal` or `stored object does not match its digest` on the `objectCache:` line; the recompiled object is published over it | `c/storeSeal.ms` (flip, truncate) |
| Linked image `build/o/<digest>/image` | the directory is named by the digest of the stored image; restore hashes the image first | linked again; the damaged directory is removed so the next link publishes a good one | `c/storeSeal.ms` (Linux) |
| Header modules and import records `headers/<stamp>/<key>.hi` | `publishRows` | a header module is translated again; an import record is a `corrupt` miss on the `graphLoad:` line; both are rewritten | `c/storeSeal.ms`, `compiler/cache.ms` "header cache: an output changed …" |
| Prelude pack `prelude/MSPK16/<key>.pk` | `publishRows`, checked after the stamp line matches | `preludePack: hit=0`, checked from source and written again | `c/storeSeal.ms`, `checker/preludePack.ms` "a pack whose rows changed …" |
| Build-graph step outputs `build/o/<digest>/` | the directory is named by the tree hash of its files (`treeHash`); a hit hashes the tree again (`storedStep`) and compares it with the name, so a flipped byte, a truncation, a missing file and an extra file all differ | counted miss `stepStore: <step>: stored output does not match its digest, running again (damaged=N)`; the directory is removed and the step runs and publishes over it | `c/stepSeal.ms` (flip, truncate, delete, add) |
| Local object cache `.o` + `.cfp`/`.fp` | size and mtime, else the content digest (`objectHolds`) | counted miss `object content changed since it was compiled` | `c/objectIntegrity.ms` |

The reference model differs by store. A mainstream build cache recomputes SHA-256 of a cached
blob on read and turns a mismatch into a miss (Go, see §Module segments); Zig's `Cache.zig`
(`16d31ceed5`, lines 575-587, `setStatChanged`) trusts a recorded file by size, inode and mtime
and hashes it again only when they moved, and trusts its `o/<digest>` outputs; rustc
(`1e166996026`, `rustc_incremental/src/persist/file_format.rs` 134-160 and `load.rs` 64-78)
checks a magic, a format version and the compiler version, then only that each work product
file exists. The seals above go further than Zig and rustc on purpose: an entry here is shared
across worktrees, jobs and compilers through one global root, so a damaged payload must cost a
miss, not a wrong program.

### Lowered unit files: the head, the node file, and the late miss

A stage-T unit (`.lt`) and an analysed unit (`.a`, with its decision file `.am`) keep their node
rows apart. The head holds every other row and one marker row `V<TAB>count<TAB>digest` where the
node rows stood (a unit with no node rows has no marker); the node rows are the file
`<sha256 of the rows>.ln` in the same directory, published (temp file and rename) before the head
that names it. The `.a` and `.am` heads also carry `V<TAB>digest`, so the decision, the head and the
node file chain by digest. The unit key is unchanged. `src/compiler/transam/lowered.ms`
(`splitNodes`, `readNodeText`, `joinNodes`), `src/checker/rowCodec.ms` (`materializeNodesFrom`).

- **A hit reads and seals the head only.** The node file is not read, and so not verified, until a
  tree of the unit is decoded (the emit of a module whose stored C record is not taken, an `@inline`
  copy, an analysis of a module whose T unit loaded but whose analysed unit did not). Then the file
  is read and checked before any row is decoded: its own seal, and the digest in its name and in the
  head, so a damaged, truncated, missing or another write's file is refused.
  Measured (rtx, load 12, small program, reuse-mode leaf edit, `MSC_FLOWS`): `t.file.bytes`
  21469022 + `a.file.bytes` 30211774 + `am.file.bytes` 7354909 read, no `n.file.bytes`, against
  68.8 MB + 72.1 MB before (P2 census of the same program); `c/unitIntegrity.ms` "a reuse-mode edit
  build reads under half of its unit bytes and no node file" is red on the tree before
  ("159479531 bytes read of 164865067 stored").
- **A node file that fails when its tree is decoded restarts the build once** in a new process with
  `MSC_LOWER_NODES_EAGER=1` (`rebuildWithEagerNodes`, `src/compiler/compile.ms`), under which the
  probes read and verify the node file at plan time, so the bad file is a counted miss of its module
  and the unit and node file are written again. The `lowered:` and `analysed-reused:` lines end in
  `restarted=1`; the next build prints `restarted=0` and loads the unit. Measured on a small program
  (m1m, `zprobe/P/e2.sh`): flip, truncate, delete and swap of the node file of `main.ms`, tree
  decoded from its analysed unit and from its stage-T unit: `lowered units: the node rows of .../a.ms
  fail when its tree is wanted (node rows payload checksum); building again with node rows read at
  plan time`, `restarted=1`, C equal to a cold build in the same mode, then `restarted=0
  loaded=191`. What the first process had written before the decode (stage-T units, analysed units,
  late rows) is sealed and computed from sealed heads; no C file or object is written before the
  decode sites. A kept session (watch, HCR) cannot restart and reads node files at plan time; a late
  miss in a build already reading at plan time is `internal:`.
- **Every verify mode reads at plan time**: `MSC_IC_VERIFY`, `MSC_LOWER_A_PROBE_VERIFY`,
  `MSC_LOWER_A_ROUNDTRIP` and `MSC_LOWER_NODES_EAGER=1` read and seal every node file as a unit is
  probed, so a damaged one is a miss in the build that meets it (`analysed reuse: red .../a.ms (unit
  unreadable: node rows payload checksum)`, restarted=0) and the verify comparisons run on the whole
  text.
- **Not verified**: the JS target (units are native C only), the self-build, and Windows: on d87 the
  trimmed pins differed from Linux (see the report of P6). Node files are never collected; a stale
  one stays until the unit directory is cleaned, as a stale `.lt` does.

Cost on a hit, measured on rtx Linux 2026-12-02 (load 10 to 23), the base `5e6a532c8b4` against
it with the seals, both built `--danger --lto=off` by one builder in one job, 7 interleaved rounds,
medians (`--time` fields):

| Flow | Without seals | With seals |
|---|---|---|
| `@comptime` program `msc check`, prelude pack `load=` | 49.9 ms | 71.1 ms |
| the same, whole check | 358 ms | 390 ms |
| hello, `graphLoad: preludeMods=` (154 import records) | 6.8 ms | 8.8 ms |
| hello, fresh local cache restoring every object, phase C | 104 ms | 95 ms (noise) |
| hello, linked image restored | 2339 ms | 2326 ms (noise) |

Step outputs follow the same side of the reference model as the others: Go rehashes a blob on
read, Zig trusts its `o/<digest>` outputs, and this goes further on purpose. Cost on a hit, rtx
Linux 2026-12-03, a project whose one executable step stores a 1.9 MB `main`, base `msc` against the
candidate, one job, 6 interleaved warm hits of `msc build`: whole command 605-642 ms without, 617-696
ms with (about +10 to +20 ms, inside the spread). Not verified: a large output tree, a Windows host,
and why the first base hit after the cold build took 13 ms while later ones took about 600 ms.

The pack's cost is the SHA-256 of its payload (8.2 MB on this Mac) in `std/crypto/sha256`, which reads one byte at a
time; the std unit, segments and units pay the same digest.

## Controls

Each root is chosen by the first source that names it; a relative path resolves against the
working directory for the command line and the environment, and against the project root for
`build.ms`:

| What | Command line | Environment | `build.ms` `build:` | Default |
|---|---|---|---|---|
| local cache | `--cache-dir=<dir>` | `MSC_CACHE_DIR` | `cacheDir` | `out/<mode>/.cache` |
| global store | `--global-cache-dir=<dir>` | `MSC_GLOBAL_CACHE_DIR` | `globalCacheDir` | `$HOME/.metascript/cache` |
| sharing | `--global-cache` / `--no-global-cache` | — | `globalCache: false` | on |

`MSC_NO_GLOBAL_CACHE=<nonempty>` turns the global store and the prelude pack off and wins over
every source above, so a job can always isolate itself. `MSC_NO_PRELUDE_PACK=<nonempty>` turns
only the prelude pack off, and `MSC_NO_STD_UNIT=1` only the std unit. A chosen local root holds
both debug and release.

```ts
// build.ms
const config = { build: { cacheDir: "out/cache", globalCacheDir: "/fast/msc-cache" } };
export default config;
```

`build.ms` cache fields must be direct string or boolean literals; an empty string, a control
character, a spread or a computed value is an error naming the field, not a silent default.
The perf runner (`src/bench/compiler/run.ms`) disables the global store on purpose to time
compilation itself; keep it so.

## Import records

A module's parse says which modules it imports: specifier, names, aliases and line, in statement
order. That is a function of its source text and the parse defines, so the std prelude closure keeps it
per module as a record in `headers/<shard>/<key>.hi` (the header store's entry, atomic publish and
age sweep; the key hashes the source, the backend and every parse define, and the compiler binary
through the shard). `src/module/loader.ms` `loadSourceModule` replays a record through the same
`processImport` a parse feeds, so resolution, load order and cycles come from the disk as it is, and
a hit lexes and parses nothing and leaves `program` null. Anything else is a counted miss named on
the `graphLoad: imports=<hits>/<misses> <reason>x<n>` line of `--time` (`no record`, `corrupt`
for a record whose seal or rows do not hold, `off`, `not stored: parse errors | dynamic import |
unrecordable text`). `MSC_NO_HEADER_CACHE=1`
turns the records off with the header cache. Only the closure `loadPreludeModules` loads uses them;
the entry tree is parsed as before. This replaced a whole-closure `prelude/<format>/<key>.deps` seed,
which needed the std tree stamp (118 ms on a hello world, 318 ms on the compiler, cold) as its key.
Pins: `src/test/handoff/importRecords.ms`.

Measured on rtx Linux, 2026-11-30, installed `msc` 8c8e59c52f5 against a candidate of
`0b4a9a7bd4a`, interleaved warm runs (4) on one host at load about 20, medians:

| Project, store warm | `preludeMods` before / after | graph load and check before / after | C |
|---|---|---|---|
| hello | 4.7 / 7.0 ms | 315 / 320 ms | same |
| 50 modules | 4.7 / 7.5 ms | 333 / 342 ms | same |
| `@comptime` program | 4.7 / 7.2 ms | 393 / 398 ms | same |
| `msc check src/index.ms` | 507 / 521 ms | 10168 / 9926 ms | same |

A warm load reads 153 records (153 hits, 0 misses, no parse). The std prelude load is 2 to 3 ms
slower than the seed on a small program, inside the noise of the whole figure; a cold store writes
153 records and measured the same as before (hello graph load and check 2893 / 2850 ms, one run).
C is byte-identical (`diff -rq`) between a cold store, a warm store, `MSC_NO_PRELUDE_PACK=1`,
`MSC_NO_STD_UNIT=1` and no global store, for the four programs above (16 comparisons). Not measured:
macOS, Windows, the language server.

## Collection

The global store has no byte budget; an age sweep bounds it. On each invocation, at most once an
hour per bucket, `collectGlobalCache` removes an entry not written or used for seven days (the
std unit and the prelude pack: one day), and a temporary file of an entry left over an hour:

| Bucket | Entry | Refreshed on use |
|---|---|---|
| `store/<shard>/` | `<key>.m` with its `<key>.o` | yes, at most hourly |
| `headers/<shard>/` | `<key>.hi` | yes, at most hourly |
| `stamps/` | `<key>.sum`, `.files`, `.exe` | no; a miss recomputes the memo |
| `stdunit/<format>/` | `<key>.su`, unused for a day, units of an older format included | yes, at most hourly, on a unit load |
| `prelude/<stamp>/` | `<key>.pk` (a `.deps` an older compiler wrote is swept the same way), unused for a day | yes, at most hourly, on a pack hit |
| `build/` | `m/<key>.m` (a node's manifest: per input state, the output digest, then `path<TAB>hash` per depfile input); `o/<digest>/` with its stamp `o/<digest>.u`; scratch `tmp/<id>/` after an hour, which a node that still runs keeps from happening by refreshing its own scratch once it is half that old (`keepFresh`; pin `projectConfigCommands.ms` "a node running past the store's scratch age") | yes, on a hit (`collectStepStore`, `src/compiler/build/store.ms`) |

The collector deletes only files with those names, record before companion, so a reader never
finds a companion without its record; it never enters a directory whose real path leaves the
bucket, and it removes a shard only when `rmdir` finds it empty. A foreign file, a symlinked
directory and anything outside the buckets are left alone. `cc/` (compiler identity memos,
about a megabyte) is not collected. The model is the build cache trim of a mainstream toolchain:
owned suffixes, mtime refreshed on use at most hourly, trim at most once per period.

## Local versions

The local cache keeps the current object of each module per configuration, and an older version
for a week after its last use (`settleModuleVersion`), because concurrent builds in one tree
(corpus workers, a test run beside a build, the solana lane's parallel programs) read the same
`out/<mode>/.cache`, and one of them may still be compiling or linking the older version. A hit
refreshes the use stamp at most every ten minutes, and a version is checked again just before it
is removed, so one used meanwhile stays. With an hour, a warm `out/` whose objects were over an
hour old let one build remove an object another build had just hit and then linked: `no such file
or directory: …seed_x_ms.….o` in the solana lane, gates q1204120004-rtx and q1202072656-rtx (never
reproduced: two concurrent builds over an aged `out/`, 12 repetitions, 0 missing links on either
compiler). Pin `c/localObjectRetention.ms`: a version two days unused survives another version's
publish, recorded or not (red on the hour rule, `Tests 2 passed (2)` after, rtx 2026-12-06). Not
measured: the disk the longer retention keeps. The emitted `.c` is named by its content alone and is
shared by every configuration, so retention never removes it; only the per-configuration `.d`,
`.d.q`, presence memo, `.o` and `.cfp` go. Removing the `.c` per configuration deleted it under a
running compile on 2026-10-29 (suite reds `no such file …c` in gates q1029044026, q1029084125 and
q1029100952). The price: the `.c` of every edit stays until `out/` is removed. In neon's local
cache on this Mac, 2026-10-30, `.c` files held 1.1 GB of 13 GB (`.o` 10.2 GB, `.q` 1.15 GB) and none
was older than two days, so the upgrade (a use record kept beside the `.c`) waits until the `.c`
share grows.

## Known limits, measured

**A header that appears later.** Every layer records the headers a compile read; a header it
looked for and missed is recorded too, from the `__has_include` and `__has_include_next` names
written as literals in the source and the headers it read. Beside each dependency file, `<dep>.q`
lists the searched directories and those names; the object fingerprint, the project record
(`?` entries) and the store manifest hash which of them exist. The searched directories include
the compiler's own list (`<cc> -E -v`, remembered per compiler, flags and the environment that
moves it: `CPATH`, `C_INCLUDE_PATH`, `SDKROOT`, `DEVELOPER_DIR` and their kin), and that list is
part of every key, so switching such a variable misses. Names match case-insensitively and record
the spelling on disk. Three shapes are never trusted, so their object is recompiled on every
build and never published to the store: a name only a macro supplies (`__has_include(NAME)`), a
name outside ASCII (two Unicode normal forms can name one file), and a compiler whose search list
could not be read.

The price is paid on every up-to-date build, which now reads each object's `<dep>.q` and its
presence memo (`<cache>/presence/`) and walks only directories whose stamp moved. On RTX Linux,
2026-10-28, a project with one `@compile` source including `<stdio.h>`, global store on,
`perf stat` task-clock of a no-op `msc build`, base and candidate interleaved, 80 runs each, two
rounds: `149ed6202` median 16.8 and 17.4 ms, `776ea3b32` 18.9 and 19.8 ms, about 2.3 ms more.
The extra time is mostly kernel reads of those files; user CPU differed by about 0.4 ms in an
earlier profile of the same change. A larger project or the macOS cost is not measured.

`src/test/cache/run.ms` is the cache lane (`tools/gate.ms` lane `cache`: a change to
`cache`/`cc`/`compile`/`toolchain` or the lane routes to it, and the full gate, the release ladder or
`--with=cache` runs it, as `tools/gate/select.ms`'s tests state): 22
input changes on the project record, the local objects and the store, each warm build compared
with a build from an empty cache, 132 checks. On macOS arm64, 2026-10-27, the compiler before
this arc (`6b7294f60`) failed 38 of them and the arc before the search-list fix (`98474fe84`)
23; on RTX Linux, 2026-10-28, the fix (`776ea3b32`) failed none, in 347 s. The fix has not run the lane on
macOS yet, so its macOS-only rows (framework headers, a case-insensitive volume) are unmeasured. Older compilers still miss these; with one of them, a build that adds such a
header needs an edited source, or an empty `MSC_CACHE_DIR` together with `MSC_NO_GLOBAL_CACHE=1`.

**Older compilers delete files they do not own.** A compiler built before the collector above
deletes any entry in `objects/`, `store/` and `headers/` (and `prelude/`) whose modification
time is over seven days old, without checking that it wrote it, and follows a directory symlink
in those buckets. Measured on installed `e5c088569` (tree `1306fdabb`, binary SHA-256
`337aa628…f89a3`), macOS arm64, fresh `HOME`, one `msc version` each:

| Fixture | Result |
|---|---|
| old foreign file in `objects/`, `store/`, `headers/` | deleted in all three |
| young foreign file in each bucket, any file outside them | kept |
| same fixtures with `MSC_NO_GLOBAL_CACHE=1` | all kept |
| symlink in `objects/` to an old directory outside the cache | file outside the cache deleted, exit 0 |
| symlink to a young directory holding an old file | file outside the cache deleted, exit 0 |

While any such compiler can run against a root, keep nothing but compiler output in its
buckets and link nothing into them. `nativeBuildBoundary.ms` groups `cache-preservation`,
`cache-symlink` and `cache-local-preservation` pin both sides: red on the old compiler, green on
the current one. std `removeAll` removes a link itself, the root included, and never walks
through it (`src/test/lang/fsRemoveAll.ms`).

**No byte budget.** The only bound on the global store is the seven-day age above; a busy week
of worktrees grows it without limit (this Mac, 2026-10-27: `store/` 17 GB, `prelude/` 7.0 GB,
`stamps/` 182 MB, `headers/` 179 MB). Gate hosts run their own disk-pressure cleanup between
jobs, owned by `~/metascript/.gate-host/README.md`.

**A library the link reads.** A library outside the build is an input of the project record, the
link record and the linked-output store (`linkedFilesOf`, `registerLinkedFiles`,
`src/compiler/cache.ms`): each link flag that is an existing file, and for each `-l<name>` every file
name the bundle's linker tries, in every `-L` directory given, whether it exists or not. The absent
ones are inputs because one appearing changes what the linker picks; listing every candidate
instead of the one picked keeps the search order out of the compiler. The names are lld's, read at
`llvm-project` main on 2026-12-07: ELF `lib<name>.so`, `lib<name>.a` (`searchLibraryBaseName`,
`lld/ELF/DriverUtils.cpp`); Mach-O `lib<name>` with `.tbd`, `.dylib`, `.so`, `.a` (`findLibrary`,
`lld/MachO/Driver.cpp`); MinGW `lib<name>.dll.a`, `<name>.dll.a`, `lib<name>.a`, `<name>.lib`,
`lib<name>.dll`, `<name>.dll` (`searchLibrary`, `lld/MinGW/Driver.cpp`); `-l:<file>` is the file
itself. A directory under the toolchain bundle is left out, as its headers are. In a build graph the
present files travel in the node's depfile and the absent ones as its record lines
(`writeProjectDepFile`), because a prerequisite that does not exist reads as changed and the node
would never be stored.

Measured 2026-12-07 on rtx (Linux x86_64), the six `linkedLibraryChecks` cases of
`src/test/projectConfigCommands.ms` (`--linked-library`) on a candidate of tree `53025ed434d1`: a
program built with `--passL=-L<dir>/first --passL=-L<dir>/lib --passL=-lbfsys` prints `7`, then `9`
once `lib/libbfsys.a` is rebuilt to return 9; a build after that says `Up to date`; an archive that
appears in `first/` gives `11`; one named by path (`--passL=<dir>/lib/libbfsys.a`) goes `9` then
`5`; a graph node with `linkSystemLibrary` goes `5` then `6` and is `reused` after. On the installed
`7fd2d75948d` the first, third and fourth print `7|7`, `7` and `9|9`. Not covered: a `--hcr` build
and the binary of `msc test` (other link sites), a directory given as `-Wl,-L…` or in a response
file, a library a linker script pulls in, and a directory the linker searches by itself outside the
bundle (`--cc=gcc` with `/usr/lib`). Not verified: macOS and Windows (the name lists are read, not
run), and a shared library.

## Rejected

Two ways to make native reuse complete were measured and dropped, because each made warm
builds slower or still missed inputs: unconditional preprocessing of every native source, and
bare snapshots of native compiler inputs (they miss `.incbin`). Numbers:
[BUILD-PERF.md](BUILD-PERF.md) "Measured 2026-10-03" and "Rejected 2026-10-05". A fix for the
false hit must not bring either back.

Asking the linker which files it read (`-Wl,--dependency-file=<file>`, which the bundle's ELF
linker writes: run on rtx 2026-12-07, it listed `crt1.o`, the object and `libm.so.6`) was not built
for the library inputs: the MinGW driver has no such option (`lld/MinGW/Options.td`, and
`msc cc --os=windows -Wl,--help` lists none), Mach-O writes a different binary form
(`-dependency_info`), and no linker reports a directory it searched and found empty, which is the
case of a library appearing earlier in the search.

The prelude pack key keeps the absolute std path: a pack resolves the modules it was checked from
against the std path of its key, so a pack shared across std paths would name another tree's files. The
builds that could share it gain little, because builds of the installed `msc` already share
the std of its version directory and every candidate build has its own compiler stamp.

## Measuring reuse

Fix the consumer, source, working directory, compiler and support trees, target and flags,
then compare these states, each with a fresh fixture `HOME` and `MSC_CACHE_DIR`, never by
deleting someone's cache:

1. fresh local, fresh global;
2. the same local and global again, unchanged;
3. a new local with the global from state 1;
4. a new local with `MSC_NO_GLOBAL_CACHE=1`.

Count native compiles, generated-module compiles, dispatcher compiles and links separately
(`--verbose -t` with a counting `--cc` driver, as in the 2026-10-08 run), and record setup,
compile, restore and link time apart, because a hit count alone proves neither saved wall time
nor bounded disk. Record the tree, compiler binary hash, support-tree commit, C compiler, OS
and the resolved cache directories with every number.
