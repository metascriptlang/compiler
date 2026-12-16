# Tests — where a test goes and how it runs

Examples per tier, the corpus directive contract, the two-tree convention and the emit-diff recipe: [`docs/TESTING.md`](../../docs/TESTING.md).

When measuring TypeScript compatibility, read [`compat/typescript/README.md`](compat/typescript/README.md) for the optional oracle lane's commands and interpretation, because backend parity alone does not establish TS compatibility.

When changing `std/serialize/json` parsing or stringify, run [`compat/jsonTestSuite/README.md`](compat/jsonTestSuite/README.md) on c, js and raiser, because the corpus json programs do not cover the suite's malformed and edge inputs.

## Where a test goes

| Tier | Lives in | Use for |
|---|---|---|
| Inline `test "…" { }` | the module under test | function-level invariants — one assertion concept per test, the name states the invariant, `assert` only |
| Language | `lang/*.ms` | user-visible behaviour end to end — no compiler imports, one file per feature group |
| Pipeline | `c/*.ms`, `js/*.ms` | emitted C/JS through `compileToC` / `compileToJS` — pin the load-bearing tokens, pair with a `lang/` test that runs the code |
| Phase handoff | `handoff/*.ms` | contracts between adjacent phases |
| Corpus | `corpus/programs/<invariant>.ms` or `<invariant>/main.ms` | standalone programs byte-compared across lanes — the contract lives in the `// @…` directive head |
| Mixed placement | `wasmmix/programs/<name>/main.ms` | one program built all-C, all-JS and mixed (`@wasm` functions in wasm), stdout byte-equal across the columns its `@columns` names; `MSC=<path> msc run src/test/wasmmix/run.ms`, pure parts tested in `wasmmix/spec.ms`; the gate's opt-in `wasmmix` lane (`--with wasmmix`, `--full`; needs `~/projects/emsdk`, so rtx) runs the boundary unit modules and every program, 124/124 pass in 15m58s on rtx (programs only, 2026-12-01); `WASMMIX_MODE=release\|danger` reruns it with that flag, leaving out dev-only diagnostics, and `// @modes: dev, release` limits a program to the listed modes; `WASMMIX_BROWSER=1` (Chrome) or `=firefox` adds the browser column |
| Lifecycle guard | `guard/*.ms` | one DRC-ledger invariant per file, trusted only after it was proven red (`guard/README.md`) |
| DRC counter pin | `drcStat/run.ms` + `drcStat/programs/` | exact `MS_DRC_STAT` deltas of a runtime build; a standalone build-and-run driver, run by hand |

- **Register each runnable test module** in its `lang/`, `handoff/`, `c/` or `js/` index. Corpus and lifecycle-guard runners discover standalone entries; imported fixture modules are not entries.
- **Place new regressions by their invariant and consumer boundary**, not a bug number.
- **A `<module>Parked.ms` stays unregistered.** It holds the contracts of that module that are red because of an open compiler bug; the inbox card names it on its `Parked at:` line, and the fixing session moves its tests into the module and deletes it.
- **Corpus stdout is deterministic** — no timers, randomness, addresses, RSS or timing prints; ordered output, fixed loop bounds. Extend an existing invariant program when a variant shares its oracle.

## Anti-patterns

- Tests in `/tmp/` or `examples/` — always under `src/test/`, because no runner or gate discovers them elsewhere.
- One mega-test that asserts twenty things — split it, so a failure names the invariant.
- `console.log` inside a `test` block — its runner does not inspect stdout for correctness. Standalone corpus programs use stdout as their oracle.
- Skipping a flaky test instead of root-causing it, because the skip hides a race the gate meets again.
- Coverage by self-host alone — self-host green says the compiler compiles itself, not that the feature works.
- A fix where DU + generics + RC + closures interact without a test of that exact combination.
- Fuzzy comparison in a differential runner — fix the program or classify it out with `@xfail(<lane>)` and a reason; any normalization is enumerated in the runner with its reason.
- A test outside its obvious tier without a header comment saying why and where its siblings live.

## Running

Every build/runner, however short, follows workspace `CLAUDE.md` §Shared machines through `~/metascript/.gate-host/run-remote.sh`. Select platforms per test: macOS-only uses `--mac`; direct local `MAC_ONLY=1` is only for this Mac's screen/devices/Xcode, not macOS dependence alone. `run-remote.sh` copies only tracked and unignored files and each call may pick another host, so `./msc` never travels: build the candidate and run every check that uses it in one call:

```bash
~/metascript/.gate-host/run-remote.sh --cores 8 --job "<session>: <what>" -- bash -c \
  'msc build install --prefix=. && ./msc test <owner-file> --tests-in-dir --release --lto=off && MSC=$PWD/msc MSCORPUS_ONLY=<names> msc run src/test/corpus/run.ms'
```

