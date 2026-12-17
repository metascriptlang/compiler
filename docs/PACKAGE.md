# PACKAGE — `build.ms` and the package manager

How a MetaScript project is declared and how it consumes, declares and ships packages. The schema
lives in code — `std/build/index.ms` (`BuildConfig`, `PackageMeta`) is what your `build.ms`
type-checks against, and `src/compiler/buildConfig.ms` (`loadBuildConfig`) is what reads it. This
doc covers what the code cannot say about itself: workflows, semantics, and what is actually wired.

Everything marked *measured* was run on 2026-09-22, `msc` v0.2.55 (installed build `b201f063`).
What was **not** verified is listed at the end.

## `build.ms` — the project manifest

One file, both build config and package manifest. No `package.json` beside it.

**Discovery**: the compiler walks up from the entry file (or CWD) to the nearest `build.ms`; that
directory is the project root, and every manifest operation (`msc.lock`, `.msc/bin/`, relative
`file:` deps) is relative to it (`findProjectRoot`, `src/utils/path.ms`).

**Accepted forms** (`findConfigObject`): `const config: BuildConfig = { … }; export default config;`
(the idiomatic form) and `export default { … };`. A call such as `defineConfig({ … })` stops every
command with `build: configuration must contain an object literal`. A `build.ms` that exports build nodes is the
other form ("`build.ms` as a build graph" below).

**Every field is read or refused** (`checkConfigShape`): a field msc does not read, or a value it
cannot read as a literal of its kind, stops every command and names the field and line, and the
editor reports the same on `build.ms`. Measured 2026-11-09 on a candidate built from `wt/build-graph`:
`scripts: { gate: "x" }` → `scripts: msc does not read this field; it reads entry, build, resolve,
fmt, lsp, cc, package, deps, devDeps, defines, globalImports (line 1)`; `fmt: { printwidth: 40 }` →
`fmt.printwidth: msc does not read this field`. Before, both built with exit 0.

```ms
import { BuildConfig } from "std/build";

const config: BuildConfig = {
	entry: "./src/main.ms",            // what `msc build` / `msc run` compile when no file is passed
	build: {
		target: "c",                   // "c" (default, "native" aliases it) | "js"
		outFile: "hello",              // C: output binary name
		outDir: "out",                 // JS: output directory
		optimize: "release",           // "debug" (default) | "release" (-O2)
	},
	fmt: { printWidth: 100, useTabs: true },   // read by `msc fmt` (loadFmtSection)
	package: { name: "demo", version: "0.1.0" },
	deps: {
		"greeter": "file:../libpkg",
	},
};

export default config;
```

Measured on exactly this shape (plus a `file:` dep): `msc build` → `Built 11 module(s) → hello`,
`./hello` prints the dep's output. CLI flags win over `build.ms`: a file argument overrides
`entry`, `--output=` overrides `outFile`, `--release`/`--danger` override `optimize`.

### Sections that work today

| Section | Read by | Effect |
|---|---|---|
| `entry` | `msc build` / `msc run` | default input file |
| `build.target` | `msc build` | `"js"` routes to the JS backend; anything else is C |
| `build.outFile` | `msc build` (C) | binary name |
| `build.outDir` | `msc build` (JS) | output directory |
| `build.optimize` | `msc build` | `"release"` maps to `-O2`; CLI opt flags override |
| `fmt` | `msc fmt` | formatter settings (`FmtConfig` in `std/build/index.ms`) |
| `cc` | `msc build` | C compiler selection — see below |
| `globalImports` | every command that checks code | see below |
| `lsp` | the language server only | see below |
| `package` / `deps` / `devDeps` | the package manager | see below |

### Compiler cache

`build: { cacheDir, globalCacheDir, globalCache }` choose the project's local cache, its global
store and whether it shares one; the command line and the environment win over them. Where
artifacts are cached, what other worktrees and jobs reuse and the measured limits:
[BUILD-CACHE.md](BUILD-CACHE.md). Package downloads under `~/.metascript/cache/extracted` are the
package manager's and do not move with these settings.

### `cc` — C compiler and flags

`cc.compiler`, `cc.flags`, `cc.linkFlags` apply to every build; `cc.targets` keys on `"<os>-<cpu>"`
(`linux-amd64`, `windows-arm64`, …) override them when cross-compiling that target, and each
target may carry its own `entry`. Resolution order: per-target config > `cc.*` defaults >
well-known cross-compiler (`resolveCcForTarget`, `src/compiler/buildConfig.ms`). CLI `--cc=`,
`--passC=`, `--passL=` override all of it. A target's `entry` wins over the top-level `entry`, and a
file argument wins over both: measured 2026-11-09 (candidate from `wt/build-graph`), `entry:
"src/main.ms"` with `targets: { "linux-arm64": { entry: "src/cross.ms" } }` builds `src/cross.ms`
under `msc build --cpu=arm64` (the installed `c1e2de84172` built `src/main.ms`).

### `globalImports`

Module paths whose exports land in scope of every source file, injected before command dispatch
(`src/index.ms`). `std/`-prefixed specifiers pass through; absolute paths are normalized; anything
else is joined to the project root. Entries are extension-less. Precedence: a local declaration
wins over an explicit import, an explicit import wins over the injection. An object entry is
`{ from, modulePass? }`; any other field (`names`, …) is refused, because an entry always injects
the module's full export surface.

#### `modulePass` — a build-wide module transform

`globalImports: [{ from: "./refresh", modulePass: "refreshModule" }]` names a macro exported by that
module. Before declarations are collected, every module outside std and outside the globalImports
closure is handed to it as a `Program`, and its return value replaces the module. A result that is
not a `Program`, or that changes the module's imports, is an error naming the pass. Contract pins:
`src/test/c/modulePassDiagnostics.ms`, `src/test/c/modulePassEmit.ms`, corpus
`1061-modulePassComponents`, `1062-modulePassKeepsModules`.

Turning it off for a release: keep one `config`, and let the pass switch itself off with `when`
inside its body. The macro body sees the build's defines. Measured 2026-10-06 on a dev build of
`wt/module-pass`, using a copy of 1062 whose `keepModule` returned a NumberLiteral under
`when (refresh)`: with `-d:refresh`, the pass is refused by name; without it, the oracle line prints.
`--hcr` defines `hcr` the same way (`src/compiler/options.ms`), but `when (hcr)` was not run.

```ts
export macro refreshModule(mod: Node): Node {
	when (hcr) { /* rewrite */ }
	return mod;
}
```

A pass that returns its module unchanged emits the same bytes as the same `globalImports` without
the pass. Measured on that build: 1062 gave identical C (16 modules via `--emit=c`) and identical JS
(one 190 KB bundle). The rule is pinned by `src/test/c/modulePassEmit.ms`; the pin goes red when
node flags stop crossing the macro wire. Writing `config` twice inside `when (…) { const config = … }
else { … }` also works (measured the same day), but its two copies drift.

The language server checks each `globalImports` entry as an implicit import of the project, with
the same visibility as batch checking: a module sees the entries before the first one whose import
closure reaches it, and std modules see none; module passes bind as in batch. Measured 2026-10-23
by the replay scenarios in `src/compiler/lsp/replayScenarios.ms` (a macro from a global import
expands, class and generic identity, edits reaching users, both visibility cases, a pass after a
project switch), each compared with `msc check`. A change to `build.ms` itself still needs a server
restart.

Under `--hcr`, a globalImports module with a pass that keeps a module-level `string[]` links and
reloads: `hcrModulePassReload` green on main 7aea56331e2 (2026-11-04) on Linux plain and ASan
and on Windows plain. Not measured: the same module without a pass, macOS.

### `lsp` — editor-only target

`lsp: { os, mm }` tells the language server which target to judge against; `msc build` ignores it
entirely. `os` defaults to the host; `mm` resolves as a build's `--mm` does (`targetMemoryMode`:
`solana` ⇒ `manual`, `bare` ⇒ `manual` unless `mm` is given, else `drc`). Its one measurable
effect: when the effective mode is `manual` and the open file is not under `std/`, every async
site gets FREESTANDING E01 as a *warning* — measured (2026-09-06, real stdio LSP, when the key was
`gc`): `lsp = { os: "bare" }` → 3 warnings on a 3-async-site file; no `lsp` section, or
`gc: "drc"` → 0. A project that declares nothing keeps exactly the diagnostics it had. Unknown
`os`/`mm` values are reported when the editor opens `build.ms` itself (`validateBuildConfig`,
LSP-only); the old `gc` key is a field msc does not read and stops every command.

### Declared but not wired — do not rely on these yet

Measured 2026-09-22, card `~/metascript/.inbox/compiler/2026-09-22-build-ms-declared-but-unwired.md`:

- `resolve.alias` — wired for `msc build`, `msc check` and `msc run --target=raiser`, and the value is read relative to
  the importing file's directory, not the project root. Measured 2026-10-25 with `msc` v0.3.4
  (`~/.metascript/BUILD` binary `6b8655024`), entry `src/main.ms`: `"@lib": "../lib"` resolves
  to `<root>/lib` and `"./lib"` to `src/lib` under `msc build`; an alias used from
  `src/deep/m.ms` with `"../lib"` resolved to `src/lib`; an absolute path resolves;
  `"./src/lib"` stops with `Cannot resolve module` (also under the name `lib`). `msc run
  --target=raiser` resolves the same aliases (measured on a candidate built from this branch,
  2026-10-25: `deep:src-lib`). The same older record observed C/JS `msc run` failing to
  resolve `@lib/util`; that is a historical observation, not a current target restriction.
  A target-specific alias claim needs its exact importer/manifest consumer rechecked.
  Not reverified here: Windows paths, an alias target outside the project or all run targets.
- `root` was declared in `std/build`'s `BuildConfig` and read by nothing (measured 2026-10-15 on
  `7e7c0dd02`: `root: "src"` changed no resolution). It is gone from `BuildConfig` and refused as
  a field msc does not read.
- Importing a dep by its bare root (`import { greeting } from "greeter"`) fails; the subpath form
  `from "greeter/src/index"` works (see below).

`resolve.searchPaths` / `resolve.extensions` are not read and are refused.

## `build.ms` as a build graph

A `build.ms` whose exports are build nodes is a program, not a literal. Each exported node is a
command-line name (`msc build app`), and `export default` is what a bare `msc build` / `msc run`
take. The vocabulary is Zig's `std.Build` without the `add` prefix (`executable`, `library`,
`systemCommand`, `runArtifact`, `installArtifact`, `installFile`, `installDirectory`, `step`,
`writeFiles`, `updateSourceFiles`, `checkFile`, `configHeader`, `objCopy`, `fail`, `removeDirTree`, `option`, `enumOption`,
`standardOptimizeOption`, `standardTargetOptions`), and a command keeps Zig's `add…Arg` methods. The types are in `std/build/graph.ms`; the design and its decisions are in
`~/metascript/.inbox/compiler/2026-11-09-design-build-ms-typed-graph.md`. `msc init` writes the
two-line form:

```ms
import { executable, path } from "std/build";
export default executable({ entry: path("src/index.ms") });
```

Measured on 2026-11-10, a candidate of tree `97f6320958bf`, in a fresh `msc init` directory:
`msc build` printed `Built index → /tmp/bgdoc/out/index`, a second one `Up to date`, and `msc run`
printed `hello, metascript!`.

**Two phases.** Configure runs `build.ms` on Raiser and records the graph; it runs nothing. Every
host call that writes, spawns or reads the environment fails there, and `msc check`, `msc test`
and the editor configure only, so opening a project never runs its commands (a `systemCommand`
that touches a marker left no marker after `check`, `test` and `--list`). `msc build <node>` then
runs the nodes it needs with the user's full rights, `-j<n>` at once (one per cpu the process may run on by default, so `taskset -c 0 msc build` runs one at a time; two 2-second commands overlapped under `taskset -c 0 msc build -j2` and ran one after the other without `-j2`);
`--dry-run` prints every command line and runs none.

**A failed node.** The build keeps going, as `zig build` does: a failed node prints its own
`error:` line when it fails, every node that does not depend on it still runs, a node below it
never starts, and the build exits 1 after a summary of what did not succeed. `--summary=<mode>`
chooses what the end of the build lists: `failures` (the default: nothing when all is well),
`all` (every node with `success` or `reused`, its wall time and its peak memory), `new` (`all`
without the nodes taken from the store), `line` (the count only), `none`. Zig's words for
`reused` and `(shown above)` are `cached` and `(reused)`; `reused` here already means "taken
from the store". Measured 2026-11-12, candidate of tree `9c637f36f1e2`, where `after` reads
`bad`'s output and `good` and `worse` depend on nothing:

```
$ msc build --colors=off all
from-bad
error: bad: sh -c echo from-bad; exit 3 sh exited with 3, expected 0
error: worse: sh -c exit 4 sh exited with 4, expected 0
Build Summary: 1/5 steps succeeded (2 failed)
all transitive failure
+- bad failure
+- after transitive failure
|  +- bad (shown above)
+- worse failure
$ msc build --colors=off --summary=all fine
reused: said
Build Summary: 3/3 steps succeeded
fine success 0ms
+- good success 1s
+- said reused 53ms
```

On recompiler itself, same candidate, `msc build --summary=all tests` (the gate's tests lane as
ten nodes, 5645 tests passed, 777.8 s at host load 9 rising to 73) names each tier's wall time
and peak, and a second run reuses all of them in 5.6 s:

```
Build Summary: 12/12 steps succeeded
tests success 1ms
+- tests src/test/js/index.ms success 5m MaxRSS:3G
|  +- msc success 1m MaxRSS:5G
+- tests src/test/handoff/index.ms success 11m MaxRSS:3G
|  +- msc (shown above)
+- tests src/test/fmt/index.ms success 21s
|  +- msc (shown above)
+- tests src/test/c/index.ms --tests-shard=0/3 success 6m MaxRSS:3G
   +- msc (shown above)
```

(seven tiers between these cut). Not verified: Windows and macOS, a failure on recompiler's
own graph, `--summary` with `msc run <node>`.

**Watching.** `msc build <node> --watch` builds, then keeps running: it watches the directory of
every file the last run read (a node's declared file inputs, and for a compile node the files its
compile read) and, once an input of the graph changes and no further event has come for
`--debounce=<ms>` (default 50), builds again. A node's reuse is keyed by the content of its inputs,
so the rerun runs the nodes whose inputs changed and their dependants and reuses the rest, which is
what `zig build --watch` reaches by marking steps dirty. The summary defaults to `line` under
`--watch` (`--summary=<mode>` overrides it), a failed build keeps watching, and Ctrl-C ends it.
`build.ms` is read once, as `build.zig` is for `zig build --watch`: an edit of it takes a restart.
A directory a node reads as a tree (measured: a directory given to `addFileArg`; a copied or installed source
directory takes the same walk, not run) is watched whole, each subdirectory the hash walks included: any event in one reruns the
node, whatever the name, so an added, removed or renamed file counts. A generated directory registers
nothing, because its producer is a dependency.
Measured 2026-11-22 on a candidate of this branch (Linux), where `check` is
`grep -q good in.txt` with `in.txt` as its file input, `in.txt` held `bad` and was changed to
`good` while it ran:

```
error: check: grep -q good in.txt exited with 1, expected 0
Build Summary: 0/1 steps succeeded (1 failed)
watching 1 directory
reused: check
Build Summary: 1/1 steps succeeded
Built check → /home/le/.metascript/cache/build/o/9ae16a3b2f90404f_0
watching 1 directory
```

(`reused: check` there is the store holding that content from an earlier run.) Pinned in
`src/test/projectConfigCommands.ms`: an edited input reruns its node and reuses the other, and a
failed node is rebuilt once its input is fixed, and a command with a directory argument reruns when a file is
added to the directory or to a subdirectory of it (Linux, 2 runs of the command; red on the earlier compiler,
where both stayed at 1) and not when a file is added beside another node's single-file input. Not verified: macOS and Windows, a file that `glob()` would newly match (`build.ms` is configured once per
`--watch`), a directory that was absent when hashed, an own-output directory inside a walked one, an edit made while the first build is still running, `msc run --watch` (refused).

**Paths.** `path("x")` resolves like Node's `path.resolve` against the directory of the file that
calls it, so a library's build function in another package names its own files. `glob("src/*.ms")`
lists the files under that directory, sorted, never entering a dot-directory, and entering only
the directories its pattern can match (`globReachesInto`, `std/fs/glob.ms`): the leading literal
segments bound the walk and a `**` opens everything below it. Measured 2026-11-13 on recompiler's
own `build.ms` at main `4a9e3de55090` (two globs, `tools/**/*.sh` and `tools/**/*.ms`), in a
worktree whose `out/` holds 88,764 directories, rtx at load 11, one candidate with the earlier walk
and one with the bounded walk: `msc build --list` 14.9 s → 1.1 s, `openat` calls under `strace -c`
180,482 → 1,438, the same listing; a no-change `msc build msc` 0.4–1.1 s at load 18. Before, each
glob walked the whole worktree and kept visited directories in a list.

