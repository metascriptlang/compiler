# Contributing

The compiler is written in MetaScript. Working on it means building it with the previous release, running the suites, and syncing the result into `~/.metascript/` so downstream projects pick it up.

## Prerequisites

- A released `msc` on your `PATH`: `curl -fsSL https://metascriptlang.org/install.sh | sh`
- The prepared LLVM toolchain bundle for your host, msc's default C compiler. msc looks for it at `$MSC_NATIVE_TOOLCHAIN`, then beside its own runtime root, then at `~/.metascript/msc-toolchain` (`nativeToolchainPath`, `src/compiler/toolchain.ms`). `zig` runs only when `--cc=zig` names it: the bundle builds Linux (glibc and musl), macOS and Windows on x86_64 and arm64, wasm32-wasi and bare wasm32 from every host, and refuses by name a target it does not carry, such as FreeBSD or Linux on another CPU.
- Submodules checked out: `git submodule update --init --recursive` (C libraries under `vendor/`, editor plugins under `tools/editor-plugin/`)

## Build

```bash
msc build src/index.ms --danger --output=msc              # optimized self-host binary
msc build src/index.ms --danger --cc=clang --output=msc   # macOS: adds thin LTO
msc run src/index.ms                                               # unoptimized build + run
```

Optimization level and LTO are separate axes. The default build is `-O0 -g`, `--release` is `-O2`, `--danger` is `-O3`; a plain build of the compiler runs about 4.5x slower than `--danger`. `--lto` is resolved after the C compiler is known: `--danger` takes thin LTO where the toolchain can link it and drops it with a notice where it cannot. Measurements and method: [docs/BUILD-PERF.md](docs/BUILD-PERF.md).

## Test

```bash
msc test src/utils/string.ms --tests-in-dir   # one module's tests: the check while you edit
msc test src/utils/string.ms          # one file plus the tests of everything it imports
msc test src/index.ms                 # full compiler suite

msc run src/test/corpus/run.ms                        # corpus: C/JS parity + RSS lanes, ~19 min
MSCORPUS_SAN=1 msc run src/test/corpus/run.ms         # corpus: ASan + reference-count ledger, ~10 min
MSCORPUS_FILTER=leak msc run src/test/corpus/run.ms   # substring subset
msc run --target=raiser src/test/guard/run.ms          # lifecycle guards
```

`test` is a keyword and a test body asserts with `assert`; see [docs/LANG-TEST.md](docs/LANG-TEST.md). `msc test <file>` runs that file's `test` blocks plus those of its transitive imports inside its own package (the directory of the nearest `build.ms`, or the file's directory without one), never a dependency's; `--tests-in-dir` keeps only the modules under the entry's directory, and `--tests-shard=<i>/<n>` runs every n-th tested module. While you edit, run the one check that observes your change; the full suite and the corpus belong to the land gate ([src/test/CLAUDE.md](src/test/CLAUDE.md) §Running). Corpus runners test `./msc` when it exists, otherwise the installed `msc`; `MSC=<path>` overrides.

A lifecycle guard is proven red on a binary that has the bug before it is trusted green. A fixed bug gets a contract in the test module that owns its invariant, never a numbered bug file; [src/test/CLAUDE.md](src/test/CLAUDE.md) says where. Bugs and gaps you can hit today are listed in [docs/KNOWN-ISSUES.md](docs/KNOWN-ISSUES.md), each measured on a named commit.

## Sync into ~/.metascript

```bash
./msc run --target=raiser tools/syncLocalBinary.ms              # binary + std + runtime + vendor
./msc run --target=raiser tools/syncLocalBinary.ms check      # dry run
./msc run --target=raiser tools/syncLocalBinary.ms no-binary  # this tree's std and runtime with the installed binary
```

Each sync installs one directory, `~/.metascript/versions/<commit>/`, and then points `~/.metascript/bin/msc` at it, so a build that is running keeps the version it started with. Versions no `msc` runs from are removed, except the current one and the one before it. Run it from a tree whose `vendor/` submodules are checked out, because the version carries them.

## Pipeline

```
Source.ms --> [1 Parse] --> [2 Check] --> [3 Transform] --> [4 Analyze] --> [5 Codegen] --> C / JS
```

Parse is recursive descent with Pratt precedence. Check is three passes (collect, resolve, check) with cross-module resolution through an export registry. Transform lowers rich syntax to a minimal shape, with a few C-only passes. Analyze injects reference-count operations (cross-scope last-read, branch-aware). Codegen emits C first and JavaScript second. Architecture: [docs/PIPELINE.md](docs/PIPELINE.md). File map: [docs/PROJECT-STRUCTURE.md](docs/PROJECT-STRUCTURE.md). Transform catalogue: [docs/TRANSFORM.md](docs/TRANSFORM.md).

**Codegen is a thin emitter.** `src/codegen/c/` dumps what earlier phases already decided. Before adding logic there: type resolution belongs in the checker, desugaring and lowering in `src/transform/`, ownership in the analyzer. Only C syntax emission belongs in codegen.

## Entry point: there is no `main()` auto-call

A program is the top-level code of its entry module; `main` is an ordinary function. A program that relies on an implicit call builds, links, prints nothing and exits 0.

| Signature | Call site |
|---|---|
| `main(): void` | `main();` |
| `async main()` | `await main();` |
| `main(): number` as exit status | `process.exit(main());` |

A module that is both a CLI and a test target needs a guard, because a test build still executes top-level code: `src/index.ms` ends with `when (!testBuild) { process.exit(main()); }`. Exit happens when the event loop is empty; an unhandled rejection exits 1. `process.exit()` skips both.

## Writing MetaScript in this tree

Follow the [MetaScript Authoring Standard](docs/LANG-PREFERENCE.md) for preferred constructs,
explicit numeric widths, storage/API choices, formatting and complete recipes. It is the
standalone authoring handbook; this contributor guide owns repository workflow, not a duplicate
language/style checklist. Use the [language reference](docs/LANG.md) for precise meaning and
acceptance rules.

## Runtime C

Do not pass structs of 16 bytes or more (for example `msString`) through `...` variadics in `runtime/core/`; some toolchains miscompile it. Take a pointer and a count instead:

```c
msString msStringConcatMany(int64_t count, ...);              // no
msString msStringConcatArr(const msString* arr, int64_t n);   // yes
```

`emitCallExpr` in `src/codegen/c/expressions.ms` rewrites calls to such helpers into a stack-local array fill plus pointer pass; a new array-taking helper needs that intercept extended.

## Editor plugins

```bash
bash tools/editor-plugin/build.sh --install   # after grammar or highlight edits
```

## Releases

`tools/release.sh` reads `VERSION` from `src/compiler/usage.ms`, builds the release archives for macOS, Linux and Windows, and publishes the GitHub release; `msc upgrade` and the install script resolve the latest one.

## Reporting bugs

Open an issue with a minimal `.ms` reproduction, the `msc --version` output, the host OS and the exact command. The fix pins that reproduction in the test module that owns its invariant.
