# MetaScript LSP Roadmap: From Prototype to Production

This document outlines the strategy for evolving the MetaScript Language Server Protocol (LSP) implementation into a production-grade tool, leveraging the **Trans-Am** incremental query engine and aligning with the **Multi-Module Build Specification**.

## 1. Historical status (March 2026)

The roadmap/status labels below record that period, not current latency, completeness or
implementation approval. Source owners and focused LSP consumers take precedence; no LSP
runner or performance measurement was rerun for this documentation repair.

### LSP Module (`src/compiler/lsp/`)
- **Status**: Production-Ready Core, Cross-Module Aware.
- **Capabilities**: Semantic Tokens, Cross-module Hover/Definition, Zero-lag Completion, Transitive Diagnostics, Circular Dep Warnings, Doc Comment extraction, Request Queue with stdin drain + coalescing.
- **Architecture**: "Thin Server" adapter. Intelligence lives in the compiler (`src/checker/suggest.ms`). Single-threaded with `select()`-based message draining.

### Trans-Am Engine (`src/compiler/transam/`)
- **Status**: Core Engine Complete (historical status). Durability + stdlib optimizations landed. Design: [`TRANSAM.md`](TRANSAM.md).
- **Capabilities**: Red-Green query invalidation, content-addressed hashing, dependency tracking, ExportRegistry integration, version-based cancellation, module dep graph with cycle detection, stdlib durability (G2-G5).

### Intelligence (`src/checker/suggest.ms`)
- **Status**: Production-Ready in the historical roadmap below; not a fresh certificate.
- **Capabilities**: AST semantic analysis, relative delta semantic tokens, workspace-wide usage tracking, rich markdown hovers.

---

## 2. Reference-Inspired Architecture: Phase Mapping

MetaScript follows standard reference patterns where the compiler is the primary source of truth for the IDE.

| Phase | LSP Usage | Reference Pattern (`suggest.ms` equivalent) |
|-------|-----------|---------------------------|
| **1. Parse** | `findNodeAtPosition`, `sgCollectSymbolsInFile` | `findNode`, `ideOutline` |
| **2. TypeCheck** | `sgQueryAtPosition`, `sgTypeToString` | `symToSuggest`, `forth` |
| **3. Transform** | HCR Visibility, Move Semantics Hints | `ideExpand` (macro expansion) |
| **Trans-Am** | Incremental Invalidation | `ModuleGraph.markDirty` |

---

## 3. Production Roadmap

### Phase 1-3: Core Responsiveness (COMPLETE)
*   ~~[x] **Trans-Am Integration**: Swapped document store for incremental query engine.~~
*   ~~[x] **Cancellation**: Integrated `db.cancelCtx` to abort stale computations on keystroke.~~
*   ~~[x] **Completion Cache**: Zero-lag filtering for character-by-character typing, served only to a request of the same file, line, completion kind and prefix start column.~~
*   ~~[x] **Request Queue + stdin Drain**: `select()`-based non-blocking stdin check drains all buffered messages before processing. Coalesces auto-fired requests (inlayHint, semanticTokens, documentHighlight) per file. Supersede detection skips requests invalidated by later `didChange`. `setvbuf(stdin, _IONBF)` ensures `select()` accuracy. Eager `dbTypeCheck` on `didOpen` warms cache so auto-fired requests return correct results immediately.~~

### Phase 4: Reliability & Standards (IN PROGRESS)
*   **Goal**: Full protocol alignment and workspace-wide coverage.
*   **Tasks**:
    - ~~[x] **Protocol Alignment**: Audit `SymbolKind` and `DiagnosticSeverity` against industry standards.~~
    - ~~[x] **Semantic Tokens**: Server-side highlighting for types vs variables.~~
    - [ ] **Global References**: Expand `textDocument/references` to use a background-indexed Trans-Am store instead of just open files.
    - [ ] **Safe Rename**: Project-wide rename validation using the global index.