**Options.** `option(name, description)` reads `-Dname=value` as text (a bare `-Dname` is
`"true"`) and is null when the command line does not name it. `option(name, description,
fallback)` has the fallback's type, `number`, `boolean` or `string`, and its value when the
command line is silent; text that is not of that type stops configure and names the option
(`shards: 'many' is not a number`, `fast: 'maybe' is not true or false`), and `--list` shows the
fallback. A `string[]` fallback makes the option a list with one `-Dname=` for each element
(`-Dtag=a -Dtag=b` gives `["a", "b"]`), while an option of one value given twice stops configure
(`mode: given 2 times, and it takes one value`). `enumOption<E>(name, description, fallback)`
reads a member of the enum `E` by its name (`-Dmode=Slow` for `enum Mode { Fast, Careful = 5,
Slow }` gives `Mode.Slow`, 6), and another name stops configure with the members (`mode: 'Quick'
is not one of Fast, Careful, Slow`); `--list` prints `-Dmode=…  how to run (Fast, Careful, Slow;
default Careful)` and `-Dtag=…  what to tag (one -Dtag= for each; default plain)`. Zig's
`b.option(T, …)` takes a list and an enum under one name; the enum is a macro here because it
reads the members of a type. Measured 2026-11-19 on rtx, candidate of tree `c337b3b134df`, the
six `chosen` cases of `src/test/projectConfigCommands.ms`. Not verified: macOS and Windows, an
enum imported under another name. `--release`/`--danger` give `standardOptimizeOption()`
ReleaseSafe/ReleaseFast, and `--os`, `--cpu`, `--abi` give `standardTargetOptions()`. An option the command line gives and `build.ms`
never asks for stops the build: `the command line gives the option 'nope', which build.ms does
not declare; it declares greeting, optimize`. `msc build --list` names each export and option:

```
app (default)  executable
table  command
-Dgreeting=…  the word the table starts with
-Doptimize=…  Debug, ReleaseSafe or ReleaseFast; --release and --danger name the last two
```

**Dependencies.** `import { lib } from "lib/build"` imports a dependency's build functions
through the same `deps` alias as source imports. A build function should take the consumer's
choices (`lib({ optimize })`), so one dependency can be built two ways in one graph. Two nodes
of the same shape (kind, inputs, arguments, dependencies) are one node, so calling `lib` twice with
the same arguments builds it once; the approved design memoised the call by its arguments, and
merging by shape gives that result without intercepting calls (`keepOne`,
`src/compiler/build/configure.ms`). An executable or library no export names is written to
`out/.graph/<entry>-<shape hash>`, so two configurations never share a file.

**Reuse.**
- The graph is cached in `out/.configure/<key>.json`, one file for each compiler and set of `-D`
  options, so switching between option sets keeps each one's graph, and reused while every file the evaluation and package resolver read hashes the same and every
  `glob` lists the same files (`lowerRaiserUnits`, `src/compiler/compile.ms`). On Linux/rtx,
  tree `82028bfd70a9`, changing only an intermediate `file:` manifest to redirect a build-script
  import and then changing it back printed `one|two|one` (`one|one|one` on `2146a812ad9`). A
  changed lockfile was not independently exercised. Measured 2026-11-09 on a candidate of
  `01744ec89`, host load 60–150:
  configure 1.57 s, cached 0.008 s. A graph whose plan runs a `step` with `make` configures
  again, because the closure lives in the VM; a `step({ description, inputs })` without `make`
  only groups its inputs and runs from the cached graph.
- The compiled build program is kept beside the graphs, in `out/.configure/configurer.bin`, and
  reused by every option set while the compiler, the compile defines and every file the compile
  read are unchanged: `-D` options reach it only when it runs (`option()`), as the reference's
  configurer gets them as arguments. Measured 2026-12-15 on rtx, candidate of tree `373bd03f9127`
  with this change, `msc build --dry-run lanes` on recompiler's own build.ms: first configure
  2.42 s, a second option set 1.22 s, the first set again 0.32 s, a third set 1.20 s; before it every
  new or alternated option set took 2.2-3.4 s (compile 0.8-1.3 s, run 1.0 s). Pinned by
  `src/test/projectConfigCommands.ms --configure-cache`. Not measured on macOS or Windows.
- A command or `writeFiles` output lives in the global store under `build/o/<digest>` and is
  reused while its tool, arguments and input content are the same ([BUILD-CACHE.md](BUILD-CACHE.md)
  "What a worktree reuses from another"); `--dry-run` prints `reused:` for each. Input hashes are
  remembered by change stamp, so an unchanged input tree is not read again: a command over 400
  files of 256 KB took 0.96 s to find its output before and 0.006 s after (tree `7d6a63e19c01`,
  host load 16–18, three runs each).
- An executable node is looked up in the store before `msc build` runs (`runCompile`,
  `src/compiler/build/execute.ms`): its key is the compiler, the flags and the project root (no root for one built with
  `--trimpath`, [BUILD-CACHE.md](BUILD-CACHE.md) "What a worktree reuses from another"), and
  its manifest lists every file the build read, which `msc build --depfile=<path>` writes from
  the project record (`writeProjectDepFile`, `src/compiler/cache.ms`). A manifest keeps up to
  16 input states (`MANIFEST_ENTRIES`, `store.ms`), so a tree back at an earlier state (a
  revert, a branch switch) gets that state's binary from the store instead of a build.
- A compile node builds into a scratch directory of the store and is published as
  `build/o/<digest>/<file>`, which every consumer is handed and no later build replaces, as a
  command's output is (`runCompile`, `handOut`). Only the node the invocation names (by name, or
  the `export default`) is installed at `out/<file>` and handed that place, so `msc build <node>`
  and `msc run <node>` keep their result; a node that is only an input of it leaves nothing under
  `out/`. An executable linking a dynamic library gets the rpath of the library's stored
  directory. A compiler the graph builds therefore stands in the store, where it finds no std
  beside it, so recompiler's `tools/build/*` give every command that runs the graph's own `msc`
  `MSC_LIB_DIR=<the tree>`. Measured 2026-12-14 on a candidate of tree `cbdf8499151e` plus this
  change (`projectConfigCommands.ms --compile-store`): `msc build ran` leaves no `out/app`; two
  builds with `-Dentry=a.ms` and `-Dentry=b.ms` hand two paths that still print `a` and `b`;
  `msc build app` writes `out/app` equal to the stored file; 4 of 4 on rtx (Linux) and d87
  (Windows); on the installed `8562afbb7020` the first two fail (`present|a`, `one path
  …/out/app|b|b`). A macOS dynamic library target prints `Built dyn → …/out/libdyn.dylib` after
  `Built 61 module(s) → …/store/build/tmp/<scratch>/libdyn.dylib`. Not verified: Windows import
  libraries and debug-info side files (`.dSYM`, `.pdb`), which stay beside the stored file.
  A build into a new scratch path each time keeps the plain build's reuse: `msc build msc` on rtx
  (load uncontrolled, store and object cache fresh per arm, 2026-12-14), installed `8562afbb7020`
  against the candidate: first build 84.4 / 89.5 s, no change 0.3 / 0.3 s, after a one-line edit
  of `src/utils/sourceLines.ms` 81.3 / 81.7 s, back to the earlier state 0.3 / 0.5 s.
  A builder holds an exclusive lock on a compile's key from its lookup to its publish
  (`claimStepKey`, `store.ms`; `stepLock.ms`: `flock` on POSIX, `_locking` on Windows), as Zig's
  cache holds its manifest's lock (`Cache.zig` at 397917c625); a second `msc build` of the key
  puts the node back in its queue, tries again every 20 ms and then reuses the stored output. The
  OS drops the lock of a builder that ends or is killed. The lock file `<key>.l` goes with the
  key's manifest after a week unused. Measured 2026-12-14, candidate of this change,
  `projectConfigCommands.ms --compile-store` ("two builders of one compile node at once"):
  one of two concurrent builds reports `reused: app` on rtx (Linux), d87 (Windows) and this Mac;
  on the installed `8562afbb7020` neither does. Commands and library nodes take no lock.
  Measured 2026-11-12 on recompiler's own `build.ms`, candidate of tree `d74493c1a6e2`, rtx at
  load 1.5–2.3, one run each: `msc build msc` after a one-line compiler edit 37.0 s, back at the
  previous state 2.5 s, forward again 1.9 s, no change 1.9 s; before this layer the return took
  53.3 s, the same as the edit. ccache's manifest is the model; Zig keeps one state per step, so
  a revert misses there. Not verified: a library node, a cross-compiled target, Windows.
  Limits: the key holds the project root, because two checkouts of one tree do not build the
  same bytes ([BUILD-CACHE.md](BUILD-CACHE.md) "Two checkouts of the compiler"). A graph hit
  also checks the native project record's header queries (`writeProjectDepFile`,
  `src/compiler/cache.ms`); a compiler that does not report those inputs can still build the
  node but its result is not stored by the graph. On Linux/rtx, tree `82028bfd70a9`, a graph
  executable using `__has_include` printed `11|11|22|11` on the initial build, an unchanged
  build, an added header and its removal; `2146a812ad9` printed `11|11|11|11`. This measures
  separate builds, not watch events. Each state keeps one copy of the binary until the store's
  age sweep.
- `updateSourceFiles` writes a generated file into the source tree only when its content changed.

**Commands, checks and runs** follow Zig's `Run` step (`hasSideEffects`, `Step.writeManifest`):
- `systemCommand(argv, options)` and `runArtifact(app, args, options)` take in one call what the
  methods below set one by one. An element of `argv` is text, a `path()` or an executable node;
  the last two are passed as their file and make the command depend on it, as `addFileArg` and
  `addArtifactArg` do. `options` is `{ env, cwd, inputs, expectExitCode, description, maxRss }`,
  each field doing what `setEnvironmentVariable`, `setCwd`, `addFileInput`, `expectExitCode`,
  `describe` and the `maxRss` field do: a node written each way is one node in the graph. A
  value in `env` (and the value `setEnvironmentVariable` takes) can also be a path or an
  executable node; the command then depends on it and runs again when its content changes. Zig's
  environment values are text only. `--dry-run` and a failure print the command with its
  environment. Measured 2026-11-12 on rtx, candidate of tree `6e5190f123f4`, with `tool` printing
  `tool ran`:

  ```ms
  const shards = option("shards", "how many runners", 2);
  const fast = option("fast", "skip the slow part", false);
  export const tool = executable({ entry: path("src/tool.ms") });
  export const same = systemCommand(["cmp", path("note.txt"), path("note.txt")], { expectExitCode: 0 });
  export const ran = runArtifact(tool, ["--quiet"], { cwd: path("src"), expectExitCode: 0 });
  export const viaEnv = systemCommand(["sh", "-c", "\"$TOOL\"; cat \"$NOTE\"; echo $MODE"], {
  	env: { TOOL: tool, NOTE: path("note.txt"), MODE: `${shards} shards, ${fast ? "fast" : "full"}` },
  });
  export const all = step({ description: "all", inputs: [same, ran, viaEnv] });
  ```

  ```
  $ msc build --colors=off --list
  tool  executable
  same  command
  ran  command
  viaEnv  command
  all  all
  -Dshards=…  how many runners (default 2)
  -Dfast=…  skip the slow part (default false)
  $ msc build --colors=off -j1 --summary=all all
  Built 13 module(s) → /tmp/claude-1000/probe/doc/out/tool
  tool ran
  tool ran
  note
  2 shards, full
  Build Summary: 5/5 steps succeeded
  all success 0ms
  +- same success 2ms
  +- ran success 0ms
  |  +- tool success 4s MaxRSS:381M
  +- viaEnv success 5ms
     +- tool (shown above)
  $ msc build --colors=off -Dshards=5 -Dfast viaEnv
  tool ran
  note
  5 shards, fast
  reused: tool
  $ msc build --colors=off --dry-run -Dshards=5 viaEnv
  (cd /tmp/claude-1000/probe/doc && TOOL=/tmp/claude-1000/probe/doc/out/tool NOTE=/tmp/claude-1000/probe/doc/note.txt MODE=5 shards, full sh -c "$TOOL"; cat "$NOTE"; echo $MODE)
  $ msc build --colors=off -Dshards=many all
  error: /tmp/claude-1000/probe/doc/build.ms: unhandled exception: shards: 'many' is not a number
  $ msc build --colors=off -Dfast=maybe all
  error: /tmp/claude-1000/probe/doc/build.ms: unhandled exception: fast: 'maybe' is not true or false
  ```

  Pinned by 19 cases, red on the candidate before the change and green on this one (104 of 104,
  129–175 s), in `src/test/projectConfigCommands.ms`. Recompiler's own `build.ms` is written this
  way: `msc build --summary=all fixpoint` (`systemCommand(["cmp", stage2, stage3], {
  expectExitCode: 0 })`) gave 4/4 in 134 s at host load 37 falling to 15 and a second run reused
  all four in 1 s; `msc build lsp` (`env: { MSC: msc }`) ran its 69 scenarios green in 56 s.
  Limits: `addArgs` and the `args` of `runArtifact` take `string[]` only, because array elements
  are invariant ([LANG.md](LANG.md) "Elements are invariant"); `systemCommand` accepts a
  `string[]` variable as well as a mixed list. On Windows a command's `env` is
  the builder's own environment (`envPairs` of `std/process`) with the node's variables set over
  it, an inherited variable of the same name in another case replaced, passed through `spawn`;
  elsewhere it is set through `/usr/bin/env`. On d87, 2026-11-14, the `env` pins of
  `src/test/projectConfigCommands.ms` pass (`Build Summary: 3/3 steps succeeded`, `--dry-run`
  ends `MODE=x true)`), where the builder before answered `error: moded: setEnvironmentVariable
  is not supported on Windows yet`. A command past its `timeout`
  dies with its process group, which on Windows is a job object holding the command and every
  process it starts (`std/process` `ownProcessGroup`). Measured 2026-12-10 with
  `sh -c "(sleep 2; echo late > late.txt) & echo started; wait"` and `timeout: 500`: d87, rtx and
  m1m print `ran past its timeout of 500 ms; it and the processes it started were killed` and
  `late.txt` stays absent, where d87's main builder (b1ead303a673) printed `it was killed, and the
  processes it started were not` and the file was written. Not verified: the whole
  `projectConfigCommands.ms` on d87.
- A command with no output file, no captured stdout and no check runs every time, streams its
  output and gets no stdin; `hasSideEffects = true` makes any command run every time.
- `expectExitCode(n)` makes the command a check: it is reused only after it passed, and a failure
  prints `exited with 3, expected 0` and runs again next time. Its key holds the content of every
  artifact and `addFileInput` it names, so editing one input reruns it and reverting reuses it.
  A check can also read an inherited environment variable that `build.ms` never names. On Linux
  and Windows, a check that required `BUILD_AUDIT_MODE=good` saw `good`, `good`, `bad`, `good`
  as `ran|reused|check failed|reused`. When the node set the variable itself, changing the
  parent's value gave `ran|reused`. `src/test/projectConfigCommands.ms --command-env-cache`
  covers both cases: seven passed on each platform for the fix in `40e91bd23e6`. The earlier
  macOS candidate (`46b35e8820cb`) passed six cases; the direct versus `/usr/bin/env` launch
  distinction was tested on Linux.
- `expectStdOutEqual(bytes)` and `expectStdErrEqual(bytes)` compare a stream byte for byte, as
  Zig's `Run` checks do (`Run.zig` `expectStdOutEqual`, `expect_stdout_exact` at 738d2be9d):
  the stdout one also expects exit code 0 unless a code was named, the stderr one leaves the
  exit code alone, so `echo careful >&2; exit 4` with `expectStdErrEqual("careful\n")` passes.
  `expectStdOutMatch(text)` / `expectStdErrMatch(text)` are Zig's `expect_stdout_match` /
  `expect_stderr_match`, which Zig reaches through `addCheck` only. A failure prints Zig's
  frame (`========= expected this stdout: =========`, the bytes, `========= but found:
  ====================`, the stream); a checked stream is not printed when the check passes.
  Measured 2026-11-12, candidate of tree `55d4b0200539`, in
  `src/test/projectConfigCommands.ms` (the `expectStd…` cases, red before the executor read
  the checks).
- `test({ entry })` is Zig's `addTest` as one check: a command running `msc test <entry>
  --depfile=…` (`test`, `std/build/graph.ms`), keyed by the files the test build read
  (`writeBuildDepFile`, `src/compiler/cache.ms`: the modules, link inputs, `build.ms`, the C
  sources and headers, the C compiler). It runs again when one of them changed, is reused when
  an unrelated file did, and a failure is never kept. It knows what the test **build** read, not
  what a test reads while it **runs**: name fixtures with `addFileInput(path("fixtures"))` on
  the command `test()` returns. Recompiler's own tiers read `std/` and `runtime/` while they
  run, so `build.ms` gives them the whole trees as inputs. Measured 2026-11-12, candidate of
  tree `f34bdc617978`: the case "a test node runs again only when a module its entry imports
  changed" gives `ran|reused|failed|failed|reused|ran|reused`; recompiler's `msc build tests`
  (the gate's tests lane as ten nodes) ran 5645 tests in 402.3 s at host load 55–60 and a
  second run reused all ten in 4.0 s. Not verified: `--target=js`, Windows.
- `testExecutable({ entry })` is Zig's `addTest` itself: a compile node of kind `test` that runs
  `msc test <entry> --tests-no-exec --output=<store>` and links the binary without running it;
  `runArtifact(unit, ["--shard=0/2"])` runs it, so several runs share one compile. The binary's
  `--shard=<i>/<n>` picks the modules `--tests-shard=<i>/<n>` picks at compile time. The binary is
  stored only when `msc test` wrote the read set `msc build` writes (`writeProjectDepFile`, with the
  variables and queries read at compile time), so it is rebuilt when such a variable changes. An
  engine older than the kind refuses it by name (`does not know the node kind 'test'`). Measured
  2026-12-14 on rtx, candidate of this change, `projectConfigCommands.ms --test-artifact`: the two
  shard runs print `a.ms` and `b.ms`, the second build reuses the binary, `msc run unit` gives
  `Tests  2 passed (2)`, and a test reading `TEST_MARK` at compile time gives
  `built:passed|reused:passed|built:failed` for `one`, `one`, `two`; on a candidate without the read
  set the binary is built every time. Not verified: Windows, macOS.
- A depfile input that changed after its job started keeps the output out of the store, because
  its hash would vouch for content the job may not have read (`readSetUnchangedSinceStart`,
  `execute.ms`); before, a command that appended to its own input was reused on the next run.
  A command that declares a depfile and does not write one fails with `did not write its
  depfile copy.d`, as Zig's `Run` does (`try man.addDepFilePost`, `Run.zig` at 738d2be9d).
- `runArtifact(app, args)` is a command whose program is `app`; `addArtifactArg(app)` and
  `addPrefixedArtifactArg("--msc=", app)` pass an artifact's path and key the command by its
  content; `getEmittedBin()` names the binary as a file argument.
- `msc build <node> -- a b` appends `a b` to that node's command only (Zig `b.args`); in file
  mode the arguments after `--` are an error.
- `executable({ lto: LtoMode.None, compiler: stage1 })` builds with `--lto=off` and with the graph's
  `stage1` binary as the compiler (Zig `Compile.lto`, Rust bootstrap stages); `mscExe()` names the
  `msc` running the build (Zig `b.graph.zig_exe`).

- `node.maxRss = 600e6` (or `executable({ maxRss })`) declares a node's memory bound, as Zig's
  `max_rss`. `--maxrss=<size>` (`8G`, `512Mi`) caps the build, by default at `totalMem()`. A node
  above the cap stops the build before anything runs (`huge: declares maxRss 953674316406 MiB,
  above the 1000 bytes this build may use (--maxrss)`); nodes whose bounds together pass it run one
  after the other; a command whose peak passes its own bound fails (`greedy: sh -c … peaked at 193 MiB, above
  its declared maxRss of 19 MiB`). The peak is `ChildProcess.peakRss()`: `ru_maxrss` on POSIX,
  `PeakWorkingSetSize` on Windows (compiled and linked with zig for x86_64-windows-gnu, not run).
  On Linux a child's `ru_maxrss` starts from the peak of the process that spawned it (measured
  2026-11-12 on rtx: a C parent holding 300 MiB spawns `true` and reads 307724 KiB for it,
  under `fork` and `vfork` alike), so a peak no higher than `msc`'s own at the spawn reads as
  unknown: the summary names no `MaxRSS` for it and a `maxRss` bound below `msc`'s own size
  (20–170 MB in these runs) is not enforced. Before, `true` with `maxRss = 20e6` failed as
  `peaked at 20 MiB`. `msc`'s own peak is its high-water mark, `VmHWM` in `/proc/self/status`
  (`ownHighWater` in `std/process/posix.cms`), not its `ru_maxrss`, which also carries what `msc`
  inherited from the process that started it. Measured 2026-11-25 on rtx (Linux 7.0): a C program
  started by a parent holding 300 MiB read `ru_maxrss 319040 KiB, VmHWM 1692 KiB` for itself and
  1964 KiB for a `true` it spawned. With `ru_maxrss` as the floor, `greedy` (193 MiB) built without
  an error once the process starting `msc` held 180 MiB or more (150 MiB still failed it), which the
  runner of `src/test/projectConfigCommands.ms` (high-water 175 MiB) reached in 1 of the 47 gate
  logs that ran the case and in 3 runs of 2026-11-25; with `VmHWM`, `greedy` fails under a launcher
  holding 300 MiB as under one holding 50 MiB. When `/proc/self/status` cannot be read the floor is
  `ru_maxrss` as before (not exercised). Not verified: whether macOS inherits the same way.

- `setStdIn(bytes)` or `setStdIn(path)` gives a command its stdin (a file's content is an input:
  the command printed `from a file`, then `from a changed file` after the edit), `captureStdErr()`
  keeps stderr as a file of the output and leaves stdout printed, and `clearEnvironment()` leaves
  the command only the variables set after it (`echo ${HOME:-none} ${DROPPED:-none}
  ${ONLY:-none}` printed `none none one`); these are Zig's `Run` methods of the same names
  (`Run.zig` at 738d2be9d). The stdin is written within 60 s of the start, or the command fails
  with `did not take its stdin`.
- `checkFile(source, { expectedMatches, expectedExact })`, `fail(message)` and
  `removeDirTree(dir)` are Zig's `CheckFile`, `Fail` and `RemoveDir` steps. A failed check
  prints Zig's frames (`========= expected to find: ===================`, the text, `=========
  but file does not contain it: =======`, the file; for exact bytes `========= expected:
  =====================`, `========= but found: ====================` and `========= from the
  following file: ======` with its path); `fail("not on this platform")` ends the build with
  `stop: unhandled exception: not on this platform`; `removeDirTree` passes when the directory is
  already gone.
- `installFile(source, "share/notes.txt")` and `installDirectory({ source, installSubdir })`
  place a file or a tree under the install prefix: `out/` of the project, or the directory
  `--prefix=<dir>` names (relative to the project root, or absolute). A file whose content is
  already there is left alone, and a path that leaves the prefix stops configure (`installFile:
  '../notes.txt' is not a path under the install prefix`). There is no uninstall: Zig's own is
  unimplemented at that commit (`Build.zig` `makeUninstall` panics with a TODO). There is no
  `addDirectoryArg` either, because `addFileArg` of a directory already is an input with
  everything under it: `ls` of one was reused, then ran again after a file was added two levels
  down.
- `executable({ defines: ["tier=3", "fast"] })` (and `library`) builds with `-d:tier=3 -d:fast`,
  which the program reads as `define("tier")` and `when (fast)` ([LANG.md](LANG.md) "Flags");
  this is where Zig has `addOptions`, a generated module of constants. The defines are part of
  the node's key: the program printed `fast 3`, and `slow 4` after `build.ms` named `["tier=4"]`.

The four groups above were measured 2026-11-19 on rtx, candidate of tree `c337b3b134df`: the 22
cases of `src/test/projectConfigCommands.ms` they add pass (129 of 129, 153 s), on a store that
earlier runs of the same file had filled. Not verified: macOS and Windows for any of them
(`clearEnvironment` on Windows is written and not run), a stdin above the 16 MiB a child's pipes
buffer, `installDirectory` over a tree with symlinks.

Each of these is pinned in `src/test/projectConfigCommands.ms` (59 tests, candidate of tree
`f8042fd5e`, rtx, 2026-11-10). A draft recompiler `build.ms` measured on a candidate of `b009bd13a`: `msc`
84 s then `Up to date` in 2.4 s; `stage2` built by `out/msc` in 68 s; `corpus` against `out/msc`;
`test -- src/utils/color.ms --tests-in-dir` reran after an edit to `color.ms` and was reused after
the revert. Not verified: Windows and macOS, a check over a whole suite.

### `configHeader` — a C header from values

`configHeader({ style, template, includePath, includeGuard })` generates a header, as Zig's
`ConfigHeader` step does. Styles: `Blank` (default, from the values alone, with an include guard
named from `includePath`), `Nasm` (assembler directives), and `AutoconfUndef`, `AutoconfAt`, `Cmake`
(each fills in a `template`; the template's `.h.in` becomes `.h` unless `includePath` is given).
Values: `addUndef`, `addDefined`, `addIdent`, and `addValue` for a boolean, an integer or a string
(a string is escaped as a C string literal, bytes outside printable ASCII as `\xNN`). A template
name with no value, and a value the autoconf styles never use, stop the build with
`<template>:<line>: error: unspecified config header value: 'NAME'` and
`<template>: error: config header value unused: 'NAME'`. `getOutputFile()` is the header and
`getOutputDir()` the directory a C compiler takes with `-I`; other nodes take either as a
`LazyPath`. The node's store key is the rendered text and the include path, so an unchanged
node is reused and a changed value or template renders and stores it again.

Differences from the reference: the generated-by line names the MetaScript build graph; a bare `#`
line in a template is kept as text where the reference crashes, and a nameless `#undef` is an
error; the 2 MiB template limit is fixed, with no option. Measured 2026-11-22 on rtx with
`src/test/projectConfigCommands.ms` (141 of 142 pass on the candidate, the one failure being
the `mscExe()` case, which also fails when the compiler is given as `./msc`): each style's text
for each value kind, the three error forms, reuse after no change and re-render after a template
or value change, and a C program built with `cc -I <getOutputDir()>` printing `42 hi 1`, then
`43 hi 1` after the value changed. The expected text was derived by reading the reference's
renderers, not by running Zig. Not verified: macOS and Windows, a template over `\r\n` lines,
non-ASCII template contents, nested `${}` beyond the cases the reference's own tests list.