The candidate is the graph's `msc` step (`--danger --lto=off --trimpath`, `tools/build/compiler.ms`) installed at `./msc`, because a later call on the same host with the same compiler source takes it from the host's store instead of building it again: on d87 2026-12-16 the first job built it in 296 s and a second job in another directory took it in 7 s, where the hand build `--output=msc` took 327 s. `msc` on the host's `PATH` is the last synced build (`~/.metascript/BUILD`), not the slice's merge base. When the slice changes `std/meta` or anything else the compiler imports from std, build with a builder at the tree root, because the host's `msc` loads its own std: `cp "$(command -v msc)" builder && ./builder build install --prefix=.`. Light work stays on the Mac: edits, reads, `./msc check src/index.ms`, emitting one small program.

Every run belongs to one of three flows, chosen by when it runs:

| flow | when | what runs | wall |
|---|---|---|---|
| **edit loop** | while a slice is in work, including before each commit (one candidate job covers the commits split from its tree, repo `CLAUDE.md` §Commits); ends at ready | `./msc check src/index.ms`, then one check per changed contract, red on the old compiler and green on the candidate; last, once on the tip to submit, the ready check | candidate build 2–5 min the first time a host builds that compiler source, seconds when it is unchanged; then under 60 s per check; ready check 10–20 min on Linux |
| **land gate** | once per slice, submitted the moment it is finished and ready (workspace `CLAUDE.md` §Worktrees and landing) | `tools/gate.ms run` through the gate queue: the core lanes the diff picks, plus the lanes and corpus programs the owner names at submit, compared with `known-red.json`; `--full` at a release or when a change is suspect | `~/metascript/.gate-host/README.md` §The gate; waited on with `gate-queue wait` in the background |
| **release ladder** | cutting a release (`docs/GIT-FLOW.md`); landing on `main` and syncing the binary are not releases | `tools/gate.ms run --release` plus the fixpoint check | hours |

Lanes, `msc test src/index.ms`, the tier indexes and corpus sweeps run only in the land gate and the release ladder, because one of them during an edit holds a host and the person for tens of minutes while the land gate runs it anyway.

### Edit loop

When a check changes cache state or compares reuse, give it a fresh `MSC_CACHE_DIR` and a
fresh `HOME` (or `MSC_NO_GLOBAL_CACHE=1`) as [BUILD-CACHE.md](../../docs/BUILD-CACHE.md)
describes, because a fresh working directory alone still inherits an exported `MSC_CACHE_DIR`
and the shared global store. Keep the perf runner's cold controls cold.

**Check the changed contract with its smallest real consumer, in under 60 s per check.** Build one candidate when compiler code changed, then prove the regression red on the old compiler and green on the candidate, including the required backend variants. You choose the checks from the diff. The loop ends with the ready check, `~/metascript/.gate-host/README.md` §Ready: the slice merged onto current `main`, built as a Linux candidate, every test of its own green on every cell it runs in, a self-host chain when it changes what the compiler does to itself, and the shared records it moves re-recorded (`gate-queue ready-check <slice> <host>` automates the candidate and the derived own tests, not the self-host chain). That proof runs once, on the tip you will submit: a clean rebase keeps it, a wider run before the last edit is a probe and no part of it, and after a red of its own it reruns the named cases before one last whole run (`~/metascript/docs/LANDING.md` §The test, step 4). The land gate catches interactions between slices, not what the loop skipped, because a slice's own red found there costs a full gate on a shared host. When the smallest consumer cannot finish in 60 s, run it once and add it with its measurement to `docs/TESTING.md` §Edit-loop check costs.

Build a candidate per compiler edit, in the same `run-remote.sh` call as the checks that use it (above). Prove red with the test on a candidate built without the fix (build once before applying it, the TDD order), or on the host's `msc` when the installed build still shows the bug, or on `$MSC_BASE`, the compiler of the tree's merge-base with `main` that `run-remote.sh --msc-base` puts beside the candidate in the same call (`MSC=$MSC_BASE $MSC_BASE test <pin>`): a host build with the same compiler tree is reused, else the merge-base is built once on that host (rtx, 2026-12-11: the first call built `9c0a89285182` in the staging, the next ran `$MSC_BASE --version` with no build, `run=1s`). Then one check per changed contract:

| the diff changes | check | measured |
|---|---|---|
| a function or language invariant in one module | `./msc test <owner-file> --tests-in-dir --release --lto=off`; when the test calls the compiler in process, `./builder test <owner-file> --tests-in-dir --release --lto=off` with no candidate (first two notes below) | 4–50 s; 54–129 s for a module that imports the compiler, most of it the test binary's build (`docs/TESTING.md` §Edit-loop check costs) |
| program output, exit status or lifetime | `MSC=./msc MSCORPUS_ONLY=<exact,names> msc run src/test/corpus/run.ms`; add `MSCORPUS_RAISER=1` when the diff adds or edits that program, and `MSCORPUS_SAN=1` for its SAN contract | 4–10 s per program; the Raiser cells about 0.25 s each |
| when a call's operands are read, hoisted or snapshotted (`conditionalExprLower.ms`, `operandOrder.ms`) | the owner file, plus `./msc test src/test/handoff/raiserSourceValues.ms --tests-in-dir --release --lto=off` and the corpus programs named `*Order*`, `refArgument*`, `raisingCall*` with `MSCORPUS_RAISER=1`, because `raiserSourceValues` pins a value struct argument at its read-at-call result and no corpus program does | 25 s plus the programs |
| one lifecycle invariant | `MSC=./msc GUARD_ONLY=<names> msc run --target=raiser src/test/guard/run.ms`; keep its ledger oracle (`guard/README.md`) | 1–5 s per guard |
| the tests the diff itself adds or edits, all at once | `./msc run tools/gate.ms own --subject=$PWD/msc` in the candidate's call: the changed test modules, corpus programs (Raiser and SAN) and guards as one run of the build graph, the set the ready check derives (`tools/gate/own.ms` `ownChecks`); `--dry-run` prints the set and the command, and without `--subject` the graph builds its own candidate | 93 s for one tier module, one corpus program and one guard; 169 s when a compiler or std module takes it through the suite lane (rtx, 2026-12-12, tree `64ddf1b1a60b`, host msc `54d83066fb2a` as builder and subject) |
| what one program emits | `./msc build <prog.ms> --emit=c`, then read that module's C | seconds |
| the cost of one flow | `MSPERF_BASE=<old msc> MSPERF_PROGRAMS=711 MSPERF_RUNS=1 msc run src/bench/compiler/run.ms`, read the rows of the flow you changed (`docs/BUILD-PERF.md` §Measuring by flow) | one program per arm |
| formatting | `MSFMT_ROOTS=<dir> msc run src/test/fmt/run.ms` on the directories you changed | 6.6–13.5 s for `src/utils` |
| LSP behaviour | `msc run src/test/lsp/run.ms` (the replay scenarios) | 37–44 s |
| Solana, native boundary or HCR | the named failing consumer with its host and backend; recipes in `docs/TESTING.md` | not measured |
| `std/` or `runtime/` inputs | the checks above, with a candidate beside the changed support trees; `tools/syncLocalBinary.ms` belongs to delivery | as above |