### Phase 5: Multi-Module Fidelity (COMPLETE)
*   **Goal**: Eliminate `unknown` types on imports and enable member completion for external modules.
*   **Tasks**:
    - ~~[x] **Incremental Export Registry**: `ExportRegistry` on `TransAmDb`, lazily populated via `dbEnsureExportsRegistered`. Phase 1 (`collectTopLevelLocal`) runs on-demand for unregistered dependencies. Invalidated on file change + transitive dependents.~~
    - ~~[x] **Dependency-Aware Type Checking**: `dbTypeCheck` builds `ImportEntry[]` from AST + dep edges, creates synthetic `Module`/`ModuleGraph`, calls `checkProgramWithRegistryCancellable` with full cross-module visibility.~~
    - ~~[x] **Circular Dependency Warnings**: Native LSP diagnostics at import lines. `detectCycle` in moduleDeps.ms. `CircularDep` carries `importLine` + `importNames`.~~
    - [ ] **Project-Wide Indexing (Background)**: On startup, crawl the `loadOrder` (from the Pillar A build graph) to populate the Trans-Am cache with `dbGetExports` for the entire project. Blocked by G6 (async infrastructure).

### Phase 5.5: Incremental Performance (MOSTLY COMPLETE)
*   **Goal**: Close gaps found via audit against standard references and rust-analyzer (Salsa, DefMap, PrimeCaches).
*   **Audit date**: 2026-03-07. Compared against standard reference compilers and rust-analyzer.
*   **Tasks**:
    - ~~[x] **G1: Early Cutoff** — Done differently from the plan (9b2c5501b6): Trans-Am decides validity by change revisions, not output hashes; Preprocess and Parse keep their previous revision when the preprocessed text is exactly equal, pinned in `src/compiler/transam/index.ms` tests. Cross-module cutoff on an unchanged interface is the cache-reuse arc's.~~
    - ~~[x] **G2: Durability for Stdlib** — Mark std/ files as `TaDurability.High` via `dbSetStdPath` prefix matching. Skip `tryMarkGreen` recursive verification for High-durability entries (they never change during a session). HIGH durability skip still checks `computedAt` for safety. Standard reference: `belongsToStdlib`. rust-analyzer: 3-tier version vector skips sysroot.~~
    - ~~[x] **G3: Stdlib Export Freeze** — Skip re-registration in `dbInvalidateExports` for std/ paths (prefix-matched via `db.stdPath`). Once registered, std exports are immutable for the session.~~
    - ~~[x] **G4: Stale Edge Cleanup** — Verified `clearImportsFor` is called before `recordImportsForFile` re-records edges, preventing phantom dependencies from deleted imports.~~
    - ~~[x] **G5: Cancel in Export Registration** — `isCancelled` calls in `dbEnsureExportsRegistered` loop so long transitive dep walks don't block LSP responsiveness. Uses `startVersion` captured before the walk.~~
    - [ ] **G6: Background Cache Priming** — Pre-warm parse/exports/type-check for all project files during idle time (rust-analyzer: `parallel_prime_caches`). *(Medium impact, High effort — needs async infrastructure)*
    - [ ] **G7: Persistent Disk Cache** — Serialize Trans-Am cache to `.metascript-cache` for fast cold start (Standard reference cache). *(Low impact now, High effort)*
    - ~~[x] **G8: no limit on verification records** — the record store keeps every record; its 512-record limit bound a 417-module closure again on every edit ([TRANSAM.md](TRANSAM.md) §6 "Rejected: a limit on the record store").~~
*   **Bugs fixed during implementation** (2026-03-07):
    - `recordDurability` was never called for Low-durability (user) files — frames stayed at High, causing user file queries to skip verification. Fixed: always call `recordDurability`.
    - `tryMarkGreen` HIGH durability skip bypassed `computedAt > entry.computedAt` recomputation check. Fixed: HIGH skip still checks `computedAt`.
    - `isStdPathFor` used substring match (`/std/` anywhere in path). Fixed: prefix match against `db.stdPath` set via `dbSetStdPath()`. Empty stdPath = no files get High durability (safe default).
*   **LSP wiring note**: `server.ms` calls `dbSetStdPath(db, <runtime dir>/std)` when `initialize` arrives, so std files get High durability.

### Phase 6: Live-Coding & HCR Intelligence (Pillar D)
*   **Goal**: expose the contracts in [`HCR.md`](HCR.md); that document owns the architecture.
*   **Tasks**:
    - [ ] **State-layout diagnostics**: compare the current `_GlobalState` manifest against the last accepted HCR build; any change requires restart under the strict Phase-4 contract.
    - [ ] **HCR visibility**: mark lifted globals and calls indirected through a module vtable.
    - [ ] **Safe-point diagnostics**: flag reload points that can leave reloadable frames, threads, timers, or raw callbacks live across publication.