### `objCopy` — a copy of a binary with sections kept, stripped or moved

`objCopy(input, options)` runs an objcopy over a `LazyPath` (typically `app.getEmittedBin()`), as Zig's
`ObjCopy` step does, with its options: `format` (`Bin`, `Hex`, `Elf`), `onlySection`, `padTo`
(raw binary only), `strip` (`Debug`, `DebugAndSymbols`), `compressDebug`, `extractToSeparateFile`,
`addSection`, `setSectionAlignment`, `setSectionFlags` and `basename`. `getOutput()` is the file,
`getOutputSeparatedDebug()` the `.debug` file beside it (null unless `extractToSeparateFile`). The
tool is the `llvm-objcopy` of the native toolchain bundle (`$MSC_NATIVE_TOOLCHAIN`, else the bundle
msc selects for a build: the one holding the identity its release pins); with no bundle it is `llvm-objcopy`, then
`objcopy`, from `PATH`, and a build with neither stops naming both. The store key is the tool, the
options and the content of the input, so an unchanged input is reused. `Elf` passes no output
format (the tool keeps the input's), `Hex` is the tool's `ihex`, and the separate debug file is
`--only-keep-debug` plus a `--add-gnu-debuglink` in the stripped file. Requests the node can
see are wrong stop the build at `build.ms`: `padTo` without `format: Bin`, `extractToSeparateFile`
without a `strip`, a section name with `=`. The rest is the tool's own refusal, printed as it is.

Measured 2026-11-22 on rtx with `src/test/projectConfigCommands.ms` (149 pass on the candidate, twice;
the objCopy cases fail on the compiler without the node) and a probe project whose `out/app` is
738832 bytes: `{ format: Bin, onlySection: ".text" }` gave 71102 bytes with no ELF header,
`{ strip: Debug }` 107400 bytes, taken from the store (`reused: app, stripped`) on the second
build, and `{ strip: Debug, extractToSeparateFile: true, basename: "tool" }` gave `tool` (107488
bytes, `.gnu_debuglink` = `tool.debug`) and `tool.debug` (652344 bytes). `{ compressDebug: true }`
failed with `llvm-objcopy: error: LLVM was not built with LLVM_ENABLE_ZLIB or did not find zlib at
build time`: the bundle's tool has neither zlib nor zstd. Not verified: macOS and Windows, `Hex`,
`addSection`, `setSectionAlignment` and `setSectionFlags` end to end (only their argument lists are
built), a system `objcopy` from `PATH`, an `only_section` that matches nothing (the tool writes an
empty file without an error), a non-ELF input with `Elf`.

### C and C++ sources on a compile node

An `executable` or a `library` takes what the graph produces or decides for its C side:
`addCSourceFiles({ root, files, flags })`, `addCSourceFile({ file, flags })`, `addIncludePath(dir)`
and `addCMacro(name, value)` (`Compile`, `std/build/graph.ms`), Zig's `Module.addCSourceFiles`,
`addCSourceFile`, `addIncludePath` and `addCMacro`. A source or an include directory is a
`LazyPath`, so it may be another node's output: a file of `writeFiles`, the directory of a
`configHeader`. C that a module names itself keeps using `@compile` and `@include`; the node form
is for a path that exists only while the graph runs, or a flag that an option chooses.

The node compiles nothing itself. It passes switches to the `msc build` it runs, and the compiler
builds each source through the path `@compile` uses (`compileNamedSources`,
`src/compiler/compile.ms`), so a source has the same object cache, the same C++ detection by
extension and the same place in the build's depfile. The switches are the compiler's own and work
by hand: `--compile=<file>` (Nim's `--compile:`), and `--cflags=<flags>`, which sets the flags of
every `--compile=` after it until the next `--cflags=` (the rule of Zig's `-cflags … --`). An include
path and a macro travel as `--passC=-I<dir>` and `--passC=-D<name>=<value>`, so they reach the
emitted C of the modules too, which is what lets a module `@include` a generated header.

Refused by name: an absolute path in `files` (`addCSourceFiles takes paths relative to root, and
'/tmp/add.c' is absolute`), a flag or a macro value with whitespace (the switches are split at
spaces), and `--compile=` under `--hcr` (a C source has no image to go to; name it with `@compile`
in the module that calls it).

Not ported, each until a build needs it: Zig's `language` override (C++ is told by the extension),
a library of C sources with no `.ms` entry (give it a module, which may export nothing a caller
uses), and `root` defaulting to the package directory (it is required, because `path()` resolves
against the file that calls it and a function cannot see its caller's).

Measured 2026-12-06 on a candidate of tree `6a0fc762ae46`, the eight `cSourceChecks` cases of
`src/test/projectConfigCommands.ms` (`--c-sources`), on rtx (Linux x86_64), and on m1m (macOS arm64)
with the same sources before they were committed; all eight fail on the installed `98e1d514443`
(`Property 'addCSourceFiles' does not exist on type 'Executable'`, `unknown option
'--cflags=-DONE=41'`). An executable with a C++ group under `-std=c++17 -DBF_CPP_ONLY`, a C group
without flags, a C file from `writeFiles`, a `configHeader` directory on its include path and a
macro prints `105 12 7`; a second build prints `reused: … app`; an edit of the C source gives
`106 12 7`; `-Dbias=200`, which changes the generated header, gives `206 12 7`; `--dry-run` shows
`--cflags=-std=c++17 -DBF_CPP_ONLY --compile=…/mul.cpp --cflags= --compile=…/add.c --cflags=
--compile=…/gen.c`; an executable that links a `library` built from a C source prints `106`.
Not verified: Windows, `--target=js` and the Raiser (by reading, neither reads the switches), a cross target, a
source group of more than a few files, and `--compile=` with `msc test`.

### The headers a library installs

A `library` names the headers that belong to it: `installHeader(source, destRelPath)`,
`installConfigHeader(configHeader)` and `installLibraryHeaders(otherLibrary)` (`Library`,
`std/build/graph.ms`), Zig's `Compile.installHeader`, `installConfigHeader` and
`installLibraryHeaders`. They form one tree, a `writeFiles` node the library holds
(`getEmittedIncludeTree`), and two consumers read it. An `executable` that names the library in
`link` gets the tree on its include path (`--passC=-I<tree>`) and depends on it. `installArtifact`
of the library copies the tree under `<prefix>/include` beside the archive. Both are decided when
configure reads the graph (`installedHeaders`, `src/compiler/build/configure.ms`), not when
`executable()` is called, so a header installed after the executable was made still reaches it, as
Zig resolves the tree when it serializes the graph (`lib/std/Build/Serialize.zig:1152` at
`16d31ceed5`). A destination that leaves the include directory stops configure (`installHeader:
'../add.h' is not a path under the include directory`).

Not ported: `installHeadersDirectory` (a filtered copy of a directory, which `writeFiles` lacks;
`glob()` with `installHeader` builds the same tree) and `getEmittedH` (msc writes no C header for a
module). A `library` has no `link` of its own, so a library compiled against another's headers
names them with `addIncludePath(other.getEmittedIncludeTree())`; that form was not run.

Measured 2026-12-08 on rtx (Linux x86_64) with a candidate of tree `0b37134468d8`, the seven
`headerChecks` cases of `src/test/projectConfigCommands.ms` (`--headers`): an executable whose C
source includes `<bf/add.h>` and `<bf/config.h>`, with no include path of its own and both headers
installed on the library after `executable({ link: [clib] })`, prints `103`; a second build prints
`reused: … user`; an edit of `add.h` gives `1103`; `-Dbias=200`, which changes the config header,
gives `1204`; an executable linking a library that forwards those headers prints `1008`;
`msc build --prefix=<dir>/stage staged` leaves `include/bf/add.h`, `include/bf/config.h` and the
archive `staged` in the stage. On the installed `7fd2d75948d` the fixture stops at `Property
'installHeader' does not exist on type 'Library'`. Not verified: macOS and Windows, a header in a
module's `@include`, and an install over a tree that already holds other headers.

### A dynamic library node

`library({ linkage: Linkage.Dynamic, entry })` builds a shared library, Zig's `addLibrary({ .linkage
= .dynamic })`. `Linkage.Static` is unchanged (`--app=staticlib`, file `out/<name>`).

| target | file | what the build records |
|---|---|---|
| Linux, FreeBSD, Android | `lib<name>.so` | `-Wl,-soname,lib<name>.so` |
| macOS, iOS | `lib<name>.dylib` | `-Wl,-install_name,@rpath/lib<name>.dylib` |
| Windows | `<name>.dll` and an import library `<name>.lib` | `-Wl,--out-implib,<name>.lib` |

The file stays in the store and is installed under `out/` when it is the invocation's target or
an `installArtifact` names it (above).

Any other target stops with an error naming it. An `executable({ link: [lib] })` links the one file
by path, and off Windows adds `-Wl,-rpath,<the library's directory>`; on Windows it links the import
library. The library's system libraries (`linkSystemLibrary`) apply to its own build and are not
forwarded to the executable, as the static twin's are. `installArtifact` copies a dynamic library
under its emitted name (`libfoo.so`), not the install node's name, flat under the prefix like every
artifact. Nothing rewrites an rpath at install time, so an installed executable finds an installed
library only through what the loader already searches. On Windows a `runArtifact` puts the
directory of each dynamic library the executable links, transitively, in front of the child's
`PATH`. A dynamic `library({ from })` names a prebuilt shared library: it is linked by path with the
same rpath and installed under its basename, and no soname is set because msc did not build it.

Module init belongs to the library. A dynamic library initialises itself when the loader maps it
(a constructor off Windows, `DllMain` on `DLL_PROCESS_ATTACH` on Windows), so an executable that
links it reads the library's module state already set: a library whose `lib.ms` imports a module
that prints `second ran`, prints `lib ran` and returns `42` from `libGet` gave, before the change,
`exe` / `1` (the executable's `MsMain` and the library's own were the same name, and no init ran),
and gives `second ran` / `lib ran` / `exe` / `42` after it (Linux rtx, with a candidate of this
change; the macOS run of the same pin matches). A C host that `dlopen`s it prints
`second ran` / `lib ran` / `loaded` / `42`. A second init or destroy is a bug in its caller and
stops the program naming the module (NIM-REF RT-57): a host that also calls `MsMain` exits 1 with
`Error: <module> initialised a second time: an image initialises once, through one MsMain`, and
one that calls `MsDestroyGlobals` twice with `… destroyed its globals a second time …` (Linux rtx,
candidate of this change; the installed `e5ca4b285634` printed `42` for both). A static library has no loader,
so its host calls one function; `--main-prefix=<p>` (the reference's `--nimMainPrefix`) names it
`<p>MsMain`, `<p>MsDestroyGlobals`, `<p>msDrainAtExit` and `<p>msReportOrphanFailures`, so they
cannot be the executable's own. A static library keeps its internals to itself (NIM-REF RT-60):
every symbol its objects define with hidden visibility is renamed `MsL<p>_<name>` in the archive,
so a MetaScript executable that links it keeps its own modules, std and runtime apart from the
library's, as two Zig artifacts do (a Zig static library is one object whose non-exported symbols
are local). A program that prints its `platform.length`, calls `libMsMain()` and prints the
library's `libGet()` and `libPlat()` printed `exe 5|second ran|lib ran|42|5` on Linux rtx,
`exe 6|…|6` on m1m and `exe 7|…|7` on d87 (Windows), where the merged archive stopped with
`Error: SstdZcoreZsystemZindexOms initialised a second time`; with no call the library's state
reads `exe,0`. A static library builds native objects and refuses `--lto`: an LLVM 23 bitcode
archive failed both system linkers (`ld.bfd: … error adding symbols` on rtx, Apple `ld`: `could
not parse bitcode … Producer: 'LLVM23.1.4'` on m1m), and a native `--release` archive links
through `cc` there. A library node passes no prefix: the
graph has no field for an `msc` option, and Zig's `Compile` has none either, so a prefixed archive is built by
hand with `msc build --app=staticlib --main-prefix=<p>`. A library's `cmdCount`, `cmdLine`,
`gEnv` and `msProgramResult` are weak definitions, because the prefixed entry pulls the library's
dispatcher into the executable's link, which defines them too. A library does not export its module inits: inside a MetaScript executable on Linux the library's
own calls to a std module's init bound to the executable's same-named one, which was already
guarded, so the library's copy of that module stayed zero. A library whose export returns
`platform.length` (`std/process`) and an executable that links it printed `0|5` with the inits
exported and `5|5` without (Linux rtx, `libraryInitChecks`, `--library-init`). The
load-time init claims no loop thread: the loader's thread is not the host's. Targets with no loader (`wasm`,
`emcc`, `bare`, `solana`) and the mobile targets (`ios`, `android`) get no load-time init: their
host calls `MsMain` once it has prepared what the top level uses, as the Android hosts of neon and
ion do (`cacheJni`, the loop and the asset manager before `MsMain`), because the loader would run
the top level at `dlopen`, before `JNI_OnLoad`. The `DllMain` branch is written and not run.

Measured 2026-12-09 on rtx (Linux x86_64) and m1m (macOS arm64) with a candidate of this change,
the cases of `dynamicLibraryChecks` in `src/test/projectConfigCommands.ms` (`--dynamic-library`).
On the installed `e55a47351bb0` the group fails at its first case (the plan has no `--app=lib`) and
at the next, which finds no `libdyn.so`; the node still builds the archive `out/dyn`. On the
candidate 17 cases pass on Linux and 14 on macOS: `file` reports a shared object with SONAME
`libdyn.so` (macOS: `otool -D` prints `@rpath/libdyn.dylib`); the executable records `NEEDED
libdyn.so` and a RUNPATH of `out/` (of the library's stored directory since 2026-12-14: 16 of 16
cases on rtx and no failing case on m1m with a candidate of the compile-store change), runs from `env -i` and through `runArtifact`; the static twin
records no NEEDED; with a dynamic library the executable's plan has no `--passL=-lm` and with the
static twin it has; an edit of the library's source rebuilds the library and the executable, and
`-Dshared=false` rebuilds the library as an archive. A prediction outside the pins held: with
soname and rpath the executable runs, fails with `cannot open shared object file` once the
library file is moved, and runs again under `LD_LIBRARY_PATH`.

Not verified: Windows, which is written and not run (the import library, linking it, the `PATH`
entry); ARM64 Linux; a library that links another. Not ported: versioned `.so.X` names and their
symlinks, `addRPath`, an `install_name` override, `win32_module_definition`, and the `bin/` and
`lib/` install split.

### Formatting as a node

`msc fmt <path>…` takes files and directories, and `fmt({ paths, excludePaths, check })`
(`std/build/graph.ms`) is the node that runs it, as Zig's `zig fmt` and `std.Build.addFmt` do. A
directory is walked for names ending `.ms`, `.cms`, `.jms` or `.rms`; names starting with `.`,
symlinks and other files are left out, and a file named on the command line is taken whatever its
name. On 2026-12-08 the installed `d87e5cdf672a` read 216 of the 217 `.cms`, `.jms` and `.rms` files under `std` and `src` with `msc fmt --check` and refused `std/process/index.jms` (`fmt refused`: it changes `extern` into `platform`; inbox card `2026-12-08-fmt-drops-extern-from-a-static-extern-class-field.md`); the lossless lane (`src/test/fmt/run.ms`) walks `.ms` only. `--check` lists each unformatted file as `Unformatted <path>` and exits 1; without it the files
are rewritten and listed as `Formatted <path>`; a file already formatted prints nothing. A file reached
by several paths is formatted once. `--exclude <path>` (or `--exclude=<path>`) leaves a file or a
directory out, and one that does not exist is skipped. An unformatted file, a file that does not
parse and a path that does not exist are each reported and the run goes on, exiting 1 once at the end.

In the node a source path is passed as its resolved text and a generated path (a `writeFiles`
directory) as a file argument, so the node depends on its producer. The node is never reused: it runs
on every build, because a formatter's input is a tree the graph does not hash.

Not ported: `--stdin`, `--ast-check`, `--color`, `--zon` and `--stats`. Where Zig's walk stops at an
I/O error on one file, ours goes on to the next entry.

Measured 2026-12-08 on rtx (Linux x86_64) with a candidate built from the slice, the twelve `fmtChecks`
cases of `src/test/projectConfigCommands.ms` (`--fmt`): a walk of a directory with a dot directory, a
text file, a symlinked directory, an excluded directory and a `.cms` file lists the three unformatted
sources; several paths with one file named twice and an excluded file list each file once; a missing
path and a file that does not parse are named while the others are still listed; a node with `check`
fails naming each file, one over a generated path names `gen.ms`, one without `check` rewrites three
files, and after that the check node passes and prints nothing; a file edited after a pass is caught
again. On the installed `d87e5cdf672a` the command refuses a second path or `--exclude` and `std/build`
has no `fmt`. Not verified: macOS and Windows (the pin skips Windows).

### Running a binary built for another target

`runArtifact` of an `executable` built for another target first starts the binary as it is, as Zig's Run
step does. Only when that start fails as "not executable here" (ENOEXEC, or the not-found a missing
dynamic linker gives) is an executor chosen from the producer's `{ os, cpu, abi }` and the host, so a
host that already runs the binary needs no switch. Each emulator runs only under its switch of
`msc build`, with a `-fno-` form: `-fqemu`, `-fwine`, `-fwasmtime`, `-fdarling`, and `--libc-runtimes <dir>`.

| target on this host | executor | command |
|---|---|---|
| same os and cpu | none: the start error stands | |
| macOS x86_64 on macOS aarch64 | none (Rosetta runs it): the start error stands | |
| linux, another cpu, linux host (x86_64, aarch64) | `qemu-<cpu>` | `qemu-<cpu> [-L <dir>/<cpu>-linux-gnu] <binary>` |
| wasm32 | `wasmtime` | `wasmtime --dir=. -Sinherit-env <binary>`, `WASMTIME_BACKTRACE_DETAILS=1` unless set |
| windows, the host's cpu, other host os | `wine` | `wine <binary>`, `WINEDEBUG=-all` unless set |
| macOS, the host's cpu, other host os | `darling` | `darling <binary>` |
| anything else | refused | "the host system (<host>) is unable to execute binaries from the target (<target>)" |

The `-L` is given only for a linux gnu target, which links glibc dynamically; a musl target links
`-static` (the bundle's `.cfg` files). Without `--libc-runtimes` a gnu target under `-fqemu` is refused
naming `--libc-runtimes`. Without the switch the run fails with "unable to spawn foreign binary
'<path>' (<target>) on host system (<host>)", naming the switch. When the emulator itself cannot be started
the run fails with "unable to spawn interpreter <name>" and the system's message.

`runArtifact(app, args, { expectExitCode: 0, skipForeignChecks: true })`, a run that checks its result, is
skipped instead of failing when no executor is available: the node is `skipped`, its dependants are
`transitive skip`, the build exits 0, and `--summary=all|new|line` reads "(K skipped)". The default
`--summary=failures` prints nothing with no failure, as Zig's does. A run that checks nothing is not skipped
by the option and its refusal does not name it. A run with `env` or `clearEnv` whose target is foreign is
started directly with the environment set on the child, because `/usr/bin/env` would hide the failed
start behind `sh`'s status, so it is intercepted like any other.

Not ported: `-frosetta` (in Zig it only changes arguments of the child; Rosetta adds no interpreter, so
the switch would read nothing here); Zig's `bad_dl` answer and qemu for a same-cpu glibc binary whose
dynamic linker is missing (the start error stands); targets outside the bundle's.

Measured 2026-12-09 on rtx (Linux x86_64) with a candidate built from the slice, the sixteen
`foreignRunChecks` cases of `src/test/projectConfigCommands.ms` (`--foreign-run`): 16 pass, 0 fail; on the
installed `msc` the first case fails with `unknown option '-fqemu'`. Every emulator in those cases was a
fake script on `PATH` that prints its name, arguments and one variable: no real qemu, wine, wasmtime or
darling ran. The host's `env` is uutils coreutils 0.10.0, whose `env` of a file of another format exits 127
through `sh` rather than 126, so no exit status of `env` is relied on. Not verified: macOS and Windows
hosts; a macOS host reports a Mach-O of another cpu as EBADARCH, which `std/process` does not name (the
executor adds nothing there).

### System integration options and search prefixes

`systemIntegrationOption("zlib", { default })` returns whether this build uses the system's copy of a
library: `-fsys=zlib` gives true, `-fno-sys=zlib` false, otherwise `default`, otherwise false. A name
given on the command line that `build.ms` never declares stops the build, as Zig's does:
`the command line gives -fsys=nope, which build.ms does not declare; it declares the system integrations zlib`.
`msc build --list` shows each declared one as `-fno-sys=zlib  system integration, enabled (-fno-sys disables)`.
`--search-prefix <dir>` (repeatable) is where `findProgram(names, paths)` looks first, in `<dir>/bin`,
then on `PATH`, then in `paths`; an absolute name is returned as it is, and when nothing is found the
build stops with `findProgram: no program named 'no-such-tool-xyz' found; searched --search-prefix <dir>/bin; PATH; no extra directories`.
The result is the real path, so a build with a `findProgram` call is configured again each time.
Each `executable` and `library` node also passes the prefix's `include` and `lib`, when they exist, as
`--passC=-I<dir>/include` and `--passL=-L<dir>/lib` (seen in `--dry-run`); a prefix that is not a
directory, or has whitespace in its path, stops the node naming it.

Measured 2026-11-22 on rtx with `src/test/projectConfigCommands.ms` (161 pass on the candidate,
twice; the new cases fail on the compiler without them): enabling, disabling and defaulting an
integration, both undeclared forms, the `--list` line, a prefix's `bin/cat` taken over the one on `PATH`,
`PATH` and `paths` lookup, the not-found message, and the include/lib flags in a dry run. Not
verified: `--libc` and `--system <dir>` (not ported, see "Not ported from Zig's build system"; they
stay unknown options) and a C compile that actually uses a prefix's header.

`linkSystemLibrary(name, { usePkgConfig })` on an `executable` or a `library` (`std/build/graph.ms`)
links a library the build does not make, Zig's `Module.linkSystemLibrary`. The node asks when it
runs, never at configure (`systemLibraryFlags`, `src/compiler/build/execute.ms`): with
`UsePkgConfig.Yes`, the default, it runs `$PKG_CONFIG` (else `pkg-config`) `--list-all` once per
build, finds the package by Zig's rule (`pkgConfigName`: the exact name, then ignoring case, then a
`lib` prefix or a `.0` suffix, then without `-1.0`), and passes what `<package> --cflags --libs`
prints: `-I` and `-D` as `--passC=`, `-L`, `-l` and `-Wl,-rpath,` as `--passL=`. When pkg-config
cannot run, does not list the package or exits with an error, the node links `-l<name>`, which the
linker finds in a `--search-prefix`'s `lib` (above) or in the toolchain's own directories.
`UsePkgConfig.No` links `-l<name>` without asking; `UsePkgConfig.Force` stops the node instead of
falling back (its message holds `package not found: bfsys`). An executable also links the
system libraries of each `library` in its `link`, each name once, after the libraries themselves.
The answer is part of the node's switches, so a changed answer builds the node again.

Any other flag pkg-config prints is dropped, and stops the node under `Force`; `-pthread` is dropped
in both, as Zig's parser notes it and passes nothing. Not ported, each until a build needs it:
`needed`, `weak`, `preferredLinkMode` and `searchStrategy`, which are switches of Zig's own linker
driver. With `Force` and no pkg-config to run, the node is written to stop naming the program, where
the reference asserts (`lib/compiler/Maker/Step/Compile.zig:349` at `16d31ceed5`).

Measured 2026-12-07 on rtx (Linux x86_64) with a candidate of tree `43a7fc89ee99`, the nine
`systemLibraryChecks` cases of `src/test/projectConfigCommands.ms` (`--system-library`), where
pkg-config is a script that answers from two files and the library is an archive a `library` node
built: an executable whose C source includes `<bfsys.h>` prints `21` with the answer
`-I<prefix>/include -L<prefix>/lib -lbfsys -DBF_SYS_SCALE=3 -pthread`; a second build prints
`reused: … app`; the answer with `=4` gives `28`, and `--dry-run` shows
`--passC=-I<prefix>/include --passL=-L<prefix>/lib --passL=-lbfsys --passC=-DBF_SYS_SCALE=4`; an
executable linking a static `library` that names the system library prints `8`; with the package
unlisted and `--search-prefix <prefix>` the switches are `--passL=-lbfsys --passL=-L<prefix>/lib
--passC=-I<prefix>/include` and it prints `7`, as it does with `PKG_CONFIG` naming no file;
`-Dmode=force` stops with `package not found: bfsys`; `UsePkgConfig.No` leaves the script's call
log unchanged. On the installed `7fd2d75948d` the fixture stops at `Module 'std/build' has no
export 'UsePkgConfig'`.

The library's file is an input of the node: with the archive in `<prefix>/lib` replaced by one whose
function returns 6 instead of 5 and no switch changed, the next build runs `app` again and prints
`6`, and a build after that prints `reused: … app` (the last two `linkedLibraryChecks` cases,
`--linked-library`, same host, a candidate of tree `53025ed434d1`; before the fix the node printed
`reused: app` and the old value). What the compiler counts as a file the link reads:
[BUILD-CACHE.md](BUILD-CACHE.md) "A library the link reads". Not verified:
macOS, Windows (the cases are skipped there), a cross target, a real `pkg-config`, an answer with
`-Wl,-rpath,` or with a flag that is dropped, and `Force` with no pkg-config to run (the last three
are read from the code).

On Windows `findProgram` tries the name as written, then with each suffix of `PATHEXT` among `.bat`,
`.cmd`, `.com` and `.exe` (`programIn` in `src/compiler/build/configure.ms`). Measured 2026-11-22 on
d87 (native Windows) with a candidate of the change that landed as main `34894c78179`:
`src/test/projectConfigCommands.ms` 160 pass, none failing, among them `cat` found on `PATH`; on
2026-11-25, with the aged-scratch case added since and named with its drive, 161 pass. Not
verified there: a case that isolates one suffix (that `PATH` held no file named plain `cat` was not
checked), a `.bat` or `.cmd` tool, and the cases the file skips on Windows (a project reached through
a linked directory, a C file compiled against a `configHeader`, `objCopy`).

`--sysroot <dir>` (or `--sysroot=<dir>`) gives each `executable` and `library` node
`--passC=--sysroot=<dir>` and `--passL=--sysroot=<dir>`, after the toolchain's own configuration, so the
given root wins: with the bundle's `x86_64-linux-gnu.2.31.cfg`, `clang -###` printed `"-isysroot"
"<given dir>"` for the compile and `"--sysroot=<given dir>"` for the `ld.lld` link, against
`"-isysroot" "<bundle>/runtime/x86_64-linux-gnu.2.31"` without it. A path that is not a directory, or
has whitespace, stops the node naming it. The bundle's configuration names its own headers
(`-nostdinc`, `-isystem`) and libraries (explicit paths, `-nostdlib`), so a root that lacks them does not
break a Linux build: a `--sysroot` on an empty directory built `app` all the same (measured on rtx,
`src/test/projectConfigCommands.ms`, 166 pass on the candidate twice, the five sysroot cases failing
without it). The flag therefore matters for toolchains that rely on the root (`--cc=` a system clang
or gcc). Not verified: macOS, where the toolchain already passes `-isysroot <SDK>` before the user's
flags and the two roots may both apply (read from the code, not run), and a system compiler using the root.

### Not ported from Zig's build system

Read against `std.Build` and its build runner at Zig `738d2be9d`, 2026-11-22. None of these is a
node or a flag here; each line says why:

- `CheckObject` tests what a linker wrote into an object file; msc has no linker of its own to test.
- `TranslateC` turns a C header into a module; `@include` reads a C header directly.
- `Options` (`addOptions`), a generated module of constants: `defines` give the program its
  build-time values (above).
- `--fuzz`: `msc test` has no fuzzer.
- `--libc <file>`: msc takes no description of a libc; the bundle's configuration names each
  target's headers and libraries itself.
- `--system <dir>`, packages read from a directory fetched beforehand: the package manager has no
  such mode.
- `--webui` and `--time-report`: not built. `--summary=all` prints each node's time (above).
- An uninstall step: the reference's own is unimplemented at that commit (above).
- Two versions of one package in a graph are refused, because a name resolves to one directory for
  the whole build (see `msc.lock`).
- `Fmt`'s `--stdin`, `--ast-check`, `--color`, `--zon` and `--stats` (see Formatting as a node).

`objCopy`'s `compressDebug` is ported and fails with the bundle's `llvm-objcopy`, which has no zlib
(above).

### The compiler built plainly and through its graph

What `msc build msc` (the root `build.ms`) gives over `msc build src/index.ms --danger --lto=off
--output=out/plain/msc`, five steps in a fresh clone each. The edit is one word of a diagnostic
string in `src/compiler/compile.ms`, taken back with `git checkout`. Measured 2026-11-19 on rtx
(32 threads, nothing else running: load 0.6 at the start, 3 to 7 while the builds themselves ran),
tree `c19dbcc5c947`, builder the gate checkout's `msc` (`0a7e7c56b830`), two rounds, the plain
column first in round 1 and the graph column first in round 2:

| step | plain, round 1 / 2 | graph, round 1 / 2 |
|---|---|---|
| first build | 48.1 s / 52.8 s | 58.3 s / 53.2 s |
| no change | 0.2 s / 0.3 s | 0.9 s / 0.9 s |
| after the one-line edit | 39.4 s / 42.4 s | 41.1 s / 40.9 s |
| back to the earlier state | 33.6 s / 37.5 s (`link restored`) | 0.9 s / 0.9 s |
| the edit again, seen before | 34.5 s / 38.5 s (`link restored`) | 0.3 s / 0.3 s |

A build of a new state costs the same either way, and a no-change build is 0.6 s slower through
the graph (the configure run). The graph wins where the plain build has only its latest output:
a state built before comes back from the store of built outputs in under a second, where the
plain build takes 34 to 38 s and prints `link restored`. Not verified: where the plain build
spends those seconds, and the same table on macOS and Windows, with LTO, or on a host with other
work.

Two builds of the compiler at once in one tree, into one output path, need no lock between them.
Measured 2026-11-19 on rtx with other jobs on the host (load 9 to 43), tree `b7a25e3d8202`, three
pairs from an empty cache and three pairs after a one-line edit, plain and through the graph: all
24 builds exit 0, the output of every pair runs, and the store keeps no scratch directory. The two
builders of a pair share no work: through the graph each took 49 to 52 s from an empty store where
one alone took 53 s, so a pair costs the CPU of two builds, and a lock would only have the second
wait those seconds and then reuse the first's output. None is built, because no failure is left
for one to prevent and `std/fs` has no file lock. Not verified: macOS and Windows, more than two
builders at once, and a pair with one builder killed midway.

### Recompiler's gate lanes as nodes

Recompiler's root `build.ms` declares one log-producing node per land-gate lane (`lanes`, selected
by `-Dlanes=`, tested compiler `-Dsubject=`, time limit `-DlaneLimit=`), the reruns of a new red
(`reruns`, `-Drerun=`, `-DrerunBase=`) and the verdict (`gate`, `tools/gate.ms`). `tools/gate.ms run`
gates every land through them; `tools/gate.sh`, which drove them while both existed, was deleted on
2026-12-16, so each comparison with it below records the migration, not today's tree. What the code
cannot say, measured on rtx, 2026-11-13, builder `fca3f0a80cc6`:

- **A lane node never fails; its log ends `SECS= RC= END`.** A node that fails stores no output, so
  a red lane would leave the verdict nothing to read. The time limit therefore lives in the lane's
  wrapper, which polls as `tools/gate.sh` `bounded` does, kills the process group (on Windows
  each of its process trees first, `taskkill //T //F`, as `kill_group`) and writes `TIMEOUT after
  Ns, process tree killed`; the node's own `timeout` is a backstop 60 s later. `-Dlanes=lsp
  -DlaneLimit=3`, 2026-11-14: on rtx `TIMEOUT after 3s, process tree killed`, `SECS=3`, `RC=137`,
  no compiler process left; on d87 the same three lines. Without the limit the lane ran 55 s on
  rtx (`RC=0`) and 110 s and 134 s on d87 (69 of 69, then 68 with `a module the second build.ms
  global import reaches sees the first one only` timing out after 10 s).
- **The reruns are a second build, not work inside the verdict tool**, because `std/process` refuses
  `ownProcessGroup` on Windows and a rerun made by the tool could not kill a hung process tree there.
  `tools/gate.ms --rerun-with=<msc>` reads the changed paths from git, plans, runs
  `msc build -Drerun=… -DrerunBase=<merge base> reruns` and judges both sides' logs. Tree
  `a5471a26e199` with a bug seeded in `src/lexer/chars.ms`, load 26 to 52: 94 s including main's
  candidate, `tests · 8 red · 7 new · 1 not the slice's`. Not run for real: the corpus, san, tsan,
  guard, hcr, lsp and suite rerun commands. The plan names a lane's subjects between `,` and `;`,
  so a name that holds either is not judged, except in the lsp lane, whose rerun is the whole lane
  (`lsp=lsp`): a land-form gate on rtx, 2026-11-15, had the scenario `a module a build.ms global
  import reaches does not see the global import, as in batch checking` red once, and its shadow
  line read `gate.sh 2 red · 0 new · 2 not the slice's … gate.ms 2 red · 1 new · 1 not the
  slice's`; `tools/gateTest.ms` pins such a name (red on the tool before, green after, on m1m).
- **Main's side is built in `out/gate-main` of the gating checkout**, a worktree of the merge base
  that runs the same `reruns` build. Rejected: one candidate of main shared by every gate on the host
  under a lock, as `gate.sh` keeps in `~/.metascript/gate-main/<tree>`, because `std/fs` has no file
  lock; the cost is one build of main's candidate per gate that reruns anything.
- **`tools/gate.sh` runs the new reds of a lane again through `reruns` when the lane ran through the
  graph, and keeps its shared candidate of main**: `msc build -Drerun=<lane>=<subjects>
  -Dsubject=<compiler> reruns` once in the gating checkout and once in
  `~/.metascript/gate-main/<tree>` under that directory's lock, no `-DrerunBase`, then the same
  judgement over `out/reruns/<lane>.<run>.log`. Each run has a third of `GATE_TRIAGE_LIMIT` (400 s),
  where the direct reruns share the whole of it. A run that timed out is named (`triage: run 1 in
  <tree> timed out after 400s`) and left out, and a red is judged on the runs that finished, two a
  side at least; with fewer its reds stay the slice's (`<subject> finished fewer than two reruns on
  a side`). On q1213231934-mac the first run of both sides timed out on the cold build of the
  guard programs and the second and third took 197 s, so `jsDeclarationConsumers [drc]`, red on
  main in both finished runs, was kept on the slice as "never ran". Two fresh checkouts of `d44461f9a` on rtx at once,
  2026-11-18, `--lanes build,guard,corpus,san`, the host otherwise idle at the start:

  ```
  direct   guard 4m06s · 11 red · 1 known · 10 not the slice's   corpus 43m09s · 8 red · 4 known · 4 not the slice's · 12530/12538   san 25m55s · 2 red · 1 known · 1 not the slice's · 2678/2680   GREEN 78m25s
  graph    guard 4m55s · 10 red · 1 known ·  9 not the slice's   corpus 43m18s · 8 red · 4 known · 4 not the slice's · 12530/12538   san 25m22s · 2 red · 1 known · 1 not the slice's · 2678/2680   GREEN 79m29s
  ```

  Thirteen names (eight guards, four corpus cells, one san cell) read `red on main 3/3` on both
  sides. The rest differ as flakes do: `actorChurnReap [drc]` is `red 1/3 on this candidate, 0/3 on
  main` through the graph and `red on main 1/3` direct, and `rcFamilyMismatchAborts [drc]` was red
  in the direct guard lane only (0 of 3 on both). The graph side's checkout held
  `out/reruns/{guard,corpus,san}.{1,2,3}.log`, the direct one none. Not run through `gate.sh`: a
  rerun of tests, suite, hcr, lsp and tsan, a rerun that reaches its limit, and a red that is the
  slice's (red twice on the candidate, never on main).
- **The tsan lane takes the san lane's log as an input**, because it reads the `out/corpus/threaded.txt`
  that san run wrote for the same compiler and selection. A checkout of `a5471a26e199` with this
  `build.ms`, `MSCORPUS_ONLY=400-actorHeapStr,401-actorSharedActorField msc build -Dlanes=san,tsan lanes`:
  with the edge, san `2 pass`, then tsan `2 pass`; without it they start together and tsan ends
  `✗ TSan lane: no out/corpus/threaded.txt`, `RC=1`. No other order is declared: `gate.sh` runs its
  lanes in phases (`PHASES`) and stops later phases on a new red, which is the driver's policy.
  Rejected: chaining the phases through their logs, because a log differs on every run and one
  edited shell script would then rerun the corpus.
- **The bundler-plugin check runs against bundlers a node installs into its output directory**
  (`npm ci` on a staged copy of `tools/bundler-plugin/harness`), where `gate.sh` installs into the
  checkout. A checkout of `a5471a26e199` with these nodes: the install `added 88 packages in 539ms`,
  the check 33 s at load 6 (45 to 100 s at load 39), native `188` of `188`; a second run reuses all
  three nodes in under 1 s; an edit of `vite.d.ts` reruns the self-test and the check and reuses
  the install. The consumer cells gave 6 of 7 on rtx, `rollup-watch-established` being red with
  `gate.sh`'s own layout too (8 of 8 runs). The check still links `tools/bundler-plugin/node_modules`
  (ignored) to that directory, because the adapters resolve bare imports from their own directory.
  It runs after `test.test.mjs`, whose self-test executes `gate.sh`'s `run_tools_lane` in the
  checkout and rewrites that link: run together, the check failed once with
  `Cannot find package 'magic-string'`.
- **The suite and tier nodes declare `maxRss`** (8e9 and 6e9), which admits them by RAM in place of
  `gate.sh`'s `TEST_JOB_KB` estimate of 3.5 GB. Tree `9d23d79b32ed`, 16 cores,
  `msc build --summary=all -Dlanes=suite,tests lanes`, 687 s, every `RC=0`:

  ```
  +- lane suite success 8m MaxRSS:5G
  +- lane tests.js success 3m MaxRSS:3G
  +- lane tests.handoff success 10m MaxRSS:4G
  +- lane tests.lang success 3m MaxRSS:4G
  +- lane tests.fmt success 21s MaxRSS:700M
  +- lane tests.c0 success 7m MaxRSS:4G
  ```

  (`checker3pass` and `helpers` 3G, `c1` and `c2` 4G, `crypto` none.) The summary rounds a peak down
  to the gigabyte, so the bounds leave at least 20 percent over the real peak; a tier that grows past
  its bound fails as `peaked at …, above its declared maxRss`, and the bound is then measured again.
  `-Dlanes=tests --maxrss=5G` stops before anything runs: `lane tests.js: declares maxRss 5722 MiB,
  above the 4768 MiB this build may use`. The bound covers a node's largest process (`ru_maxrss`),
  so it says nothing for a lane that runs many compilers at once (corpus, san, guard), and the cap
  is the host's total RAM, not what other gates on the host leave free, which is what `gate.sh`
  reads from `MemAvailable`.

- **The solana replays report missing modules as one red, and the modules' lockfile is one of their
  inputs.** `tools/solana/node_modules` is untracked: a gate checkout and a worktree are given a copy,
  a bare copy of the tree has none. Tree `b4b6da6bdc5`, 2026-11-15, `msc build -Dlanes=solana lanes`
  then `tools/gate.ms`, three times in one directory: without the modules, 109 s,
  `solana · 1 red · 0 known · 1 new`, `new: replay-deps` (the line `gate.sh` prints; before, the same
  state gave 15 reds, one `Cannot find package '@solana/kit'` per replay); with them copied in, 4 s,
  `0 red`, the replays ran and every program build was reused; removed again, 1 s, the first run's red
  log reused. A lane log that records a red is a node that succeeded, so it is reused until an input
  changes: without `tools/solana/node_modules/.package-lock.json` among the inputs, the run after the
  copy ended in 3 s with the same `replay-deps` red. A path that does not exist is accepted as an
  input and changes the node's key when it appears.
- **The builder is a copy of the installed compiler placed in the tree**, as a gate checkout has
  (`./msc`), because a compiler reads the std beside it and `src/` may import std newer than the last
  sync. Tree `b4b6da6bdc5` with the installed `2e3db04cfb2` run from its own directory:
  `Cannot resolve module 'std/process/native'`, `0/63 steps succeeded`; the same binary copied into
  the tree built the candidate and ran the lane above.

- **`GATE_GRAPH_LANES="boundary build cache corpus crypto fmt guard hcr lsp san solana suite tests tools tsan"`
  makes `tools/gate.sh` run those lanes as these nodes**: the gate's builder runs `msc build -Dlanes=<lane> -Dsubject=<candidate>
  -DlaneLimit=<limit> lanes`, the node logs one after another are the lane log, and a node's `RC` is
  the lane's. Outside `--record`, an unset variable names all of them on Linux (since
  `094bfb7bdc5`; under `--release` too since 2026-11-19) and all but tsan on macOS (since
  2026-11-19), and on Windows boundary, build, cache, crypto, guard, suite and tests, the lanes
  measured there (since 2026-11-22), and the gate prints `gate: lanes run through the build graph`;
  set empty and under `--record`, the gate runs its lanes directly. On d87 (2026-11-22, one tree,
  `GATE_TRIAGE=0`) the two runs printed the same lane lines and the same red names but one setup line of
  `nativeBuildBoundary.ms` (boundary's were the build-graph pins fixed on Windows since; guard's
  and the tests timeout are main's there):

  ```
  through the graph (6181 s)                    directly (6259 s)
  gate: build 7m51s · 0 red                     gate: build 8m26s · 0 red
  gate: boundary 10m21s · 13 red · 13 new       gate: boundary 28m28s · 13 red · 13 new
  gate: cache 47m42s · 0 red                    gate: cache 47m27s · 0 red
  gate: tests 94m41s · 1 red (timed out)        gate: tests 95m35s · 1 red (timed out)
  gate: crypto 14m10s · 0 red                   gate: crypto 31m42s · 0 red
  gate: guard 55m30s · 16 red · 1 known · 15 new  gate: guard 83m56s · 16 red · 1 known · 15 new
  ```

  The suite lane matched in an earlier pair on d87 (43 red in both). Not measured on Windows
  through the graph: fmt, lsp, tools, hcr, solana, corpus and san, which run directly there. A lane named there that has no such run
  stops the gate with an error that names it. Each pair below is two fresh checkouts of one tree on rtx, 2026-11-15,
  `GATE_TRIAGE=0`, the second with the variable:

  ```
  0c693544f49, --lanes build,boundary,fmt,lsp
  direct   boundary 9m33s · 0 red   lsp 0m42s · 0 red   RED (build, boundary, fmt, lsp) 11m55s
  graph    boundary 8m10s · 0 red   lsp 0m46s · 0 red   RED (build, boundary, fmt, lsp) 10m41s
  da60cc67cf1, --lanes build,fmt,cache, both at once
  direct   cache 9m02s · 0 red   fmt 3m19s · 1 red · 1 new: std/crypto/tls/aead.ms   RED 11m43s
  graph    cache 9m03s · 0 red   fmt 3m25s · 1 red · 1 new: std/crypto/tls/aead.ms   RED 11m46s
  10cd8e11206, --lanes build,hcr, both at once
  direct   hcr 16m01s · 4 red: hcrStepCrash, hcrStepJoinCrash, hcrStepSpareCrash, hcrWatchOwnOutput   RED 18m49s
  graph    hcr 16m04s · 3 red: hcrStepCrash, hcrStepJoinCrash, hcrStepSpareCrash                      RED 18m50s
  50a00a8f25b, --lanes build,solana, then --lanes guard three times, both at once
  direct   solana 2m31s · 0 red   guard 3m39s · 10 red · 1 known   3m01s · 9 red · 1 known   2m38s · 9 red · 1 known
  graph    solana 0m28s · 0 red   guard 3m34s ·  9 red · 1 known   2m02s · 9 red · 1 known   1m58s · 9 red · 1 known
  636ad6ef5e7, --lanes build,suite,tests, one run after the other, GATE_PAR=8
  direct   suite 6m23s · 0 red · 6213/6213   tests 10m16s · 0 red · 6046/6046   GREEN 12m49s   least RAM available 47 GB
  graph    suite 6m25s · 0 red · 6213/6213   tests 10m22s · 0 red · 6046/6046   GREEN 12m53s   least RAM available 44 GB
  7c402948632, a land-form gate with --programs naming three programs, both at once
  direct   corpus on 3 program(s) 0m07s · 0 red · 15/15   san on 3 program(s) 0m05s · 0 red · 3/3   GREEN 7m50s
  graph    corpus on 3 program(s) 0m11s · 0 red · 15/15   san on 3 program(s) 0m07s · 0 red · 3/3   GREEN 7m52s
  7c402948632, --lanes build,corpus,san,tsan, both at once: corpus has a new red, so san and tsan are skipped
  direct   corpus 35m36s · 9 red · 4 known · 5 new · 12513/12522   RED 38m27s
  graph    corpus 35m39s · 8 red · 4 known · 4 new · 12515/12523   RED 38m27s
  7c402948632, --lanes build,san,tsan with the gate's triage on, both at once
  direct   san 16m01s · 2 red · 1 known · 1 not the slice's · 2675/2677   tsan 3m11s · 0 red · 279/279   GREEN 23m18s
  graph    san 16m10s · 2 red · 1 known · 1 not the slice's · 2675/2677   tsan 3m11s · 0 red · 279/279   GREEN 23m36s
  c485609094, 2026-11-17, --lanes build,crypto, both at once
  direct   crypto 0m53s · 0 red · 680/680, 6/6 cells   GREEN 2m44s
  graph    crypto 0m54s · 0 red · 680/680, 6/6 cells   GREEN 2m45s
  ```

  The build lane through the graph is `msc` and `stage2` linked as the gate's candidate is
  (`-DcandidateLto=1`: the mode's default LTO, where the edit loop's `msc` links without) and a
  `build` node that compares them byte for byte. Equal, it prints the fixed point and hands
  `stage2` out; different, it builds the third generation itself into `out/stage3`, with the argv
  the graph gives `stage2`'s own build (`nextGeneration`, `tools/build/compiler.ms`), and compares
  that with `stage2`. `gate.sh` copies the candidate to `out/gate/msc`; the emit rc scan stays
  `gate.sh`'s. Until 2026-12-10 the node listed `stage3` as an input and the graph built it in
  every gate, which the measurements below were taken with. The direct lane
  accepts generations whose link inputs are equal when their bytes differ; the 54 build logs of
  the queue's gates of 2026-11-14 to 17 all ended byte-identical (35 at gen2, 18 at gen3, one
  killed build). Two fresh checkouts of `95f43323b5` on rtx at once, 2026-11-18, `--lanes
  build,lsp`, then the same again in the same checkouts:

  ```
  direct   build 2m37s · gen2 differs from gen1 in 2 link inputs, gen3 = gen2   GREEN 3m29s   again: build 1m47s · gen2 = gen1   GREEN 2m24s
  graph    build 2m40s · gen3 = gen2                                             GREEN 3m33s   again: build 1m12s · gen2 = gen1   GREEN 1m50s
  ```

  The two candidates are 24166440 and 24166216 bytes and were not compared further. Not run: a
  fixed point that fails, a generation that does not build, and the emit rc scan after a graph
  build (no path asked for it); `tools/gateBuildReuseTest.sh` covers the direct lane only.

  What the third generation cost a gate that did not need it: 362 of the 483 build logs of the
  queue's gates of 2026-11-26 to 12-10 ended `gen2 = gen1`. Tree `bb5853fa09dd`, rtx at load 3 to
  6, 2026-12-10, `msc build --summary=all -Dlanes=build -DcandidateLto=1 lanes` with `stage3`
  still an input: `msc success 1m`, `stage2 success 1m`, `stage3 success 52s`; the published
  candidate then rebuilt the same source in 52 s with every object cached (`link restored`) and
  gave the same bytes. The same command with the check building it, m1m at load 20: `msc success
  2m`, `stage2 success 2m`, no `stage3` node, `lane build success 1m` (`SECS=74`, the nested
  build), `gate: self-host gen3 = gen2 (byte-identical fixed point)`, `out/stage3` equal to
  `out/stage2`. Rejected: keying an executable without its node name, so that `stage3` would hit
  `stage2`'s stored output (a hit restores a file named after the node that stored it, and the
  name is in the key of the build system the graph follows); and a second request from the gate's
  driver when the log says gen2 differs (there are two drivers, `tools/gate.sh` and
  `tools/gate/drive.ms`, which `tools/gateTest.ms` holds to each other). Not run: the nested
  build on Windows, and a real lane that ends `gen2 = gen1` after the change (a fixture pins that
  no third build runs, `tools/build/graphTest/bootstrap.ms`).

  Under `--release` the crypto node takes `-DcryptoSlow=1`, the suite's `--slow`: with it and
  `-DlaneLimit=20` the log opens `suite: … 11 cells` (6 without). Run to their end on rtx,
  2026-11-19, `--release --lanes build,crypto,solana`, two clones of one tree: crypto 3m07s direct
  and 2m56s through the graph, 11 of 11 cells and `770/770 case` both ways, the same 11 result lines.

  The corpus lanes take the gate's narrowing as `-DcorpusOnly=<programs>` (the node's
  `MSCORPUS_ONLY`) and the corpus lane its raiser cells as `-DcorpusRaiser=<0|1>`; the runner is the
  graph's own `corpusRunner`, so the gate builds none for a lane named in the variable. The four new
  corpus reds both runs name are main's (`derivedClassArgumentIsOneInstance [c]` and `[danger]`,
  `plainObjectTrait [esm]` and `[js]`); the fifth of the direct run is `tlsTransport [c]`, a failed
  local connect beside the second corpus run (card
  `2026-11-15-corpus-tlstransport-c-was-red-once-beside-a-second-corpus-run.md`). The tsan lane read
  the program list the san node wrote in both. An earlier san pair without triage also agreed on the
  second run (2 red, the same names), the direct first run having `httpServeConcurrentStops [san]`
  red once more. Not run: a corpus lane with the raiser cells through `gate.sh`.

  The tools lane keeps the gate's rule, the checks of the paths a change touches: `gate.sh` names
  their nodes in `-Dlanes` (`tools_nodes`; a node is `tools.` and the `<path>: <kind>` of its `FAIL`
  line, `/` and spaces as `_`, `: ` as `.`), and a change that touches no tool path builds nothing.
  A `.ms` under `src/test/js/declarationBundlers` has its `--target=js` check as a node. Two
  land-form gates on rtx, 2026-11-15, tree `ee00a5b31b0`, each on two fresh checkouts at once, the
  scratch commit adding a newline to the files named:

  ```
  gate.sh, gate.ms, wt.sh, release.sh, managedToolchain/{archiveTest.ms, archiveBatchContractTest.ms, prepareBundle.py}
  direct   tools 3m48s · 1 red · 1 new: tools/managedToolchain   suite 6213/6213   RED 7m42s
  graph    tools 2m42s · 1 red · 1 new: tools/managedToolchain   suite 6213/6213   RED 7m41s
  gate.sh, bundler-plugin/test.mjs, src/test/js/declarationBundlers/fixtures/primary.ms, tests through the graph too
  direct   tools 1m45s · 1 red · 1 new: tools/bundler-plugin/test.mjs   tests 0m55s · 0 red   RED 8m53s
  graph    tools 1m08s · 1 red · 1 new: tools/bundler-plugin/test.mjs   tests 0m55s · 0 red   RED 8m53s
  ```

  Both reds are main's on rtx, each with a card (the managed toolchain's Python test, the
  `rollup-watch-established` cell), and the `FAIL` lines are the same in both runs of a pair. The
  second pair also ran the tests lane under the gate's tier selection, 0m55s and 0 red in both with
  no case total; which tiers the selection kept was not read, so it does not show a tier node run
  that way. Where a
  check fails, the direct lane skips the checks after it for that path (`bash -n` before the
  self-test, `check` before `run`) and the graph runs them all; not measured with such a failure.

  The suite and the tests lane keep `gate.sh`'s own driver (`run_test_lane`): it starts another tier
  only while `MemAvailable` holds one more, and runs a part killed with 137 or 143 once again. Through
  the graph each part is one build of one node, which `-Dlanes` names in full
  (`-Dlanes=tests.js`, `-Dlanes=tests.c1`; a sharded tier, c, cSlow or handoff, links one test binary
  that its nodes run with `--shard=<i>/<n>`, n its measured count in `tools/gate/lanes.ms` unless
  `-DtestShards=<n>` gives one, and 1 gives one node `tests.c` that tests it whole), and the second run of a killed part uses
  the run name `<run>.again`, because the first log is a node that succeeded. Not run: a part killed
  for real inside a gate (`graph_lane_self_test` pins the second run's name with a stand-in).

  A lane's wrapper kills what is left of the lane's process group once its leader has ended, so the
  `SECS`, `RC`, `END` lines are the last of a log. Before, a lane whose leader was killed left its
  children writing after them: under a RAM shortage on rtx, 2026-11-15T03:39, earlyoom ended
  `msc test` of the suite, and the stored log had `RC=143` at line 7223 of 10778 with the test
  binary's output after it. A subject that prints `early`, starts a child that prints `late` after
  4 s and ends itself with `TERM`, as the lsp lane's subject:

  ```
  before   build exit 0 in 5 s   early · SECS=0 RC=143 END · late
  after    build exit 0 in 1 s   early · SECS=1 RC=143 END
  ```

  The same nine guards are red in all six guard runs (main's reds, each with a card); the tenth of
  the first direct run is `actorChurnReap [drc]`, a flake under load with a card, and an earlier
  direct run of that tree also had `rcFamilyMismatchAborts [drc]` red once. The guard lane takes its
  shard count from the gate (`-DguardShards`) and splits by fixed shards, where `gate.sh` lets its
  runners claim guards from one list. The solana lane runs its host tests at once (the direct lane
  one after another) and leaves the on-chain programs and replays out (`-DsolanaReplays=0`) unless
  the gate's own rule asks for them (`--release`, or a path under `tools/solana` or
  `runtime/freestanding`). With the rule true (`--release --lanes build,solana`, rtx, 2026-11-19,
  two clones with the replay packages): solana 3m00s direct and 1m01s through the graph, GREEN
  both, logs of 3580 lines both, and 937 result lines that differ only in the checkout's path.

  The three hcr reds both runs name are the ones a card records as failing under `run-remote.sh` and in no
  land gate, and `hcrWatchOwnOutput` is red now and then on Linux in either way of running the
  lane (it was red through the graph and green direct on 2026-11-15T03:20); each has its card. The
  hcr lane takes its shard count from the gate (`-DhcrShards`), and a shard that ends non-zero
  without a `FAIL` line is named as `gate.sh` names it, `FAIL hcr shard <i>/<n>: exit <rc> with
  no named failure`.

  The red of the first pair is fmt, the formatter's crash on main (`fmt: exit 1 with no named
  failure` in both); the second pair's checkouts drop the crashing line's type annotation, and both
  runs then name the same `LOSSY` file. The fmt lane is two nodes, as in `gate.sh`: the candidate
  builds `src/test/fmt/run.ms` into the node's own output (`fmt.runner`), and `fmt` runs that file,
  because `msc run` would link the shared `out/debug/run` beside other lanes (`runner_self_test`).
  Not run through `gate.sh`: the crypto lane (the build lane stays the gate's own), and a tier the
  gate's tier selection keeps (`tier_select`). A second `gate.sh` run in one checkout,
  or in a fresh clone at a path where the same tree was built before, went red at build before any
  lane (`self-host: gen1 wrote no link response file and gen2 differs from it`: the candidate's link
  is restored from the cache), so each run of a pair needs a path of its own.

  Three land-form gates with the gate's triage on and every lane named in the variable, each on
  two fresh checkouts of `9eeab7776f6` at once on rtx, 2026-11-15, 16 cores, `GATE_PAR=8` each,
  `--programs` naming three corpus programs, the scratch commit adding a newline to the files named:

  ```
  checker/assignable.ms, fmt/printer/calls.ms, raiser/context.ms, runtime/actor/actor.c, tools/gate.ms
  direct   suite 6213/6213   tests 6046/6046   fmt 1 new   lsp 0 red   guard 10 red · 1 known · 9 not the slice's    RED (build, tools, suite, tests, fmt, lsp, guard) 20m13s
  graph    suite 6213/6213   tests 6046/6046   fmt 1 new   lsp 0 red   guard 11 red · 1 known · 10 not the slice's   RED (build, tools, suite, tests, fmt, lsp, guard) 21m39s
  the same without the fmt file
  direct   suite 6213/6213   tests 6046/6046   lsp 0 red   guard 10 red · 1 known · 9 not the slice's   hcr 4 new   RED (build, tools, suite, tests, lsp, guard, hcr) 74m48s
  graph    suite 6213/6213   tests 6046/6046   lsp 0 red   guard 10 red · 1 known · 9 not the slice's   hcr 3 new   RED (build, tools, suite, tests, lsp, guard, hcr) 54m44s
  the same without runtime/actor/actor.c, three other gates on the host
  direct   suite 6213/6213   tests 6046/6046   lsp 2 red · 2 not the slice's   corpus on 3 program(s) 18/18   san 3/3   solana 2m11s · 0 red   GREEN (build, tools, suite, tests, lsp, corpus, san, solana) 19m23s
  graph    suite 6213/6213   tests 6046/6046   lsp 2 red · 2 not the slice's   corpus on 3 program(s) 18/18   san 3/3   solana 0m30s · 0 red   GREEN (build, tools, suite, tests, lsp, corpus, san, solana) 19m36s
  ```

  The verdict and the lanes it names are the same in each pair. The first stops at fmt (the
  formatter's crash on main, which a rerun cannot judge) and the second at hcr (the three reds of
  the hcr pair above, and `hcrWatchOwnOutput` in the direct run; `triage: a rerun could not judge`),
  so both runs skip the phases after it, and no single gate on rtx ran every land lane: guard and
  hcr are in the first two pairs, corpus with the raiser cells (18 cases, 15 without them), san and
  solana in the third. The reds that differ within a pair were each red 0 of 3 times when the gate
  ran them again: `actorChurnReap [drc]` (direct) against `nonisolatedReadFlaggedStop [tsan]` and
  `rcFamilyMismatchAborts [drc]` (graph) in the first, `actorChurnReap [drc]` against
  `rcFamilyMismatchAborts [drc]` in the second, two lsp scenarios each in the third, none shared.
  The eight other guard reds not the slice's are the same in all four guard runs (red on main 3 of
  3). Least RAM available: 16, 22 and 13 GB, with no process ended for memory. The build lane and
  the triage reruns are `gate.sh`'s own in both runs of a pair.

  The first land gated by these nodes is the default's own, `094bfb7bdc5`: the queue's gate on rtx,
  2026-11-17, with every lane the owner can add but fmt (red on main), and no direct gate of the
  same tree beside it, so its times compare with nothing:

  ```
  gate: lanes run through the build graph (GATE_GRAPH_LANES= runs them directly): boundary cache corpus fmt guard hcr lsp san solana suite tests tools tsan
  suite 6213/6213   tests 0 red, 0/8 tiers compile a changed path   lsp 0 red   boundary 0 red   cache 0 red   hcr 0 red   tsan 279/279   solana 0 red
  guard 10 red · 1 known · 9 not the slice's   corpus 12515/12523 · 8 red · 4 known · 4 not the slice's   san 2675/2677 · 2 red · 1 known · 1 not the slice's
  gate: shadow verdict: tools/gate.ms counts the same reds in 13 lane(s)
  gate: GREEN (build, tools, boundary, cache, suite, tests, lsp, guard, hcr, corpus, san, tsan, solana) 56m48s
  ```

  Of the fourteen reds not the slice's, thirteen were red on main 3 of 3 and `actorChurnReap [drc]`
  0 of 3 on both. Before it, two checkouts of that commit with `--lanes build,lsp` and
  `GATE_TRIAGE=0`: unset, the line above and `GREEN (build, lsp) 2m28s`; `GATE_GRAPH_LANES=`, no
  such line and `GREEN (build, lsp) 2m25s`.

- **`-DlaneRun=<name>` names a run of the lanes, and `tools/gate.sh` gives every gate its own**, so
  a gate never reads the lane log of an earlier one: a log, red or green, is a node that succeeded,
  and the lanes declare only `src`, `std` and `runtime` as inputs. Unset, a log is reused by any
  build with the same inputs, which is what the edit loop wants. `-Dlanes=lsp` on rtx, 2026-11-15,
  tree `99377421f47`, one directory:

  ```
  subject the builder:   run a 46 s RC=0 · run a again 0 s, reused · run b 34 s RC=0 · no name 35 s · no name again 0 s, reused
  subject /bin/false:    run a 1 s RC=1 · run a again 0 s, reused · run b 1 s RC=1, ran again
  ```

- **`tools/gate.ms run` drives a whole gate through these nodes and takes the words of
  `tools/gate.sh`** (`--base`, `--lanes`, `--with`, `--programs`, `--full`, `--release`, `--reuse`,
  `--dry-run`): the phases and their width, the host's admission and the BUSY record, tier
  selection, the reruns through `-DrerunBase`, the verdict, the ledgers, the pruned known reds and
  the builder a green gate leaves. Each row is the two tools on two clones of one tree
  on rtx, 2026-11-19, `GATE_QUEUE=0 GATE_PAR=4`; "the same" is every `gate:` line after times and
  clone paths are taken out:

  ```
  --lanes build,lsp,guard                                the same lines and ledger rows, but one flaky guard name
  land gate: a known row that passes, a corpus program,   GREEN both · the same 23 lines but one path · the same ledgers,
    a test and a tool touched (--base HEAD~1)               explained, tier/keep, scope files, known-red.pruned.json, stale
  a land gate red at its tools lane, then with --reuse    the same 19 lines and ledgers, both times
  --lanes build,guard with reruns                        the 8 reds that are red on main judged "not the slice's" by both
  --release --lanes build,crypto,solana,tests            GREEN both · the same 11 lines and ledgers · crypto 770/770 ·
                                                           solana 1233 and tests 912 result lines the same
  --release, gate.ms alone,                               RED at guard in 50m08s: build, boundary, cache, suite, tests,
    then gate.sh --release --reuse over its logs            crypto, fmt and lsp 0 red, guard 10 red; gate.sh in 3 s: the
                                                            same 20 lines
  --release --lanes build,hcr,corpus,san,solana,          RED at hcr in 23m31s: build 0 red, hcr 4 red; gate.sh in 1 s:
    gate.ms alone, then gate.sh --reuse over its logs       the same 2 lane lines and RED
  ```

  A release gate reruns nothing in either tool, so a red of main ends it: in the first of these
  two rows the ten guards are the nine that are red on main and `actorChurnReap [drc]`, red now
  and then, and in the second hcr showed `hcrStepCrash`, `hcrStepJoinCrash`, `hcrStepSpareCrash`
  and `hcrWatchOwnOutput` under a host load of 33 to 48 (their cause was not read: the logs went
  with the clone). Both tools then skipped the lanes after it, so no release ladder ran to its
  end here.

  In the land row `tier-select` kept 1 of 8 tiers both ways and the tests logs have 6430 lines
  each. The one path: `gate.ms` printed the tracked known-red file with its checkout
  (`known-now-green: … (<clone>/src/test/known-red.json)`), fixed since and not run again; it
  also printed two `gate: waiting` lines while the host was busy. In the rerun row `gate.sh` ended
  RED on `rcFamilyMismatchAborts [drc]`, a guard that is red now and then, and `gate.ms` GREEN in
  a run where that guard passed.

- **`gate run` drives a gate on native Windows (Git Bash) as `tools/gate.sh` does**: the candidate
  is `out/gate/msc.exe`, the builder at the tree root is `msc.exe` (its green copy `msc.green.exe`,
  `.prev` and `.key` named without the `.exe`), a job past its limit has its whole process tree
  stopped with `taskkill /T /F /PID` because `std/process` refuses `ownProcessGroup` there, the
  host's idle time is read from `/proc/stat` through Git Bash's `head`, and only the lanes that
  `gate.sh` runs through the graph on Windows (`boundary build cache crypto guard suite tests`)
  are driven: any other lane is refused by name, where `gate.sh` runs it directly. A process
  killed by `kill -TERM` ends with exit code 3840 (15 * 256), not 143: Windows has no signals, and
  the job tests state that code. `gate.sh` and `gate.ms` on one clone on d87 (native Windows),
  2026-11-23, `GATE_QUEUE=0 GATE_TRIAGE=0`, `--lanes build,boundary,cache`, one after the other:

  ```
  gate.sh   RED in 47m28s   build 0 red · boundary 2 new · cache 0 red
  gate.ms   RED in 36m22s   build 0 red · boundary 2 new · cache 0 red
  ```

  Every `gate:` line is the same after times are taken out, except that `gate.sh` prints
  `gate: lanes run through the build graph (…)` and `gate.ms` does not, and the two `new:` boundary
  reds are the same names (`a node running past the store's scratch age keeps its scratch through
  another msc's sweep`, and a `setup: read C:/tmp/msc-native-boundary-…` failure whose directory
  number differs per run). Both were the tests' own, not the store's: the first handed `sh` a
  `/tmp` path, the second read the C binary as `probe` where Windows writes `probe.exe` and so hid
  the rest of the file (`docs/WINDOWS-TRAPS.md`). Measured 2026-11-25 on d87 with the tests
  corrected and a candidate built by the installed fe470835e: `src/test/projectConfigCommands.ms`
  161 pass and `src/test/nativeBuildBoundary.ms` 418 pass, none failing; the gate itself was not run
  again there. Not run on Windows: the queue (`GATE_QUEUE=0`: `gate.ms` asks `kill -0`
  and `tasklist` whether a row's process lives, and writes its Windows process id where `gate.sh`
  writes the shell's, so `gate.sh` reads a `gate.ms` row as dead), reruns, `--record`, a lane
  outside the list above, and a gate that ends with a kept builder promoted over `msc.exe`.

- **`gate run` waits its turn among this machine's gates as `tools/gate.sh` does**
  (`tools/gate/queue.ms`): one row per gate under `~/.metascript/gates`, named by the process's own
  id (`pid` of `std/process`), the same ticket order and lock directory, and `GATE_QUEUE=0` to
  leave it out. Whether another gate's process is alive it asks a shell (`kill -0`), once per row
  per scan, because `std/process` cannot ask yet. The two tools in the machine's real registry,
  `--lanes build,lsp`, 2026-11-19, the second started once the first held:

  ```
  host   first     second    registry while both ran         the second printed                 its ledger wait   both
  M3     gate.sh   gate.ms   1 hold bsq-sh · 2 wait bsq-ms   left the queue after 497s          501 s             GREEN, verdict line of gate.ms not kept
  M3     gate.ms   gate.sh   1 hold bsq-ms · 2 wait bsq-sh   left the queue after 109s          115 s             GREEN
  rtx    gate.sh   gate.ms   1 hold lq-sh · 2 wait lq-ms     left the queue after 739s          739 s             GREEN
  rtx    gate.ms   gate.sh   1 hold lq-ms · 2 wait lq-sh     left the queue after 212s          214 s             GREEN
  ```

  The waiting gate printed `gate: queued behind <tree> (pid N), 0 waiting ahead, <s>s` once a
  minute, in the same words either way, and the registry and its lock were empty after each pair.
  Not run with two real gates: three gates at once, a holder killed while another waits, a row
  another tool left unreadable; `tools/gateTest.ms` holds those against `gate.sh`'s own functions
  (28 registry rows and 14 lock rows the same).

- **`gate run --record [--local]` writes the known reds as `gate.sh --record` does**, with its
  refusals (`--local` alone, a checkout that differs from main on a tested path, the tracked set
  off macOS). `gate.sh` runs a record's lanes directly and `gate run` through the graph. Two
  clones of one tree whose `main` held a row no lane shows any more, 2026-11-19:

  ```
  M3, --record --lanes build,lsp,hcr           gate.sh 21m03s · gate.ms 15m36s · the same printed diff and
                                                 "RECORDED 12 known red(s)" · the two files identical
  rtx, --record --local --lanes build,guard    gate.sh 16m51s, 11 red · gate.ms 14m47s, 11 red · "RECORDED 10" both,
    (one clone, one after the other)             nine names the same, one differing each
  ```

  On the M3 both wrote four new hcr rows with an empty note (`hcrFsWatch`, `hcrNewInstance`,
  `hcrPrivateHelper`, `hcrWatchBrandUnion`), dropped the row no lane showed, left no `.prev` file,
  and rewrote every tracked row onto one line: the tracked file is not in the form a record
  writes. On rtx the differing names are `actorChurnReap [drc]` (direct) and
  `rcFamilyMismatchAborts [drc]` (through the graph), guards that are red now and then; neither
  run touched the tracked file. A first pair on rtx under a load of 57 on 32 cores is not a
  comparison: the direct guard lane showed 27 reds there and the graph's, later, 10. Not run: a
  record of the whole ladder, a record on Windows.

- **A gate that ends BUSY is taken up again the same way by both tools.** On the M3, 2026-11-19,
  `--lanes build,lsp` with `GATE_WAIT_MAX=0`, each tool in its own clone, and a stand-in `top` first
  on `PATH` that reports 1 % idle once the build lane's log has ended (on macOS both tools read
  idle CPU from `top`), then the same command again without it:

  ```
              first run                                              the same gate again
  gate.sh     build 0 red · BUSY 0.1 free cores < 2 · exit 75        resuming …, kept green: build · build (kept from the
                                                                       BUSY run) · lsp 0 red · GREEN · exit 0
  gate.ms     the same lines and ledger rows (build, busy 75)        the same lines and ledger rows (build, lsp, total)
  ```

  Both wrote `out/gate/resume` as `key`, `green build`, `cand`, `busy` and removed it at the
  GREEN. The one line `gate.ms` does not print in any gate is `gate: lanes run through the build
  graph (GATE_GRAPH_LANES= runs them directly): …`, because it has no direct way. Not run: a BUSY
  that a real load causes, a second BUSY in a row, BUSY on Linux (rtx's ledger has none in 515
  gates; the M3's has 68 in 576).

- **A test part killed inside a gate is run once more alone by both tools.** On rtx, 2026-11-19,
  `--lanes build,tests` in one clone, `gate.sh` then `gate.ms`, while a loop sent `SIGKILL` to the
  candidate's `test --time src/test/helpers.ms --tests-in-dir` process of that clone as soon as it
  ran (823 s and 525 s after the gate began):

  ```
  gate.sh   tests 33m43s · 0 red · 6074/6074 case · GREEN 42m01s
  gate.ms   tests 21m48s · 0 red · 6074/6074 case · GREEN 26m55s
  ```

  Both logs hold `gate: tests.src_test_helpers_ms.part was killed under host memory pressure;
  running it again alone` once, and the same 20 `Test Files` and `Tests` lines. The host's load
  was between 34 and 62, so the times do not compare. Not run: a kill by the host's own memory
  guard, a part killed twice, the suite lane's part.

- **A confined gate counts the CPUs it may run on in both tools** (`nproc` in `gate.sh`,
  `availableParallelism` of `std/os` in `gate.ms`; a job of `run-remote.sh --cores 8` on rtx is
  pinned to 8 of the 32). Before 2026-11-19 `gate.ms` counted every CPU of the host, so in such a
  job it waited for 6 free cores where `gate.sh` waits for 1. On rtx, `GATE_WAIT_MAX=0` and a
  stand-in `head` that reports no idle CPU, `--lanes build,lsp`:

  ```
                            gate.sh                  gate.ms before           gate.ms
  pinned to 1 CPU           BUSY 0.0 free cores < 1  BUSY 0.0 free cores < 6  BUSY 0.0 free cores < 1
  pinned to the job's 8     BUSY 0.0 free cores < 1  BUSY 0.0 free cores < 6  BUSY 0.0 free cores < 1
  ```

  The two `gate: waiting` lines noted above came from this. Not measured: the width of a phase
  under the two counts. On the M3 (build `042e4d5e23e`) `cpuCount()`, `availableParallelism()`
  and `sysctl -n hw.ncpu` all answer 14, so the change moves nothing on macOS.

  Not run by `gate.ms`: a gate from the queue, Windows, and the corpus and san lanes whole (one
  run, pinned to 8 CPUs under a host load of 36 to 62, was stopped 43 minutes into the corpus
  lane, short of an answer; narrowed to the programs a change touches they are the land row
  above).

- **On macOS the lanes give the same verdicts through the graph**, measured with hand gates on
  the M3 (Apple M3 Max, 14 cores), 2026-11-19, on a candidate of main, `GATE_PAR=4 GATE_TRIAGE=0`,
  two clones of one tree, the second with the variable:

  ```
  lanes                                 direct               through the graph
  build, tools, suite, tests, solana    31m42s · 0 red       25m59s · 0 red
  build                                 3m27s                4m28s
  boundary                              18m18s · 0 red       17m08s · 0 red
  cache                                 18m07s · 0 red       20m21s · 0 red
  crypto                                2m31s · 680/680      3m24s · 680/680
  hcr                                   8m50s · 4 red        7m14s · 4 red
  suite                                 9m55s · 6226/6226    8m10s · 6226/6226
  fmt                                   8m27s · 0 red        7m16s · 0 red
  corpus on 3 touched programs          0m18s · 14/14        0m26s · 14/14
  san on the same 3                     0m12s · 3/3          0m13s · 3/3
  lsp                                   1m34s · 0 red        2m10s · 0 red
  guard                                 13m34s · 11 red      19m50s · 10 red
  ```

  The corpus and san result lines are the same both ways. The hcr reds are `hcrFsWatch`,
  `hcrNewInstance` and `hcrPrivateHelper` both ways, with `hcrStdFirstUse` direct and
  `hcrWatchBrandUnion` through the graph; the guard reds are the same ten names, with
  `timerClearedLetsLoopIdle [drc]` red only in the direct run. The host's load was between 10 and
  31 from other jobs, so the times compare loosely. The direct build lane names `--cc=clang` on
  macOS and the graph's builds the candidate with the default compiler. `tools/gate.sh` needs bash
  4 (`local -A`, `mapfile`), so m1m, with bash 3.2, ran none of these. Not run on macOS: tsan,
  which stays direct there, and a gate from the queue.

- **A gate does not reuse a lane log of an earlier gate, and the corpus is one node, not one per
  program and cell: both were measured from the queue's logs and not built.** A lane log could be
  reused only by a gate on a `src`, `std` and `runtime` tree that an earlier gate ran. Counted over
  the 265 queue gates of 2026-11-10 to 2026-11-19 by the tree each prints
  (`gate: builder refreshed: … is the candidate for tree <key>`):

  ```
  gates on a tree an earlier gate ran:  39 of 265  (33 trees)
  lane seconds in those gates:          58620 of 593211  (9.9 %)
  of them corpus:                       6496 of 54576, in 17 gates
  ```

  That 9.9 % is a ceiling: it counts every lane of those gates, also the lanes the second gate ran
  because its slice changed a tool, `build.ms` or a test the first did not have. A corpus cell as a
  node is reused under the same condition (the candidate is the same binary), so its ceiling is the
  corpus line; a land gate already runs only the programs its slice adds or edits. Not measured: an
  edit loop that runs the whole corpus twice on one candidate, where a node per cell would be reused.

Not verified: every lane as nodes of one build with a verdict that matches `gate.sh` (one run,
2026-11-15, did not: card `2026-11-13-gate-through-the-build-graph-remaining-steps.md`; the pairs
above run each lane as a build of its own, from `gate.sh`), a whole `--release` ladder through
these nodes (its build, crypto, solana and tests lanes were), tsan and a queue gate on macOS, and
any lane but lsp on Windows. Since run: fmt in a queue gate through these nodes
(`q1119022846-rtx`, `gate: fmt 4m54s · 0 red`).

## Packages

A package is a directory with a `build.ms` carrying a `package` block. `name` and `version` are
what identity is made of; the rest is registry metadata shown by `msc publish`.

- **name**: `[a-z][a-z0-9-]*(/[a-z][a-z0-9-]*)?` — lowercase, optional single slash for scope.
- **version**: `<major>.<minor>.<patch>[-prerelease]`. No `v` prefix, no leading zeros.

### Dependency sources

| `deps` value | Meaning | Lockfile |
|---|---|---|
| `"file:../libpkg"` | local folder, relative to the project root or absolute | none — `build.ms` is the whole truth |
| `"1.2.3"` | registry, **exact minimum version** | `msc.lock` |
| `"git:github.com/owner/repo@v1.2.3"` | a tag, branch or 40-character commit of `https://github.com/owner/repo`; `git:file:///abs/repo.git@ref` names a local repository; a url with any other scheme (`git:https://…`, `git:ssh://…`) is refused, since https is implied | `msc.lock` |

There are no range operators — `^`, `~`, `>=`, `*` are errors, by design. A registry dep resolves
the version `msc.lock` names for it and nothing else: there is no Maximum Version Selection, and
`build.ms` is not compared with the lock (measured with a candidate built from `e5ab88ef3`:
`build.ms` naming `2.0.0` against a lock entry `1.0.0` imported the cached `1.0.0`). A registry
package's own dependencies are not installed; `msc install` refuses an entry that needs one:

```
$ msc install        # msc.lock: probeOuter@1.0.0 with deps { probeInner: 0.1.0 }, no probeInner entry
error: probeOuter@1.0.0 needs probeInner@0.1.0; transitive dependencies are not installed yet
1 missing, 0 OK      # exit 1
```

`devDeps` are for tests and tooling; both are compiled and both may declare commands.

### Importing a dependency

Every dependency becomes an import alias bound to its folder (`depRoots`, `src/compiler/compile.ms`),
so source imports it by name plus subpath:

```ms
import { greeting } from "greeter/src/index";
```

`file:` deps are followed transitively (a dep's own `build.ms` `deps`/`devDeps` are read, depth
capped at 20). Registry deps resolve through `msc.lock` to `~/.metascript/cache/extracted/<name>@<version>/`. A git
entry resolves to `cache/extracted/<url>@<commit>/` when it carries a `commit`; `msc add` writes the entry
and fills that directory, `msc install` fills it again when it is missing.

A name resolves to one directory for the whole build, whoever declares it, so every build is refused when two
declarers map one name to two directories: the project, a `file:` dependency at any depth, or a lock entry, which the
project's `build.ms` or a locked git package declares. Key order and depth no longer pick one; the project's own
entry does not override a dependent's, as two git commits of one name are refused (§`msc.lock`):

```
error: wings has two roots in the graph: file:../wingsA (/…/wingsA) wanted by alloium; file:../wingsB (/…/wingsB) wanted by the project. A package name resolves to one directory for the whole build, so the graph needs one root of wings
error: wings has two roots in the graph: file:../wingsA (/…/wingsA) wanted by lib; git:file:///…/wingsG.git@92e155f9… wanted by the project. A package name resolves to one directory for the whole build, so the graph needs one root of wings
```

One directory declared by several, or spelled by an absolute and a relative path, builds. A lock entry nobody declares
any more (left by `msc add <name>@file:…` after a git add of the name) yields to the `file:` root. Measured 2026-12-15
on m1m (macOS) with a candidate of this change, `src/test/packageGitDeps.ms`: 42 pass; with msc `56a191ea8f54` the
two key orders built (`x via B B`, `x via A A`) and a library's `file:` root overrode the project's locked git pin.
Not verified: Linux and Windows hosts, a registry lock entry against a `file:` root, two roots reached only through a
dependency's `devDeps`, the editor (the LSP logs the message and keeps serving).

### `msc.lock`

Plain JSON, written by `msc add` for registry and git sources, read by every build. `file:` deps
never appear in it — moving the folder is the upgrade. Reader/writer: `src/compiler/package/lockfile.ms`.

`msc add foo@git:github.com/acme/foo@v1.2.3` (also with `-D`; the name is required) resolves the ref with the
system `git` (`ls-remote`: an annotated tag gives its peeled commit, a tag wins over a branch of the same name; a
40-hex ref is taken as the commit), fetches that one commit at depth 1 into a staging directory, drops `.git`,
hashes the tree and renames it to `cache/extracted/<url>@<commit>/`. The lock entry carries `url`, `ref`, `commit` and
`integrity`, the tree hash `sha256-<base64>`: the files sorted by relative path, each contributing
SHA-256(path, 0, 0, content), all of them hashed together. Directories, the file mode and `.git` are not hashed, and a
symlink in the tree is refused. `build.ms` and `msc.lock` change only after the fetch succeeded.

`msc install` fetches a git entry that is missing from the cache at its locked commit, and checks the tree of one that
is there; a tree whose hash is not the locked one is refused and nothing is published:

```
error: foo@git:file:///tmp/r/repo.git@v1.0.0: hash mismatch for file:///tmp/r/repo.git@<commit>: msc.lock declares 'sha256-A…' but the tree has 'sha256-B…'
```

`git` missing from `PATH` is `error: git is required for git: dependencies but was not found on PATH`. Measured with
a candidate of this tree (`src/test/packageGitDeps.ms`, HOME a temp dir, a bare repository served by `file://`): 18
cases pass: an annotated tag, a lightweight tag and a sha lock the same commit and hash; a program imports the dependency
by name (`msc run --target=raiser`); install with the right cached tree runs with the remote gone and does not fetch; a
tampered cache file and a tampered lock hash are each refused naming both hashes.

Over `https://`, measured 2026-11-25 on rtx (Linux x86_64) with a candidate built by msc `5bacb4cbb` from the tree of this
change, HOME a temp dir, `GIT_CONFIG_GLOBAL=/dev/null`, github.com, the unchanged tree for the control rows. Repositories:
`sindresorhus/is-plain-obj` (annotated tags, `main`; `git rev-parse v4.1.0^{tree}` is `4975816844d03d9046ee73f44594c9b847415499`)
and `mathiasbynens/he` (lightweight tag):

| command | result |
|---|---|
| `msc add plain@git:github.com/sindresorhus/is-plain-obj@v4.1.0` (annotated tag) | exit 0, commit `68e8cc77…`, `sha256-UeynBwhQuBmTYW5DgRb2NrNEk2j9YeSij05AMPmIAWg=` |
| same repository `@68e8cc77bb1bbd0bf7d629d3574b6ca70289b2cc` (sha) | same commit and `integrity` as the tag; one cache directory |
| same repository `@main` (branch) | commit `666df7c1…`, its own cache directory |
| `msc add he@git:github.com/mathiasbynens/he@v1.2.0` (lightweight tag) | commit `36afe179…`, `sha256-LIu6u86427/FqVlCKYWcOvUe/MPOYfUm+USkk0JYQXQ=` |
| `msc install` in a fresh HOME from that lock | fetched by commit at depth 1, `all 1 dependencies OK`, 1.07 s |
| `msc install` again, `HTTPS_PROXY`/`ALL_PROXY` at `127.0.0.1:1` | `all 1 dependencies OK`, no `fetching` line; with an empty cache the same proxy gives `git fetch … failed: … Failed to connect to github.com port 443 via 127.0.0.1`, exit 1 |
| ref `v99.9.9` | `ref not found: v99.9.9 in https://github.com/sindresorhus/is-plain-obj`, exit 1 |
| sha `0123…4567` that the remote lacks | `git fetch … failed: fatal: remote error: upload-pack: not our ref …`, exit 1 |
| host `no-such-host.invalid` | `git ls-remote … failed: … Could not resolve host`, exit 1 |
| repository that does not exist, from a terminal | before this change `ls-remote` ran with prompts on and blocked on `Username for 'https://github.com':` until killed (exit 124 after 30 s); every git call now runs with `GIT_TERMINAL_PROMPT=0` (`runGit`) and exits 1 at once with `could not read Username for 'https://github.com': terminal prompts disabled` |
| `git:https://github.com/…@v4.1.0` | before this change `git ls-remote https://https://github.com/…: Could not resolve host: https`; now refused at the spec with the short form to write, nothing fetched, `build.ms` unchanged |

One repository written two ways that both work gets a second lock `url` and a second cache directory, with the same
commit and `integrity`: `github.com/o/r` and `github.com/o/r.git`, and `GitHub.com/o/r` (the cache path keeps the host's
case). The url is the key; msc does not normalise it.

`msc install` fails (exit 1, naming the dep) when a git entry has no `url`, `commit` and `integrity`, when a registry
entry needs a package with no entry of its own, when `build.ms` names a registry or git dep and `msc.lock` is missing
or unreadable, and when a valid `msc.lock` has no entry for a dep of `deps` or `devDeps`:

```
error: msc.lock not found, so registry and git deps cannot be installed
error: outer is in build.ms but msc.lock has no entry for it; run `msc add outer@1.0.0`
```

A git package's own `deps` (its `build.ms`, `devDeps` not followed) are locked with it: `msc add` resolves, fetches and
hashes each, and theirs in turn, into the project's `msc.lock` as flat entries keyed by package name, and `build.ms` names
only the package that was added. The package's manifest carries no hashes, so the project's lock is where every transitive
pin lives; `depRoots` already maps every lock entry, so an installed package imports its own dependency by name. A package
needed by two others at one commit is locked and fetched once, whether the refs are a tag and a sha. Two commits of one name
(a dependent, or the project, wanting another) are refused, because a name resolves to one directory for the whole build:

```
error: cannot add e@git:file:///r/e.git@v1: d has two versions in the graph: git:file:///r/d.git@f5aa… wanted by b2; git:file:///r/d.git@v2 wanted by e. A package name resolves to one directory for the whole build, so the graph needs one version of d
error: cannot add x@git:file:///r/x.git@v1: dependency cycle: x -> y -> x
```

A refused add leaves `build.ms` and `msc.lock` unchanged. `msc install` also reads each locked git package's `deps` after its
tree is checked: a dependency with no entry, a pin that is not the version a dependent names, a cycle, or a `file:` or
registry dependency of a git package is an error naming it. A transitive tree that does not hash to its locked value is
refused like a direct one (`error: c@git:file:///r/c.git@v1: hash mismatch for … msc.lock declares 'sha256-xrv0…' but the tree has 'sha256-Bstt…'`).
Measured with a candidate of this tree (`src/test/packageGitDeps.ms`): 35 cases pass, 16 of them fail with the commit before
this change; they cover a three-package chain (`b` needs `c` needs `d`: add locks three entries, an install in a fresh home
fetches all three, a program imports through the chain), a shared dependency (one fetch), two versions by `add` in both orders
and by a hand-edited lock, a cycle, and a tampered transitive tree.

On Windows the url part of a cache directory has `%` and the characters a file name cannot hold there (`: < > " | ? *`)
percent-encoded, so two urls never share a directory (`urlDirsOn` in `src/compiler/package/cache.ms`). Measured 2026-11-22
on d87 (native Windows) with a candidate of the change that landed as main `34894c78179`: the same 35 cases pass, the
repositories served from `file:///<drive>:/tmp/…`.

Not verified: an import of a dependency fetched over `https://` (no neutral public repository holds `.ms` sources; the https rows above stop at lock and install), `https://` on Windows and macOS, private repositories and credentials, a host that redirects, submodules (not fetched), a re-add to a moved ref, a git older than the protocol that allows fetching an arbitrary
commit, a registry dependency of a git package (refused, not resolved), a git dependency of a registry package, a lock whose
pruned entries are no longer needed (an entry nobody wants is replaced, never removed), a project that has two versions
side by side.

## Declared commands — `package.bin`

A package exposes a command by naming it in `package.bin`: key = what the consumer types,
value = a `.ms` entry relative to the package root. A command is always MetaScript source — never
a binary built at install time, never a binary committed to the package.

```ms
package: {
	name: "greeter",
	version: "1.0.0",
	bin: {
		"greet": "tooling/cli.ms",
	},
},
```

A command name is lowercase letters, digits and `-`, starting with a letter. Two gates fail loud
and install no command (both measured, exit 1):

```text
$ msc add rival@file:../rival
added rival → file:../rival
error: greet is declared by both greeter and rival
no command was installed

$ msc add badcmd@file:../badcmd
error: badcmd: command 'build': shadows the msc subcommand of the same name
no command was installed
```

A name colliding with an `msc` subcommand is refused at `publish` and again at install
(`RESERVED_COMMANDS`, `src/compiler/package/bin.ms`); the entry must be a relative `.ms` path
inside the package and must exist.

**The dep stays when the command is refused.** `msc add rival` above writes `rival` into
`build.ms` first, then refuses to install the colliding command — the dependency is the thing
you asked for, the command is a derived effect, and the refusal names both claimants so you can
drop one or address it as `msc x <package>:greet`. Rolling the dep back would undo the requested
operation to save you from a side effect you were just told about.

### Running one — `msc x`

`msc x <command> [args…]` resolves the command against the project's own `package.bin`, then
every dependency the project can see (`file:` deps, `msc.lock`, then the global manifest), and
runs the entry on Raiser from source. The project's own commands get no shim in `.msc/bin`.
**Everything after the command name belongs to the command**, including flags — `msc x greet
--release` passes `--release` to `greet`. The command's `argv` is `[<command name as declared>, …args]`
and its exit status is the exit status of `msc x`.

- `msc x` with no argument lists the declared commands.
- Two packages declaring one name is not an error until you run it: `msc x greeter:greet` picks one.
- Nothing is built or cached: there is no binary under `~/.metascript/cache/bin/`, and a `file:`
  dependency's edits show on the next run.

Measured end to end (2026-09-22, clean scratch consumer): `msc x greet Son` → `hello v1, Son`;
after changing the package to 2.0.0 with different output, the same invocation prints the new
output with no reinstall.

### Shims — running one by name

`msc add` and `msc install` write one shim per declared command into `<project>/.msc/bin/`,
listing what landed:

```text
$ msc add greeter@file:../greeter
added greeter → file:../greeter
  greet (greeter)
1 command(s) installed in …/.msc/bin

$ cat .msc/bin/greet
#!/bin/sh
# msc shim v1
exec msc x 'greeter:greet' "$@"
```

The shim names the package and the command, **never the version** — an upgrade rewrites
`msc.lock` (or the `file:` target moves) and the same shim keeps resolving. Measured: shim
SHA-256 identical before and after a 1.0.0 → 2.0.0 bump that changed output. On Windows the shim
is `<command>.cmd` holding `@msc x <pkg>:<cmd> %*`.

**A file that is not an msc shim is never overwritten** — it is left alone, reported, and the
install exits 1. Recognition is by the `# msc shim v1` / `rem msc shim v1` marker line (the
pre-marker formats are still recognised); a hand-written wrapper that merely mentions `msc x`
is foreign. Measured: a wrapper containing the words `msc x` survived `msc add` untouched.

Shims are pruned by the same sync that writes them: `msc remove` (or a package renaming its
command) leaves no stale shim behind — measured: `msc remove greeter` prints
`pruned 1 stale command(s) from …/.msc/bin`.

Global install is explicit: `msc install -g greeter@file:../greeter` adds the package to
`~/.metascript/global/build.ms` and writes the shim into `~/.metascript/bin/`, beside `msc` and
already on `PATH`. `msc add` never touches the global namespace, and `msc remove -g greeter`
undoes a global install — manifest entry and shim both (measured).

### Trust boundary — what runs when

**Installing runs no package code.** `msc add`/`install` parse `build.ms` with the compiler's
own AST parser and write files; there are no lifecycle scripts and nothing executes. This is
deliberate — install-time execution is the top malware vector in npm-land, and the design keeps
it structurally impossible.

**Building runs package compile-time code, but cached dependencies are restricted.** Macros,
decorators and `@comptime` blocks whose canonical source path is under `~/.metascript/cache/`
run with only pure host bridges and read-only filesystem bridges. File mutation, process and
environment access, execution, standard I/O, clocks, archive handles, and every new or
unclassified host bridge fail loud at `CallHost`. The capability default and dispatcher gate
live in `src/raiser/hostRegistry.ms` and `src/raiser/vm.ms`; the cache-path boundary and
per-invocation policy live in `src/compiler/meta/hostPolicy.ms`; `hostTable.ms` is the explicit
allowlist.

This is an integrity and execution boundary, **not a confidentiality boundary**: cached macro
code may read any file the compiler user can read. Project-local code, `file:` dependencies and
the compiler's own standard library are outside the cache boundary and retain full host access.
After compilation, the package command itself also runs with the user's normal permissions.
`msc.lock` records a registry archive's integrity hash. `msc add` and `msc install` check it when
they download the archive and refuse a missing or mismatched one; a build reads the extracted
cache directory without hashing it again (see Verified below). Checked once is not audited.

## Command reference

| Command | Behavior |
|---|---|
| `msc init <name>` | Scaffold the two-line graph `build.ms` (`export default executable({ entry: path("src/index.ms") })`) and `src/index.ms` ending in a bare `main();`, so `msc build` / `msc run` take the project without a file argument. Measured 2026-11-10 on a candidate of tree `97f6320958bf`: `msc build` printed `Built index → <dir>/out/index`, `msc run` printed `hello, metascript!`. |
| `msc add <spec> [-D]` | Add a dep to `deps` (or `devDeps` with `-D`) in `build.ms`, then install commands. Spec: `name` (registry latest), `name@1.2.3`, `name@file:path`, `name@git:<url>@<ref>` (see `msc.lock`). Also rewrites `msc.lock` for registry and git. |
| `msc remove <name>` | Remove the dep from `build.ms` + `msc.lock`, then prune its shims from `.msc/bin/`. `-g <name>` removes a global install (manifest + `~/.metascript/bin/` shim). |
| `msc install` | Verify locked deps are present, install commands into `.msc/bin/`; fetches a git entry missing from the cache at its locked commit and checks the tree of one that is there (see `msc.lock`); refuses transitive registry deps, a missing `msc.lock` and a registry/git dep it has no entry for. `-g <spec>` = global (see shims). |
| `msc x <cmd> [args…]` | Run a declared command. No argument lists them. |
| `msc publish [--dry-run]` | Pack `package.files`/`package.ignore` selection and upload with the stored token; the metadata sent to the registry carries `bin`, so the registry can show which commands a package installs (server-side exposure pending — `.inbox/landing/pkg-bin-metadata.md`). `--dry-run` prints the resolved list — measured: `files: 3 … build.ms, src/index.ms, tooling/cli.ms`. |
| `msc login` / `msc logout` | GitHub device-flow OAuth → registry bearer token in `~/.metascript/credentials` (mode 0600); logout revokes server-side then truncates. |
| `msc whoami [--json]` | Verify the token against the registry. Measured with a rejected token: exit 1, `error: token rejected by registry (expired or revoked)`. |
| `msc org …` | Registry organization management (`src/compiler/package/org.ms`). |

On the graph scaffold from `msc init`, `msc add` creates project settings without replacing the
node. On Linux/rtx, tree `82028bfd70a9`, `msc add lib@file:../buildLibrary` succeeded,
`msc build --list` printed `default  executable`, and an import of `lib/index` printed `one`.
`msc add -D` into a direct `export default {}` likewise made the import work. Pins: `--build-correctness`
in `src/test/projectConfigCommands.ms`. Neither case was rerun on macOS or Windows.

There is no `msc update` yet — bump versions by editing `build.ms` / re-running `msc add`.

Publish metadata (`description`, `license`, `repository`, `homepage`, `keywords`, `author`, and
`bin`) and file selection (`files`, `ignore` — `.gitignore`-subset globs; `.git/`, `out/`,
`.msc/`, `msc.lock`, `.env*` and friends are always excluded) live on the `package` block.
`~/.metascript/cache/` holds registry archives (`download/registry/<name>/<version>.zip`) and their
extracted files (`extracted/`), and the tree of each git dependency (`extracted/<url>@<commit>/`);
`src/compiler/package/cache.ms` owns the layout. No command binary lives there.

## Verified / not verified

Measured 2026-09-22 on `msc` v0.2.55 (installed build `b201f063`; hardening behaviours on
worktree candidates): `entry`/`outFile`/`optimize` builds, dep import by name+subpath, `file:`
add/remove, `msc x` (before and after upgrade), project + global shims, both refusal gates, the
foreign-shim refusal, `remove -g`, `publish --dry-run`, `whoami` error path, `msc init` scaffold.
The macro sandbox was probed with the same dependency source under a redirected
`~/.metascript/cache/`: before the change it wrote `/tmp/msc-sandbox-red/pwned`; after the change
`msc check` exits 1 naming `msFsWriteFileMode` and the dependency module, and the file is absent.
A cached macro using `msFsExists` plus a project-local macro using `msProcessPlatform` both check
clean.

Measured 2026-10-24 with a candidate built from `516108dbf`, `HOME` redirected to an empty
directory and the archive served from `http://127.0.0.1`: a lock entry with `url` and the archive's
`integrity` and an empty cache printed `downloading probepkg@1.0.0...`, `extracted probepkg@1.0.0
(2 files)`, `all 1 dependencies OK`, leaving `cache/download/registry/probepkg/1.0.0.zip` and
`cache/extracted/probepkg@1.0.0/{build.ms,index.ms}` and nothing else but `.update-check`. A build
importing it printed `hello from cache`. After editing the cached `index.ms`, the next build printed
`TAMPERED` and `msc install` still printed `all 1 dependencies OK`. With an empty cache and a
changed or absent `integrity`, `msc install` printed `error: probepkg@1.0.0: integrity missing or
mismatched` and `1 missing, 0 OK`, exit 1. A hand-written git entry with `commit: "abc123"` and a
directory at `cache/extracted/github.com/acme/foo@abc123/` built and printed `from git cache`;
removing the `commit` gave `Cannot resolve module 'foo/index'`; `msc install` refused the entry.
Not verified: a `file:` dep's transitive deps through the cache, Windows paths, a real registry.