- **A test that calls the compiler in process needs no candidate.** When the owner file imports the compiler's modules and calls them, copy the host's `msc` to the tree root and let it compile the test: `cp "$(command -v msc)" builder && ./builder test <owner-file> --tests-in-dir`. The test binary is compiled from the tree's source, so the edited logic is what runs, and a compiler at the tree root reads the tree's `std` and `runtime`. Measured on rtx, 2026-12-10, tree `b2ee765fc653`, host msc `b1ead303a673`, job "build-optimization: S3c probe, in-process tests compiled by a builder at the tree root", five runs in 94 s with no compiler build: `src/utils/sourceLines.ms` `Tests  9 passed (9)` in 5 s; after changing `lineStart` in the tree, the same command `AssertionError: ix . lineStart ( 1 ) == 0`, exit 1, in 3 s; `src/test/checker3pass/invariant.ms` exit 0 in 64 s; with a type error appended to the tree's `std/core/string/shared.ms`, `./builder` stopped on `Type 'string' is not assignable to type 'int32'` while `msc` from `PATH` still passed 9, because it reads its own std. Build the candidate when the compiler itself is the subject: the test spawns a compiler (it reads `MSC` or `execPath`, or calls `builtModuleC` of `src/test/helpers.ms`); the test's own code is what must compile or behave differently (the `lang` tier, a test written in syntax the slice adds, `comptime` or macro code in the test file); or the check is a corpus, guard, hcr or lsp run. The graph does this for the tiers that spawn no compiler (`tools/build/tierSubjects.ms`): `cp "$(command -v msc)" builder && ./builder build tests` plans the compiler build only for c, js and lang (`msc build tests` keeps it for every tier, because a compiler not at the tree root reads the installed `std` and `runtime`, not the tree's); one such tier (crypto) ran in 39 s on rtx with no compiler build and was `reused` in 58 ms on the second run (2026-12-11). Not measured: a whole tier compiled this way on Windows or macOS.
- **Build a test binary as the land gate and the ready check do, `--release --lto=off`.** `msc test` alone builds it at `-O0`, where a compiler running in process is ten times slower, so a case that compiles a whole program takes 10–20 s instead of about 1 s. Measured on rtx, 2026-12-12, tree `772177d4f6cc`, host msc `cb79f81ba307` as `./builder`, each module's two arms in one call, load uncontrolled (jobs "raiser-speed-drc fastproofs: debug vs release test binary, …"): test run without and with the flags `raiserStructAddress` 93.0 s / 8.6 s (9 cases, slowest 21.8 s / 1.1 s), `rgen.ms` and `eval.ms` 100.8 / 5.7 s and 86.6 / 5.3 s (491 tests), `src/compiler/compile.ms` 105.1 / 45.0 s (1004 tests); module wall 183 / 87 s, 186 / 65 s, 140 / 54 s, 185 / 129 s. What remains is the build of the test binary, about 45–70 s of graph check and lowering for a module that imports the compiler. The `-O0` binary keeps its UB checks, which the release ladder runs (`tools/build/laneGraph.ms` `testMode`).
- **`msc test <file>` without `--tests-in-dir` also runs the tests of every module the file imports from its own package**, the directory of the nearest `build.ms`. This repository is one package, `std/` included, so for `src/analyzer/inject.ms` that is 102 test files in 85–122 s, against 7 files with the flag (lc-1, tree 651e100ee). A dependency's tests never run: `src/test/c/testsOwnPackage.ms` builds an app with its own `build.ms`, two `file:` dependencies, a sibling package and a std import, and on rtx (2026-12-14, slice `wt/fix-test-own-package`) the candidate passed its 4 cases while main's selection (msc 9f3340ede887) failed 3, its manifest-less case running `Test Files  56 passed | 1 failed (57)` where the candidate's run holds only the entry directory's modules.
- **Split a performance question by flow.** Run one program and one flow per measurement (`MSC_FLOWS`, `MS_DRC_STAT`, `src/bench/compiler/emitCostScan.ms --diff`, or one program under `perf record`); a whole-compiler A/B waits for the land.
- **Measured per-file costs and the checks over budget** are in [`docs/TESTING.md`](../../docs/TESTING.md) §Edit-loop check costs; a check that cannot finish in 60 s is added there with its measurement.
- **The guard runner's JS leg calls `msc` from `PATH`.** A host without it reports exit 127 as a red guard.

### Land gate

**When the slice is finished and every consumer it reaches has passed on a Linux candidate, run its ready check and submit it at once** (`gate-queue ready-check`, `submit`, then `wait` in the background; workspace `CLAUDE.md` §Worktrees and landing, the Mac land queue only when that section says so). What the change reaches and the evidence each reach needs is `~/metascript/docs/LANDING.md`; `./msc run tools/gate.ms run --dry-run` names the core it runs and the lanes it leaves to the full gate, a floor of that reach; name what else the change reaches with `gate-queue submit <slice> --with <lanes> --programs <names>`, or `--full` when you cannot bound it. Do not run a separate gate first, because that duplicates the land gate.

**After a RED, return to the edit loop: reproduce the named failures (`queue/<slice>.red`) through `run-remote.sh` on a candidate of the tip, name why the ready proof missed them and add that check, then fix, redo the ready check and submit the new tip** (`~/metascript/docs/LANDING.md` §Answering a red). The corpus FAIL line quotes the stdout the cell printed. Fix new reds; let the existing known-now-green pruning handle entries the gate proved green. Do not use another full gate to find out whether the same failure remains.

### Traps

- **A compiler reads `std/` and `runtime/` from beside its own binary** — `./msc` is the candidate with this repo's trees, `msc` on `PATH` is the last published build with `~/.metascript/`.
- **Runners test `./msc` when it exists, else the installed `msc`** — `MSC=<path>` overrides, and the runner header prints the choice.
- **`msc run <runner>` runs the harness, `MSC` names the subject** — `./msc run <runner>` alone inverts that: the harness gets the new compiler while every program is still built by the old one.
- **One `msc` build at a time per tree, and never `rm -rf out` first** — both produce a red that names a different file every run; check `uptime` before trusting a timing.
- **Checker-source handoff contracts run natively**; a runtime/backend claim additionally needs a real language or corpus consumer.
- **The owning tier indexes are land-gate entries**. `src/test/index.ms` is not; run a new module with `msc test <file> --tests-in-dir` and register it in its owning tier index, which the land gate runs.

## When you fix a bug

1. Reproduce it with a minimal program and save it.
2. Apply the fix.
3. Add a contract to the owner module under `lang/`, `handoff/`, `c/` or `js/`, or create a semantic family there when no owner exists. Import new runnable modules in the tier index.
4. If the bug changes program output or exit status, add a standalone semantic corpus consumer with an absolute expected oracle, and exercise its required backends. A duplicate of the same owner and oracle is not a new contract.
5. If found by self-host, prove the user-visible path with a focused language test.
6. Run the focused regression in the edit loop, plus the owning-tier module when discovery or integration needs it. When the slice is ready, submit it to the land gate as above; the land gate must show no new red.

A user-visible feature lands together with the corpus programs that pin its observable behaviour through every lane.