### Phase 7: Advanced IDE Experience (Parity with `typescript-go`)
*   **Goal**: Reach professional ergonomics and refactoring maturity.
*   **Tasks**:
    - ~~[x] **Global Auto-Imports**: `textDocument/completion` offers the exports of the project's sources (collected, not type-checked) and the prelude's, each item carrying only its name, kind and its module as `labelDetails.description`; `completionItem/resolve` adds the type as detail and the import as `additionalTextEdits`, computed against the file as it is then, as typescript-go resolves an auto-import. Documentation of every item also waits for resolve. Measured 2026-11-21 through `msc lsp` on neon's `todoList.ms` (m1m): 960 items in 12-18 ms; resolving the auto-import `TypeKind` answers detail `TypeKind (from std/meta)` and one import edit in 4.6 ms the first time, 0.2-0.3 ms after. Not measured: a `textDocument/codeAction` import fix.~~
    - [ ] **Smart Code Actions (Refactoring)**: "Implement Interface" stubs, "Exhaustiveness Fix" for enums, and "Extract to Variable/Function".
    - [ ] **Semantic Search**: `workspace/symbol` support searching all symbols in the project using the Trans-Am index.

### Phase 8: Hardening & Performance
*   **Goal**: 99.9th percentile reliability.
*   **Measured responsiveness** (`LSP_PERF=1 LSP_PERF_REPS=5 msc run src/test/lsp/run.ms`, budgets in its `BUDGETS`; rtx, load rising 9 to 20, 2026-11-21, compiler tree `d893a0a20fa0`). p50 / p95 ms:
    - small fixture: startup 130 / 196, open 1.2 / 67, edit 1.0 / 2.2, hover 0.09 / 0.29, completion 1.2 / 2.4, queue delay 0.007 / 0.09. All within budget.
    - neon `todoList.ms` (pinned app, 41 project sources, 39 offered for auto-import): startup 129 / 424, open 445 / 1457, edit 75 / 146, hover 0.2 / 0.5, completion 8.7 / 14.7, queue delay 0.01 / 0.09. Startup and open exceed their budgets (250, 1200) only at p95, from scattered spikes while the load rose: their last two repetitions are flat at 117-135 and 393-484.
    - todoList completion before the change below: 44 / 707 (rtx, 2026-11-12). The first completion after open type-checked every auto-import source (225-391 ms; `[LSP-STATS]` recomputed TypeCheck 7 -> 41); every later one cost 35-60 ms in formatting type strings, doc comments and import edits for ~900 items and in resolving the 19 default global imports again for each source. Now the list carries name, kind, sort text and module only and the sources are collected, not checked (TypeCheck 7 -> 9, the edits' own); `completionItem/resolve` type-checks the one exporting module (4.6 ms the first time, 0.2-0.3 ms after). The global imports resolve once, from the prelude, as `dbSetGlobalImports` does.
    - Memory, same run: RSS p50 / p95 214 / 221 MB on the small fixture and 274 / 410 MB on todoList; growth per edit drain p50 38 kB on the small fixture and a flat 3.3 MB on todoList in every repetition. That growth is the replaced-module leak of inbox card `2026-10-25-checker-flow-and-symbol-graphs-own-their-back-edges-so-drc-leaks-every-replaced-module` (arc lsp-drc-own). Before 3b6c6eed041 (a body read of a module the db never parsed depends on its text) a todoList edit cost p50 1193 ms and grew RSS 79 MB per drain; after it 149 ms and 3 MB (quiet window, 2026-11-12).
    - A document with one non-ASCII character: `splitLines` (`src/compiler/lsp/handlers/formatLint.ms`, the format lint of every publish and of formatting) read `s.length` and `s.charAt(i)` per character, each linear on such a string. `src/checker/types.ms` (378 KB, 3 non-ASCII lines) published in 114-120 s per open or edit with a check of 0.3-1 s (installed `98e1d514443`, this Mac at load 28-120; `sample`: 4850 of 4850 samples under `splitLines`), and in 589 ms with `diag=4 ms` on bytes (candidate of tree `c4ad7e39afa`, m1m, 2026-12-06). A loop over a whole document uses the byte APIs (`LANG-PREFERENCE.md` §4); typescript-go 89d5d5b28 computes line starts in one byte pass (`internal/core/core.go` `ComputeECMALineStartsSeq`). Pin: "splitting a source with a non-ASCII character stays linear in its length", 59.6 s for 102 KB on the old splitter against its 4 s limit.
    - A file with many names in scope: every publish builds the identifier completion list ahead of a request (`prebuildCompletionCache`, the `cache=` field of `[LSP-CHANGE]`), and `sgGetCompletionCandidates` (`src/checker/suggest.ms`) counted each candidate's uses by passing over every symbol record of the file, with a sortedness pass before it, once per candidate. On `src/checker/types.ms` that was `cache=223 ms` of a 415-445 ms edit (candidate of tree `23fc2fa0973a`, m1m, load 2.5-6.4, two runs, 2026-12-07); counting the records once gives `cache=3.3 ms` and 198-217 ms per edit (tree `5936f5537e06`, m1m, load 4-6), on `src/compiler/lsp/handlers/completion.ms` `cache=` 12.5 ms and 0.5 ms. The ranking is unchanged. Pin: "listing the names in scope stays linear in the file's symbol uses", `6334 candidates over 78001 symbol records took 49275 ms` on the old count against its 2 s limit. Not measured: `sgSortSuggestions`, an insertion sort over the same list.
    - Unexplained: twice on 2026-11-12 a fresh `msc lsp` took 10 s to answer `initialize`; not reproduced since. The perf runner writes a `*-failed.txt` with the server's `/proc` state when a session fails, for the next sighting.
    - Reference followed: typescript-go 89d5d5b28 lists items without detail or documentation (`internal/ls/completions.go:2440-2461`), computes an auto-import's edit and detail in `ResolveCompletionItem` (`completions.go:5483-5536`), and builds its export index from binder exports (`internal/ls/autoimport/extract.go:137-151`). Kept: an in-scope item still lists its type as detail, because the replay scenarios pin it and formatting 432 of them costs 0.8 ms.
*   **Tasks**:
    - [ ] **Partial Check Recovery**: Ensure a type error in `module_a.ms` does not return `unknown` for symbols in `module_b.ms` using Trans-Am red-green isolation.
    - [ ] **Memory Cap**: Implement a memory-aware LRU for `TransAmDb` to prevent memory ballooning on massive projects. It drops values (trees, contexts, parses) and keeps their verification records ([TRANSAM.md](TRANSAM.md) §6).
    - [ ] **Stale-While-Revalidate**: Return the last known "Green" result from Trans-Am immediately while background re-computation runs.
    - [ ] **Cancellation Depth**: Propagate `isCancelled` into parser/checker/codegen inner loops (currently only at query boundaries). Single-threaded, so acceptable for now. rust-analyzer uses unwinding `salsa::Cancelled` for automatic propagation — not feasible without exception support.
    - [ ] **Transaction Semantics on Cancel**: If `dbEnsureExportsRegistered` is cancelled mid-loop, partial exports remain registered. Next query re-registers missing ones, but a brief window of inconsistency exists. Consider batch-commit pattern if this causes issues.
    - [ ] **Multi-Threaded LSP Server**: The current server is single-threaded with blocking I/O. Eager `dbTypeCheck` on `didOpen` blocks all request processing for 1-3s on cold files. The `select()`-based drain + coalesce mitigates this by batching requests, but true concurrent processing requires: (1) separate stdin reader thread (like nimsuggest's `replStdin` + Channel pattern), (2) request priority queue with preemption (user-initiated > auto-fired), (3) snapshot isolation for concurrent queries (rust-analyzer's `AnalysisHost` pattern), (4) mid-computation cancellation via `doStopCompile`-style voluntary abort (nimsuggest checks `requests.peek() > 0` during compilation). **Blocked by**: MetaScript threading/async primitives in the runtime. When available, this eliminates the ~1s didOpen freeze entirely — stdin reader thread feeds a channel, main thread processes with priority ordering and voluntary yield points in `dbTypeCheck`.

---

## 4. Implementation Priority for the Next Sprint

1. ~~**P0: Bridge dbTypeCheck to the ExportRegistry** so imports actually resolve.~~ DONE
2. ~~**P0: G2+G3+G4+G5** — Stdlib durability, export freeze, stale edge cleanup, cancel in export reg.~~ DONE
3. ~~**P1: G1** — Early cutoff.~~ DONE as change revisions (9b2c5501b6)
4. ~~**P1: Wire `dbSetStdPath` in LSP** — Pass `stdPath` from init config to `dbSetStdPath(db, path)` to activate stdlib durability.~~ DONE (`server.ms` `trackLifecycle`)
5. **P1: Add HCR state-layout manifest diagnostics** to surface the existing restart-required contract before build.
6. ~~**P2: Implement "Auto-Import" completions** to match the TypeScript developer experience.~~ DONE (Phase 7 above)

---

## 5. Technical Comparison

| Feature | typescript-go | Reference | rust-analyzer | MetaScript |
|---------|---------------|------------------|---------------|------------|
| **Core Engine** | V8 + Manual Cache | ModuleGraph + cached artifacts | Salsa (Red-Green) | Trans-Am (Red-Green) |
| **Logic** | Heavy Server | Compiler-as-IDE | Compiler-as-IDE | Thin Adapter + Smart Compiler |
| **Multi-Module** | Full Symbol Index | markDirty + markClientsDirty | DefMap + Durability | ExportRegistry + BFS invalidation |
| **Dirty Propagation** | File watcher | dirty flags + transitive closure | Salsa version vectors | RED marking + getTransitiveDependents |
| **Stdlib Caching** | Bundled .d.ts | Aggressive caching | Durable tier (skip validation) | TaDurability.High + prefix match |
| **Early Cutoff** | N/A | N/A | Output hash backdating | Change revisions; Preprocess/Parse backdate on exact text equality |
| **Request Queue** | Async event loop | Channel + tryRecv | crossbeam channel | `select()` drain + coalesce |
| **Cancellation** | Async/Promise | doStopCompile hook | salsa::Cancelled (unwinding) | Version-based isCancelled (loop boundary) |
| **Circular Deps** | Error | recursiveDep warning | DefMap handles | detectCycle + LSP Warning |
| **Live Coding** | N/A | N/A | N/A | HCR Contract Validation |
| **Stdlib Detection** | Package manifest | Package-ID based | SourceRoot kind | Path prefix (`db.stdPath`) |

## 6. Reference: Standard Implementation/rust-analyzer Audit (2026-03-07)

### Standard Key Patterns
- **markDirty + markClientsDirty**: Sets dirty flag on module, clears suggested symbols/errors, cascades via transitive closure of dependencies.
- **Artifact caching**: Serialized AST/metadata. Stdlib aggressively cached, never re-checked unless manifest changes.
- **Circular imports**: Detected via importStack. Self-import is an error; circular import is allowed.
- **Cancellation**: Cancellation hooks exist but are not always implemented for all IDE commands.
- **IDE commands**: Enum covering suggestions, definitions, usage tracking, highlighting, outlining, inlay hints, etc.
- **belongsToStdlib**: Uses package-ID comparison or path matching for robust stdlib detection.

### rust-analyzer Key Patterns
- **Salsa red-green**: Query dependencies tracked automatically. On re-request, validate each dependency's revision. GREEN = return cached. RED = recompute.
- **Early cutoff (backdating)**: If re-executed query produces same output hash, it's "backdated" — blocks cascading to all transitive dependents. Comment-only edits: parse re-runs, AST unchanged, type-check stays cached. **G1 was completed through change revisions, as recorded above; this is prior-art context, not a new pending task.**
- **3-tier durability**: Volatile (open files), Normal (project code), Durable (external crates/sysroot). Version vector `[volatile, normal, durable]` — editing user file only bumps volatile counter, skips all durable query verification.
- **DefMap**: Per-module name resolution (`hir_def/nameres`). Incrementally rebuilt. Import changes invalidate dependents; no-change early-cuts.
- **Cancellation**: `salsa::Cancelled` propagated via `check_canceled()` in long loops. Partial results discarded; next request starts fresh. Uses unwinding (Rust panics) for automatic propagation — not feasible in MetaScript without exception support. Our loop-boundary `isCancelled` is acceptable for single-threaded operation.
- **PrimeCaches**: Background thread pre-warm parse/DefMap/inference for all open/recent files during idle. Parallel execution. **This is our G6.**
- **No disk cache**: Intentionally skipped — forces optimization of initial analysis speed.
- **Snapshot isolation**: `apply_change()` on `AnalysisHost` cancels all in-flight `Analysis` queries. Each snapshot is a clone. Not needed for single-threaded MetaScript, but relevant if we add async LSP.
