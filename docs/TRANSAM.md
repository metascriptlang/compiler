# Trans-Am: Incremental Computation Engine

Timing records below without an explicit source tree have **tree not recorded**. They
preserve historical observations, not current latency guarantees; no benchmark was rerun for
this documentation repair.

Incremental query engine of the MetaScript compiler, in `src/compiler/transam/`. Inspired by Salsa / rust-analyzer. Two callers: the LSP (`src/compiler/lsp/`), which keeps one db across edits, and `checkModuleGraph` (`src/checker/orchestrator.ms`), the graph check every `build`, `check`, `test` and `run` goes through, which binds a fresh db to the module graph the loader built (§5, "Bound to a loaded graph").

Rules for editing the module: [`src/compiler/transam/CLAUDE.md`](../src/compiler/transam/CLAUDE.md). The code is the source of truth for types and signatures; this file holds the design and the reasons.

## 1. What it is

Trans-Am is a **demand-driven incremental computation framework**: it caches compilation results (preprocessed source, parse trees, type-check contexts, transformed and analyzed trees) and recomputes only what a change can reach.

- **LSP latency** — re-parsing and re-checking a project on every keystroke is too slow; a per-file edit costs O(changed) instead of O(project).
- **Correctness** — the red-green algorithm keeps every served result consistent with the current file contents.

**Core insight** (the Salsa early cutoff): validity follows change revisions, not hashes. Every input file and every cache entry records `changedAt`, the revision at which its content last differed, and every entry records `verifiedAt`, the revision it was last known current. An entry stays valid while each dependency is current and none changed after the entry's `verifiedAt`. Equal content is established by comparing the content, never an equal hash: `setFileText` compares the two source strings and moves `changedAt` only on a real difference, `Preprocess` compares its new output with the cached output and keeps its old `changedAt` when they match, and `Parse`, a pure function of that text, takes its `changedAt` from `Preprocess`. A parse changes with its text because positions and comments reach diagnostics, `#line` and hover. A recomputed check keeps its old `changedAt` when its **interface** (`digest.ms`: exported declarations with routine bodies masked, checked types, error count) equals the previous one exactly (`outputs.ms`); otherwise it is changed at the current revision. The interface writes in full, once, every declaration of another module it names and every immutable value an initializer it holds names, whichever module holds that value, so an importer that reads a type or a folded constant through a module needs no edge of its own to the module that declares it, as a Go package's export data carries the declarations its API reaches. An importer is rechecked when a dependency's interface moves, a module above it only when the importer's own interface moved too, and none for a comment or body edit. Pins: IC cases `chainCutoff`, `chainTypeOrigins` (rechecked `a.ms b.ms` where the chained rule rechecked `main.ms` too), `chainConstFold`, `chainConstPlain`, `chainConstCall`, `chainDefaultArg`, `privateConstFold` (a private constant edit reached no importer's fold before 2026-11-08), all under verify, green on rtx 2026-11-08. Measured on rtx 2026-11-08 with `src/test/ic/sweep.ms` (a body edit, an export addition and their reverts per module, under verify) on Pulse's 23 modules: the 80 incremental watch builds rechecked 258 modules under the chained rule and 183 under this one, every build equal to a cold build in both. An interleaved A/B over 6 modules (17 incremental builds per run, two rounds) put all interface digests at 84-85 ms per run before and 136-225 ms after, and build wall at 60.7/61.6 s before and 60.3/78.5 s after: the second round's 17 s is host noise, not the digest's 0.2 s. Build wall does not move, because checking two or three modules is a small share of a watch build; the gain is in check-bound sessions. A module that reads another's bodies (generic instantiation, template, macro, borrow and effect summaries, inlined iterators) records an `Impl` dependency on it through the body-read sink (`src/checker/bodyReads.ms`), and is rechecked when that module's implementation changes. `Lower`, `Transform` and `Analyze` also depend on the module's own text. The pins are in `src/compiler/transam/cutoff.ms`. That is the reference's rule for a kept graph (nimsuggest `markDirtyIfNeeded` → `markDirty` + `markClientsDirty`, `modulegraphs.nim`), narrowed to what an importer reads. Before the change-revision model every decision rested on a 32-bit DJB2 string hash or a fold of such hashes, so two different texts with the same hash (`Az` and `BY`) were taken for equal and renaming an export kept the old checked symbols.

## 2. Architecture

```
                    +-------------------------------------------------+
                    |                   TransAmDb                      |
                    |                                                 |
  LSP / loader ---->|  +----------+    +-----------+                  |
  dbSetFileText()   |  |  File    |--->| Red-Green |                  |
  dbParse()         |  |  Input   |    |  Engine   |                  |
  dbTypeCheck() ... |  +----------+    +-----+-----+                  |
                    |       |                |                        |
                    |       v                v                        |
                    |  +----------+    +----------+    +----------+   |
                    |  |  File    |    |  Cache   |    |  Module  |   |
                    |  |  Changes |    |  Store   |    |  Deps    |   |
                    |  +----------+    +----------+    +----------+   |
                    +-------------------------------------------------+

  Query DAG:
  +----------+    +------------+    +---------+    +-----------+    +-----------+
  | FileText |--->| Preprocess |--->|  Parse  |--->| TypeCheck |--->| Transform |
  | (input)  |    |  (cached)  |    | (cached)|    |  (cached) |    |  Analyze  |
  +----------+    +------------+    +---------+    +-----------+    +-----------+
                        |                |               |
                        +---- dependencies recorded by frame ----+
```

`TransAmDb` (`index.ms`) is a thin facade over one store per concern: revision, file input, dependency stack, cache, module dep graph, cancel context, plus the checker's `ExportRegistry`, the resolver config, the prelude context and a preprocess cache.

`Node` and `CheckerContext` values are not held in the Trans-Am cache. Each db keeps them in its own maps (`TransAmDb` `trees`, `contexts`), keyed by `fileId` plus a per-query offset (`index.ms`, the `*Key` helpers). They are per db because file ids are per db: while they lived in process-wide caches, a db built inside another (the LSP prelude db) overwrote the outer db's entries for the same id. The Trans-Am cache holds the verification record: state, revisions (`computedAt`, `verifiedAt`, `changedAt`), dependencies, durability.

## 3. Red-Green

Three states per cached query (`TaQueryState`, `revision.ms`):

| State | Meaning | Action |
|-------|---------|--------|
| GREEN | Verified current this revision | Serve the cached value |
| RED | Potentially stale | Verify or recompute |
| YELLOW | Being verified right now | Cycle detected: verification answers false |

`tryMarkGreen` (`redGreen.ms`) decides whether a cached entry can be served:

1. Verified at the current revision already: answer from its state.
2. YELLOW: a cycle, answer false. Otherwise mark YELLOW and walk the recorded dependencies.
3. A `FileText` dependency is current when the file's `changedAt` is not after the entry's `verifiedAt`.
4. A dependency of HIGH durability is not walked while no HIGH input has changed since this entry was last verified (`getLastChange`, `fileInput.ms`); then it invalidates only when its `changedAt` is after the entry's `verifiedAt`. A write at durability D moves the change marker of every durability up to D, and changing a file's durability counts as a write at its old durability. When a HIGH input changed after the entry's last verification, the dependency is walked like any other.
5. Any other dependency is verified recursively. A `Preprocess` or `Parse` dependency that fails is executed again (`refreshInput`, `index.ms`) before the comparison, as Salsa's deep verify does; `TypeCheck` and `Impl` dependencies are rechecked by `recheckImports` before the second verification. Then the early cutoff applies: a `changedAt` after this entry's `verifiedAt` means RED; a dependency recomputed to the same output kept its old `changedAt`, so this entry stays GREEN.
6. Every dependency held: stamp `verifiedAt`, refresh the entry's durability from its inputs, mark GREEN.

A dependency records only its key; the revisions on both sides decide. A header edit that leaves the header's module text equal rechecks none of its importers, and a signature edit rechecks the importer and the module above it once each (pinned in `index.ms` tests).

A query function in `index.ms` (`dbPreprocess`, `dbParse`, `dbTypeCheck`, `dbTransform`, `dbAnalyze`) follows one shape: `tryMarkGreen` and serve from the value cache, else `pushFrame`, compute while sub-queries record themselves into the frame (`recordDependency`, `recordDurability`), then `executeQueryWith` stores the entry with the frame's dependencies, its minimum durability and the revision its output changed at.

Dependency tracking is frame-based on purpose: a sub-query records itself into whatever frame is active, so a query cannot forget a dependency.

A frame starts at HIGH durability and only `recordDurability` lowers it. A query records its own file's durability (`dbParse`, `dbTypeCheck`, `dbLower`); before 2026-09-25 `dbTypeCheck` did not, so every check of a user file claimed HIGH and a dependent verified before that check was recomputed skipped it.

## 4. Query kinds

`TaQueryKind` (`revision.ms`). A query key is `{ queryKind, fileId }`; `fileId` is the sequential id the file input store assigns to a path.

| Kind | Role | Computed by |
|------|------|-------------|
| `FileText` | input: raw source, set by the caller | `dbSetFileText` |
| `Preprocess` | raw text to module source: a `.h` file becomes its translated module (`headerModuleSource`); in a graph-bound db, the graph module's `source` | `dbPreprocess` |
| `Parse` | source to AST | `dbParse` |
| `TypeCheck` | AST to `CheckerContext` | `dbTypeCheck` |
| `Transform` | typed AST to transformed AST | `dbTransform` |
| `Analyze` | transformed AST to DRC-injected AST | `dbAnalyze` |
| `Lower` | checked AST to the build's native lowering (the A2 chain), cached by a kept build session; depends on the module's check only, the build compares the inputs that come from other modules ([`HCR.md`](HCR.md) "Watch builds") | `dbLower` |
| `FileHash`, `ModuleDeps` | declared, not executed as queries by the hub | — |

Import edges are recorded into the module dep graph while a module's exports are registered (`dbRecordDepImports`), not through a `ModuleDeps` query. `dbResolveImport` is a plain function, never cached.

## 5. How queries reach the compiler

| Query | Module | Function called |
|-------|--------|-----------------|
| `Parse` | `src/parser/statements/validation.ms` | `parseSourceLenient` (`parseSource` on the transform / analyze path) |
| export collection | `src/checker/collectPass.ms`, `src/checker/resolvePass.ms` | `collectTopLevelLocal`, `resolveDeclarations` |
| `TypeCheck` | `src/checker/checkPass.ms` | `checkProgramWithRegistryCancellable` |
| `Transform` | `src/transform/index.ms` | `transformProgram` |
| `Analyze` | `src/analyzer/index.ms` | `analyzeProgram` |

`ModuleGraph` (`src/module/graph.ms`) describes static structure. Trans-Am's `moduleDeps.ms` holds the importer edges used for invalidation.

`dbSetFileText(path, source)`:

1. `setFileText` compares the two texts; identical content returns false and nothing else happens. A difference records the file's `changedAt` and moves the durability change markers at the revision of the write, the next revision.
2. The revision increments.
3. A path under the configured std root gets HIGH durability.
4. The file's `ExportRegistry` entry is set aside (`TaExportStore.previous`, so the next collection adopts its Symbols) and its `registeredAt` reset; std paths keep their entry. Its importers' entries stay.
5. The next query call verifies lazily through `tryMarkGreen`. The export walk (`dbEnsureExportsRegistered`) collects the file again, and an importer's entry only when `exportsStale` says so: a module of its import closure changed its declared surface after the importer was collected, or a module whose body or inferred type the importer's Symbols consumed changed its implementation (`implStamp`: the tree without comments and positions). Both are described below the measurements of the bind.

A type check of a module whose dependency declares a macro runs a full check of that dependency first; `checkInProgress` guards that pre-check against cycles.

Any other import is bound when a check first reads it, not before its importer. The readers are the two registry reads of `src/checker/instantiate.ms` (`lookupModuleCtx`, `lookupModuleProgram`; every reader is counted in `src/checker/bodyReads.ms` `SITES`), which ask the hub for the module's current unit once per check and revision (`boundOnReadAt`, `absentProbes.ms`); the hub's own question of who holds a module (`checkedElsewhere`) reads the registry without binding (`registeredModuleCtx`). An import whose exports are only named, a function with a declared return type, is collected and never bound. A read binds only a module in the import closure of a check in progress (`importedByACheck`): in a batch check a registry read reaches the entry while a module the entry imports is still in check (a stderr trace of each read that binds, 2026-12-10; which reader was not traced), and binding the entry then, before its own turn in the graph's load order, lost the provider's header for a body copied into the entry and the metadata a macro of the provider set (`src/test/c/copiedBodyHeader.ms`, `src/test/handoff/decoratorMetadataChain.ms`, red on rtx in the first gate of this rule, q1209235922-rtx); before the bind at read such a read answered null.

A late bind is safe only because an adopted Symbol keeps its type parameter objects (`takeSymbol`, `src/checker/collectPass.ms`; `defineTypeParams`, `src/checker/resolvePass.ms`): a bind initialises again the Symbols the registered exports already handed out, a caller's bindings are matched by the identity of the parameter objects (`boundSlot`, `routineBindings`), and without the retention a module bound after a reader held one of its generics failed that reader with `in instantiation of 'apply<string>': cannot instantiate: 'T'`. Probes of 2026-12-08 on m1m with the lazy bind and no retention failed three shapes: the corpus program `genericInstantiatedAcrossAnImportCycleBeforeItsModuleIsChecked`, a generic re-exported by a third module of the cycle, and a generic class method of an indirect import with no cycle; with the retention none failed (corpus programs `genericReexportedAcrossAnImportCycleBeforeItsModuleIsChecked`, `genericClassMethodOfAnIndirectImportBeforeItsModuleIsChecked`; pins in `adopt.ms`, "a generic function and a generic class keep their type parameter objects across a re-collection"). The parameters are kept only while the declaration lists the same names in the same order; a changed list gets new objects.

An import a db only binds, outside a loaded graph (`db.bound`), is reused while its import closure lists the same files in the same order, its own text and `Parse` are as at bind, and each other module in the closure has the implementation stamp and `TypeCheck` `changedAt` it had at bind. A bound-only module has no `TypeCheck` entry, so an entry absent at bind must still be absent. A comment or a position moves no implementation stamp, so such an edit of an import keeps every importer's unit and registered exports; any other edit moves the stamp of its module and of everything that imports it.

A first implementation stamp digests nothing. Its value is the file's revision whatever the tree (`recordImpl`, `exportStore.ms`), and only an ask that finds the file written since compares trees, so the first ask keeps the preprocessed source the stamp stands for and that comparison digests a parse of it (`implStamp`, `recordImplSource`); a check hands the digest of the tree it checked, so the open file's edits parse no old text. The cost moves to one parse of the old text on the first write of a module never checked. Both references stamp a file by its source when they load it and derive more only on a change: typescript-go hashes each file's text at program creation and takes a changed file's declaration signature only on an edit (`internal/execute/incremental/programtosnapshot.go`, `affectedfileshandler.go` `updateShapeSignature`, 89d5d5b28); nimsuggest hashes the source bytes when it processes a module and again on a request (`compiler/passes.nim`, `nimsuggest.nim` `markDirtyIfNeeded`, afe528410). Before, the open file's bind digested the tree of every module of its closure. Pin: "a check digests the tree of no module it imports, only its own" (`index.ms`, red on the base source: the check digested its 2 imports' trees too). Measured with `msc lsp` on m1m, base and candidate built in one job, two runs, load 12-15 (tree 85685a2622b3 plus this rule): open of `src/analyzer/index.ms` 1210/1210 → 962/980 ms (`implStamp` 199 → 2 of ~1070 busy samples), of `completion.ms` 1379/1354 → 1065/1056 ms; every edit step equal within 10 ms (analyzer comment, private constant, type error and revert 76-88 ms in both, export added and revert 218-234 ms; `completion.ms` 99-112 ms in both at that load), binds, collections and diagnostics equal at every step.

A bound unit's stamp is the implementation and not the export surface because a Symbol caches a type inferred from a body (`export function g() { return 1; }`, `export const gv = g();`) and only a new bind or collection redoes it: a surface compared by resolved export types let an importer keep `gv: int32` after `g` began returning a string (pinned in `index.ms`, "an exported body edit that changes an inferred type reaches the importers a bind reused"). A registered entry records what its Symbols consumed instead (below).

Measured on rtx, `src/compiler/lsp/handlers/completion.ms` (385 modules), `msc build --danger --lto=off` probe, 15 rounds of a comment-only edit of `src/utils/path.ms` followed by a recheck of the entry, host shared with other jobs: two runs each, before p50 3073 and 3209 ms, p95 11715 and 11483 ms, 240 binds and 239 collections per round; after p50 101 and 102 ms, p95 111 and 113 ms, 2 binds (the entry and `path.ms`) and 1 collection per round; entry errors 0 before and after.

An implementation edit of a module inside an import cycle therefore collects every module of the cycle again, and bound each of them too while every import was bound before its importer. Measured then with `msc lsp` on `src/analyzer/index.ms`, in a cycle of 148 modules (candidate of tree `23fc2fa0973a`, m1m, 2026-12-07, two runs): 48 ms for a comment edit (1 bind), 395-445 ms for an edit that adds or removes a declaration (148 binds, 148 collections), 290-300 ms for the first edit after open (148 binds, 1 collection). The first edit binds the cycle once more because its units were bound while the entry had no `TypeCheck` record and an entry absent at bind must still be absent; a probe of `a -> b -> c -> a` with a leaf binds 3 modules on the first comment edit and 1 on the second, and 1 on both without the back edge. A sampled profile of 20 such declaration edits (`sample`, 6536 samples, load 10-12, each sample given to its nearest named caller): the edited file's own check 2.6%; `cloneNodeForCheck` 21.1%, `collectTopLevel` 16.8%, `resolveDeclarations` 9.1% and the rest of `dbBindModule` 6.2%, over two passes per module, one for its registered exports and one for its bound unit; freeing the replaced contexts (`registerModuleCtx`) 9.2%; and walks repeated for each bound module: `dbRecordDepImports` 11.2%, `bindInputs` 10.7% (the closure walked to compare and again to store), `importClosureChangedAt` 2.2%. Resolving a module's imports once per check (below) took the declaration edit to 361-437 ms and the first edit to 250-255 ms (tree `b68497c8cbfc`, m1m, load 4-7, two runs).

Binding at the read drops the second pass for every module the check does not read. Measured with `msc lsp` on rtx (candidate of tree `ca095589e64d`, 2026-12-09, the eager bind put back in `checkMacroDeps` for the control, both built and run in one call, load 9-12, one run, a stderr trace of binds and collections in both):

| `src/analyzer/index.ms` | bound before its importer | bound at the read |
|---|---|---|
| open | 3902 ms, 343 binds, 927 collections | 3194 ms, 4 binds, 907 collections |
| first comment edit | 310 ms, 148 binds, 1 collection | 90 ms, 2 binds, 20 collections |
| later comment edit | 37-49 ms, 1 bind, 1 collection | 35-36 ms, 1 bind, 1 collection |
| add a private const, a type error, revert | 452-599 ms, 148 binds, 148 collections | 233-270 ms, 2 binds, 148 collections |

`src/compiler/lsp/handlers/completion.ms`, outside the cycle: open 3337 ms with 417 binds against 2680 ms with 9; edits 53-77 ms either way. The same A/B on m1m (tree of `588ec9de975f`, load 4-10, one run, 2026-12-08): a declaration edit 375-420 ms against 183-196 ms, the first edit 260 against 75 ms, the open 2.6 against 2.2 s. Diagnostics equal in every step.

What an implementation edit inside a cycle still pays is the collection: with one bind per read module, 61% of the edit is the clone, collection and resolution of the 148 modules whose text did not change (`collectTopLevel` 26.1%, `cloneNodeForCheck` 24.7%, `resolveDeclarations` 10.5% of 5941 samples, lazy probe on m1m, 2026-12-08) and the edited file's own check 7.4%. That is what the rule below removes. typescript-go 89d5d5b28 keeps a file's bind across an edit of another file (`internal/binder/binder.go` `BindSourceFile`, `BindOnce`), starts a new checker for the edited program (`internal/compiler/program.go` `ReuseProgram`, `initCheckerPool`) and computes a module's exports and a symbol's type when first asked, in the checker's own tables (`internal/checker/checker.go` `getExportsOfModule`, `getTypeOfSymbol`, `getDeclaredTypeOfTypeParameter`), so it has no second generation of a symbol to keep stable.

A module's implementation stamp is the revision its file was last written at while its tree differs from the one stamped before, not the revision of the question that noticed it. A cold walk that loaded files one by one, before the closure was loaded first (below), raised the revision on every load, so a stamp taken at the moment of asking placed a never-stamped import after the collection of a module that had already read it, and the walk collected that module again. Measured on rtx, same probe as above, cold first check of `completion.ms` (385 modules), three runs each, host shared with other jobs: before p50 4764 ms (4764, 3700, 4777), 701 collections for 400 distinct modules; after p50 3553 ms (4451, 3381, 3553), 475 collections (75 repeats). The repeats are modules of an import cycle collected before a file of their import closure was written: `exportsStale` then finds that file's stamp after their collection and the next walk collects them again. Traced on `src/analyzer/index.ms` (the rtx run below): 19 modules, `src/checker/getterReceiver.ms` collected at revision 189 with a stamp of 197 in the closure of its import `effects.ms`, `paramProperty.ms` likewise at 195, and 17 collected at revisions 240 to 346 under a stamp of 462, the last write of the open. Bound before their importer they were collected again inside the open (927 collections); bound at the read, at the first edit (907, then 20). Keystroke and leaf-edit rounds unchanged: p50 46-55 ms before, 45-52 ms after for the entry edit, 45-50 ms and 45-69 ms for the leaf edit. That cold check bound every import (386 binds, 0.26-0.37 s) on two tree clones per module (export collection 0.76-1.05 s, bind 0.7-0.8 s), because `checkMacroDeps` bound each import a registry lookup (`lookupModuleCtx`) might read; a counting probe saw 4 distinct module contexts read by such lookups during that check, and the bind now happens at those reads (below).

A walk reads every file of its import closure and records its import edges before it collects any module (`loadImportClosure`), as typescript-go parses every program file before a checker exists (`internal/compiler/fileloader.go` `processAllProgramFiles`, 89d5d5b28) and as a db bound to a loaded graph holds every file before its first check. A cold open therefore collects at one revision, the kept import resolutions and the revision-keyed closure stamps hold for the whole walk, and no collection goes stale because a later file was loaded. A module collected while an import of it has no registered entry binds that import's names to placeholders (`collectImport`, `src/checker/collectPass.ms`): one collected at an import cycle's back edge, while its own imports are still being walked, or one importing a module still being walked (`bindsPlaceholders`). The walk collects it again once those imports are registered, in the frame that walked it or at the end of the outermost walk, adopting its Symbols, so a module that imported them reads the real types; a held entry with placeholders is collected again like a stale one. Before, such a module was collected again only when a file of its closure happened to be loaded after it and kept its placeholders otherwise: a cold check of `e -> a`, `a -> b -> c -> a`, `a -> d`, with `a` exporting `ab: B` and `ad: D`, reported nothing for `const s: string = ab.w` (pins "a cold check of an import cycle with a leaf collects each module once and the module collected at the back edge once more" and its re-export variant). Neither reference collects twice: typescript-go resolves an import alias at first use (`internal/checker/checker.go` `resolveAlias`), Nim lets a recursive import see the interface filled so far (`compiler/pipelines.nim`); the second collection is the existing `exportsStale` path with its trigger narrowed to the cause.

Measured with `msc lsp` (open, then one edit appending a private `const`), candidate builds of tree `20074752aa2b` before and with this change, rtx, 2026-12-11, two runs each, host load 15-32 during both, so the times are noisy:

| | before | after |
|---|---|---|
| open `src/analyzer/index.ms` | 2503, 2343 ms; 938 collections | 1789, 3370 ms; 516 collections |
| then a declaration edit | 236, 393 ms; 150 collections | 339, 254 ms; 148 collections |
| open `src/compiler/lsp/handlers/completion.ms` | 2645, 2609 ms; 946 collections | 4862, 1737 ms; 601 collections |
| then a declaration edit | 60, 62 ms; 2 collections | 285, 61 ms; 2 collections |

Diagnostics equal in every step (13 and 1, same text). The open of `analyzer/index.ms` parses 493 files and collects 516 times; the declaration edit still collects the 148 modules of its import cycle (not changed here).

A registered entry is collected again only when it needs it, by the core reference's interface and implementation cookies with consumed-body edges (Nim `doc/ic.md` "iface cookie", `recordIcImplDep`, `afe528410`) and typescript-go's signature rule, which writes an inferred type into the signature and applies per file inside an import cycle (`internal/execute/incremental/affectedfileshandler.go` `computeDtsSignature`, `89d5d5b28`). An entry of module M collected at time c is collected again when:

1. M's own text changed: it is retired at the write.
2. A module of M's import closure has a surface stamp after c. A surface is the exact text `surfaceDigest` (`digest.ms`) writes right after a collection: each export's kind, flags, type parameters, resolved declared types and declaration surface, a foreign type by its key. No fill is held then, so no inferred type is in it. The stamp moves only when the text differs from the module's previous one; a module's first surface takes the stamp of its write, a collection that binds placeholders writes none (it is collected again), and a written module not collected yet stands at its write. There is no cutoff past a changed surface: every entry whose closure holds it is collected.
3. A module M consumed, directly or through what that module consumed, has an implementation stamp after c. M consumes a module when a read of its body, or of a type inferred from one (a routine's return, a module binding, a class field), is made while M is the owner on top of the stack in `src/checker/bodyReads.ms`: the hub pushes M for M's collection, bind and check, and each fill pushes the filled Symbol's module (`demandReturnType`, `demandBindingType`, `demandFieldType`). The read already typed is recorded too: a rule fed only by body checks kept `kq: int32 = qv` silent after `g` began returning a string, where `q` reads `gv`, which `mid` inferred from `g` (pin "a type inferred from a body and read already typed by another module's binding reaches that binding's reader when the body changes", red with the read-site record removed). A collection or bind of M forgets what M consumed and keeps the latest change it reached (`consumedFloor`), for the modules that consumed M's old fills.

A walk that meets a written module with no entry yet (the checked module, collected at a cycle's back edge) decides the modules waiting on it after the walk, and the walked modules are decided again until a pass collects none, because a surface can move after a module was decided. Stamps and collections take a number from one counter, so "after the collection" is exact within a revision. A stale held entry is collected as soon as it is retired: a module on the walk stack is decided twice, inside its own subtree and by its parent, and the first decision may keep it while the second finds it stale (pin "a module of a cycle kept inside its own walk before the edited module moved its surface is collected again and keeps its exports"; before, its entry was lost and the checked module read `Module './x' has no export 'xv'`).

Measured with `msc lsp` (open, three comment edits, a private `const`, a type error, revert, an exported function added, revert), candidates of tree `5bba0f83f337` before and with this rule, built and run in two calls on m1m (`--ab`), 2026-12-11, load 3-9 after and 10-18 before, two runs each, `zprobe` driver of the lane, collections per step:

| `src/analyzer/index.ms` | before | after |
|---|---|---|
| open | 1281-1312 ms, 516 | 1300-1323 ms, 516 |
| comment edit | 65-72 ms, 1 | 80-87 ms, 1 |
| private `const`, type error, revert | 199-221 ms, 148 | 83-110 ms, 1 |
| export added, revert | 210-219 ms, 148 | 223-254 ms, 148 |

`src/compiler/lsp/handlers/completion.ms`, outside the cycle: every edit 91-148 ms before and 88-139 ms after, 1-2 collections either way. Diagnostics equal in every step (13, 14 with the type error; 1 and 2). `msc check src/index.ms` prints the same 2987 lines with either candidate (13-15 s). Pins: "a private declaration edit in an import cycle collects the edited module, an export added collects the cycle" (`+1, +3`; `+3, +3` before).

The comment edit was 15 ms slower under this rule. A sampled loop of comment edits of `analyzer/index.ms` (m1m, both candidates built in one job, load 7-15) put 9.2 ms of each edit in the closure stamps before and 19.8 ms after; the recorder of consumed reads took under one sample of 6094. Each closure surface was a walk of the module's whole import closure, quadratic in the ~500 modules of that walk, and the memo is emptied twice per edit (at the write and at the checked module's collection) where the implementation stamps were computed once per revision. A module's closure surface is now filled from its direct imports' surfaces, an import cycle as one group sharing one (strongly connected components, as the core reference groups a cycle and chains a module's interface cookie from its direct dependencies' cookies), so a fill reads each module once; the memo is emptied whenever a written module gains or loses an entry or a surface, so every value equals a fresh walk of the closure at the time it is read. Pin: "a comment edit of a module in an import cycle reads each module's surface once per surface stamp change to decide the cycle" (8 surface reads per edit; 28 on the previous source). Measured with `msc lsp`, candidates of tree `5bba0f83f337` (before this rule), `7b15d0ba4bc7` (with it) and the grouped fill, built and run in one job on m1m, 2026-12-11, load 4-11, two runs each:

| `src/analyzer/index.ms` | before the rule | the rule | the rule, grouped fill |
|---|---|---|---|
| open | 1263-1264 ms, 516 | 1324-1332 ms, 516 | 1304-1312 ms, 516 |
| comment edit | 68-77 ms, 1 | 85-93 ms, 1 | 53-67 ms, 1 |
| private `const`, type error, revert | 202-225 ms, 148 | 87-92 ms, 1 | 57-68 ms, 1 |
| export added, revert | 206-223 ms, 148 | 224-244 ms, 148 | 201-212 ms, 148 |

`completion.ms`: every edit 90-102 ms, 95-146 ms and 73-85 ms, 1-2 collections in each. Collections, binds and diagnostics equal between the last two columns at every step, diagnostics equal in all three; `msc check src/index.ms` prints the same 2987 lines. A sampled comment-edit loop with the grouped fill: p50 38 ms against 68 ms, closure stamps 1.2 ms of an edit.

An import resolves by resolver priority every time (`dbResolveImport`), whichever candidate the db already holds. A candidate path with no file is an input of its own (`getInputId`, absent until a write): the check that resolved an import, and the `Preprocess` that probed a header's companion `.c`, depend on each such path, so creating a file at a higher-priority path changes what they read. An empty file is a file. A module's imports, once resolved into its edges, stay resolved across revisions while its `Parse` has not changed and no path the db already named has gained or lost a file since (`importsStillResolved`; `presenceChangedAt`, `fileInput.ms`). A resolution names every path it probes, the identity a candidate canonicalizes to included, so a path's first file (each file an open loads from disk) moves no presence, and a resolution that loaded files is stamped at the revision it ended at. Before this, an open of `src/compiler/lsp/handlers/completion.ms` left 187 modules unstamped and its first edit resolved them again: on d87, 2026-12-18, three rounds each, that edit took 108-136 ms against 79-94 ms for the next three, and 80-85 ms against 84-101 ms after (pins "an open that loads its imports from disk leaves the next edit resolving the imports of the edited module only", "a path no resolution probed gaining its first file resolves the imports of the edited module only"); a new resolver config forgets every resolution, and clearing a module's edges forgets its own. A candidate a resolution tried and found no file at is an input of its own (`dbEnsureFileLoaded` registers it), so the LSP's event for a file created there loads it (`isProbedAbsent`), and that path gaining its file resolves every module again. A path that loses its file, by the LSP's event for a deleted file or by closing an unsaved document no file backs, is written absent (`dbSetFileAbsent`), not empty, as typescript-go deletes the disk entry (`internal/project/snapshotfs.go` `markDirtyFiles`, `reloadEntryIfContentChanged`, 89d5d5b28), so every module resolves again and an import that preferred it takes its next candidate; the open documents are resolved and published again, as on a creation. Before, the path kept an empty text: `use.ms` importing `./a` reported `Module './a' has no export 'v'` after `a.ms` was deleted where a fresh server read `a/index.ms`, and with `a.ms` already empty nothing was republished at all (m1m, 2026-12-12, base `32d0ff50f628` and the fix in one job: warm equal to fresh in both variants; replay pins "closing an unsaved (empty) module an import prefers gives the import to the module on disk after it", lifecycle pins "a deleted (empty) module an import prefers gives the import to its next candidate, and created again takes it back"). Every bind of a check starts the export walk again, and each walk resolved the imports of the modules it reached, 11 resolutions for a cycle of 3 modules and a leaf; once per check and revision, 4; kept across revisions, an edit of one module resolves 1 (pins "a check after an edit resolves the imports of the edited module only, once whatever the number of binds that walk to it", red on the previous source with 4, and "a path gaining or losing its file resolves the imports of every module of the walk again"). typescript-go keeps every file's resolved modules while the changed file's imports are equal (`internal/compiler/program.go` `ReuseProgram`, `canReplaceFileInProgram`, 89d5d5b28), and Nim processes again only a dirty module (`compiler/pipelines.nim` `compilePipelineModule`, afe528410). The cost is theirs too: a file created on disk that reaches the db by no write and no watched-file event is found when a module importing it is edited, not at the next walk. `dbResolveImport` outside a walk remembers nothing, so it finds a file created since. Before, a memo held only inside one check at one revision, and every edit resolved the imports of every module of the closure again, a `realpath` per candidate the db did not hold: 12-14 ms of a sampled 41-46 ms comment edit of `completion.ms` (605 modules), 10-11 ms of 25-28 ms for `analyzer/index.ms` (520). The same edits also asked the input stream before each top-level statement of the check (`stopForInput`), and a zero-timeout `poll()` of a pipe cost 8-11 us on m1m and 240-650 us on the workspace Mac at load 40-55, 150 times per check of `completion.ms`; `stdinHasData` (`std/io`) asks `select()` instead, 0.3-0.4 us, the same answer for data, end of input and a bad descriptor. Measured with `msc lsp`, base `ae0981b5b77d` and the candidate built and run in one job on m1m, 2026-12-11, load 9-20, two runs, every step's binds, collections and diagnostics equal (`zprobe` lane driver):

| | base | candidate |
|---|---|---|
| `completion.ms` open | 1092-1093 ms | 1090-1100 ms |
| `completion.ms` first edit after open | 101-103 ms | 101 ms |
| `completion.ms` later edits (comment, private `const`, type error, revert, export added, revert) | 100-108 ms | 81-93 ms |
| `analyzer/index.ms` comment, private `const`, type error, revert | 77-91 ms | 57-71 ms (first edit 86-91) |
| `analyzer/index.ms` export added, revert | 214-246 ms | 216-228 ms |

A sampled loop of comment edits: `completion.ms` p50 68 → 42 ms, import resolution 1842 → 187 samples and the poll 734 → under 1 % of ~6000; `analyzer/index.ms` p50 39 → 21 ms.

A changed `globalImports` list takes a revision, drops the bound units and the registered exports of every non-std module, and forgets their checks, because the layer they were checked under is gone.

A cancelled check returns its partial context to `dbTypeCheck`'s caller but caches nothing, and `dbTransform`, `dbAnalyze` and `dbLower` return null for it instead of lowering it; the two tree queries parse the `Preprocess` output the check read. Recording a dependency or storing a query with no matching frame is an internal error.

A check that is cancelled or throws stores nothing: its frames are popped, its in-progress mark, `_checkingDb` and the body-read sink are restored, its bound unit is discarded and the checks of its transitive readers are dropped, because they may hold that unit's Symbols. A throw then propagates; the LSP publishes it as an internal-error diagnostic on the file instead of an empty list.

A walk lexes on the pool (`lexAhead.ms`): once a module's imports are pushed, each import it will parse from its own text (no held parse, no graph module, not a header, not registered at this revision) gets a spawned `lex` of that text, the text going in as a copy and the tokens coming back as a move; the parse takes them when the text it parses is the one queued, else lexes again. The import the walk pops next is lexed on the main thread, because it would wait for that whole lex at once. Defines stay the build's: the lexer reads none, and the parse, import resolution and every query record stay on the main thread in the order they had (pin "an import walk lexes on the pool each module it does not parse next, and parses it as a lex here would"). Measured with `msc lsp` (open, three comment edits, a private `const`, a type error, revert, an exported function added, revert), candidates of main `ba44ae075a85` and of this change built in one job on m1m, 2026-12-11, two rounds, load 15-21:

| open | before | after |
|---|---|---|
| `src/analyzer/index.ms` | 1027, 1018 ms | 914, 929 ms |
| `src/compiler/lsp/handlers/completion.ms` | 1166, 1154 ms | 1012, 1037 ms |

Every edit step within the noise of the other arm (53-211 ms both), LSP-STATS counts and diagnostics digests equal at every step, emitted C of `src/index.ms` identical (672 files). A sampled open of `analyzer/index.ms` put 670 main-thread samples in the parse before (lex 274) and 352 after: the rest of the parse 187, node creation (`createNode`, `createNodeAt`) 79, the lexes of imports popped next 65, waits for a pool lex 21; the workers lexed 155.

### Bound to a loaded graph

`dbBindGraph` gives a db the loader's module graph: each module's `rawSource` becomes its `FileText`, the loader's import edges its module deps, and `dbTypeCheck` checks against the graph's own `Module` (the imports the loader resolved, circular back edges included). Two queries then take what the loader already computed:

- `Preprocess` serves the graph module's `source`, the loader's header inlining, instead of inlining again. A bound db therefore records no dependency on a `.h` file: a header change reaches it only through module text the loader re-inlines, so a bound db kept across builds (`--watch`, [`HCR.md`](HCR.md)) has to rerun the loader for every build. The LSP keeps TransAm's own inlining; the test "an unbound db inlines a C header the way the loader does" pins that both produce the same text.
- A bound check stamps its module registered at the current revision, so a later dependent's export walk (`dbEnsureExportsRegistered`) stops at modules already checked. The walk still registers the collect-level exports of a dependency not checked yet, which is what an import cycle's back edge needs.

A build session (`msc build --hcr --watch`) keeps one bound db across builds: `checkModuleGraph` takes the session's db and prelude context, binds the new graph (changed `FileText` inputs bump the revision), registers a module's kept checked tree when its check is still current, and records per module the check it produced and the generic instances that check created ([`HCR.md`](HCR.md) "Watch builds").

Outside the LSP a bound check takes the loader's parse in place instead of a copy and marks it taken; reading a taken parse throws `internal: <reader> read the parse of <file> after <taker> took it`. Readers after the check use the import list the parser recorded (`Module.parsedImports`). A watch session that rechecks or collects again an unchanged module swaps in the parse the new load made, or parses it again when the load holds no tree of it (a module the prelude seed added). The LSP checks a copy, because its handlers read the parse after the check. Its export walk takes the parse instead, as typescript-go binds a file on its parse (`binder.go` `bindSourceFile`), for the first collection of a module that is not open in the editor (`dbSetEditorOpen`, from `didOpen`/`didClose`) and whose import closure holds no open file; it records the module's implementation stamp on the parse before it takes it, because the open file's bind stamps every module of its closure. A later reader of that tree (`dbParse`, a stamp, a check) parses the file again, as Nim reprocesses a dirty module from its file; the universe walk of completion, references and rename reads the import list the parser recorded (`dbImportsOf`), so it parses nothing again. A module whose closure holds an open file keeps cloning, because every surface edit of that file collects it again and a parse costs about three clones: taking those too made the first export edit of `src/analyzer/index.ms` 316-329 ms against 208-226 ms, 140 modules parsing again. `[LSP-STATS]` counts `cloned=` and `reparsed=`. Measured with `msc lsp` on m1m, base and candidate built in one job, two runs, load 8-10 (tree 8cc87f03cda1 plus this rule): open of `src/analyzer/index.ms` 1351/1328 → 1238/1267 ms (`cloned=175 reparsed=16`, about 520 clones before; `cloneNodeForCheck` 168 → 63 samples), of `completion.ms` 1544/1552 → 1373/1427 ms (`cloned=33 reparsed=28`); comment, private constant, type error, revert, export added and export revert steps equal within 10 ms in both files, diagnostics equal at every step. Measured on macOS, min of 3, `/usr/bin/time -l` instructions retired: `check src/index.ms` (427 modules) 47.85G → 45.22G (−5.5 %), escrow `--emit=c` 12.77G → 12.47G (−2.4 %), C and JS output byte-identical. Pinned by `src/test/handoff/checkTakesParse.ms`.

Self-host (`src/index.ms`, 353 modules), `msc build src/index.ms --gc=drc --danger --emit=c --time`, Windows x64, four interleaved rounds per session on a machine shared with other gates (68–76 % load of 32 threads), `graph load+check` in seconds:

| session | two-phase driver (tree `5cf5c51d`) | bound db |
|---|---|---|
| 1 | 8.2 / 9.0 / 8.2 / 9.6 | 13.4 / 11.1 / 12.0 / 13.2, re-inlining headers and re-walking exports (tree `111db8e3`) |
| 2 | 8.95 / 11.78 / 9.97 / 9.84 | 11.73 / 11.32 / 10.47 / 10.16, as described above (tree `8ae178d0`) |

Split on tree `8ae178d0` with temporary timers, two runs: loader half ~3.1 s (the same as the old driver); prelude 1.12–1.16 s; one parse per module 1.33 s (the old driver parsed twice, ~2.1 s); the pre-check clone 0.46–0.49 s and the per-check clone 0.57–0.58 s; export walk 0.011 s (0.83–1.08 s before the stamp); dependency recording 0.25 s; the checker itself 2.65–2.76 s. On tree `111db8e3` the header re-inlining cost 0.57–0.74 s. Peak working set, tree `111db8e3`: 1.86 GB bound vs 2.02 GB for the two-phase driver.

## 6. Design decisions

### Module per concern, not a god struct

The reference Zig implementation of this engine keeps 40+ fields in one `TransAmDatabase` struct (`transam.zig`). Here each concern is a file with its own inline tests, and `index.ms` is the hub that re-exports them.

| Aspect | Reference (god struct) | Self-hosted (module per concern) |
|--------|------------------------|----------------------------------|
| File size | one file, 800+ lines of fields alone | one store per file, the hub holds the queries |
| Memory | manual | DRC; arrays are passed by pointer, fields are bare `T[]` |
| Circular imports | one file, no problem | hub re-exports; callbacks are registered, not imported |
| Testing | hard to isolate | every module carries inline tests |

### Kept from the reference

| Pattern | Reference file | Why |
|---------|----------------|-----|
| Red-green algorithm | `red_green.zig` | Core correctness, Salsa-proven |
| Durability levels LOW / MEDIUM / HIGH | `types.zig` | Std files skip verification |
| BFS transitive invalidation | `module_graph.zig` | Correct propagation, cycle-safe |
| Dependency stack with push / pop frames | `types.zig` | Automatic dependency tracking |
| Version-based cancellation | `cancellation.zig` | Responsive LSP: a query that began before a keystroke sees the version change |

### Changed from the reference

| Change | Reference | Here | Why |
|--------|-----------|------|-----|
| Module per concern | god struct | one file per concern | DRC safety, testability |
| Dependency tracking | manual `recordDependency()` at each site | frame-based scope | Cannot be forgotten |
| Cache | pointer-based doubly-linked LRU | one `TaCacheStore` that keeps every record: lookup and invalidation through a `fileId` index, no eviction | A record says whether a value is still current, and the trees and contexts it describes live in the db's own maps, so dropping a record frees nothing large and forces the recompute it exists to avoid (measured below). Salsa `30c8093` evicts the same way round: its LRU drops a memo's value and keeps the dependency record (`src/function/memo.rs` `evict_value_from_memo_for`, `book/src/plumbing/terminology/LRU.md`), and a function without the `lru` option evicts nothing |
| Early cutoff | output hash per entry, compared with the hash a dependent recorded | `changedAt` revision per entry and per input file, kept by `Preprocess` and `Parse` when an exact comparison shows no change | An equal hash is not equal content: `Az` and `BY` share a hash, and a hash fold only makes a collision rarer |
| Query results | `*anyopaque` + type id | typed value caches beside `Node` and `CheckerContext` | Type safety, destructors resolve in the owning module |
| Trivial derivations | all cached | `dbResolveImport` is a plain function | Less memory |

### Rejected: a limit on the record store

Until 2026-12-06 the store evicted its least recently used record at a capacity, 512 in the LSP. A bound import holds two records (`Preprocess`, `Parse`), and `bindInputs` (`index.ms`) reads a missing record as a changed input, so a closure above about 256 modules bound again in full on every edit. `msc lsp` on `src/compiler/lsp/handlers/completion.ms` (417 bound modules), a comment appended to the entry, per edit, read from the `[LSP-STATS]` line:

| | records | binds | parses | edit to publish |
|---|---|---|---|---|
| limit 512 (installed `98e1d514443`, this Mac at load 28-120) | 512 | 413 | 963 | 5.7-8.4 s |
| no limit (candidate of tree `c4ad7e39afa`, m1m) | 1104 | 1-2 | 1 | 86-93 ms |

The counts are exact; the two times come from different hosts and say only seconds against milliseconds. Below the limit the old store behaved as the new one does (`src/binder/index.ms`, 128 records: 1 bind per edit). Pins: `src/compiler/lsp/handlers/lifecycle.ms` "a body edit of a file with 300 imports binds and recomputes that file alone" and "a comment edit of one of 300 imports binds that import and its importer", both `bound=602` under the limit. A memory limit, when a profile asks for one, drops values (the db's `trees`, `contexts`, `parses`) and keeps their records.

### What a replaced check leaves alive

**Ownership rule.** In a kept db (the LSP's, and a watch or HCR build session's), each collect, bind and check of a module holds the Symbols and Types it makes in its own generation (`src/checker/generation.ms` `CompileArena`, opened at the Trans-Am query). The memo that keeps the result owns the generation through the query's context (`ctx.generation`, sealed into `ctx.held`) and its trees; a newer check of the module replaces the memo, and the replaced generation is freed with its last reader. A reader of another module's objects holds that module's generation: by what the query read (`readsGenerationOf` at an export entry, a module context or program, a bound module), sealed when the memo takes the result, and by what its own objects point into (`resealGeneration`). When a module's result is replaced, every live generation of it is resealed (`resealModule`), so a kept reader holds the newest generation instead of the chain of checks between them, which an import cycle otherwise grows by one link per edit. The reseal waits until the db settles (`dbSettle`, which the LSP calls once an edit's diagnostics are published), because it only narrows what an old generation holds: on completion.ms it is 21 generation walks and 11-12 ms of an edit (rtx), which the edit no longer pays. An adopted Symbol, a retained Type and a type derived from either (wrapper, literal, view) move into the newer generation (`shareHeldSymbol`, `shareHeldType`). Work under the process's hold (`heldForProcess`: the shared prelude, the db's prelude view, the global-import layer) belongs to no generation, so a db-lifetime object never pins a query. Watch and HCR sessions keep their checks in the session's hold (`orchestrator.ms` `sessionDb`), because their kept lowering reads check objects across builds without holding generations. Salsa reclaims a replaced query's interned and tracked values the same way round; neither Nim's IC nor typescript-go frees a replaced check's objects. The mechanism was approved as new on 2026-12-17 ("làm end game luôn, tận gốc và hiệu quả nhất").

**A kept build session holds its checks the same way.** `checkModuleGraph` gives a kept session a db with generations and settles its reseals after each check (`dbSettle`); the session's own hold keeps only what its builds make outside a check, and a lowering memo holds the checks it lowered through their contexts (`RaiserUnitMemo.ctx`). Measured on rtx, 2026-12-17, ten builds of a two-module program in one kept build session, the library edited every other build (pin "a kept build session's edits of one module leave the process holding no more than after the fourth"): on main the session's hold grew from 20558 Symbols and 17300 Types after the first build to 21980 and 19295 after the tenth, about 160 Symbols and 220 Types a build; with generations, before the settle was added, it held 0 Symbols and 15 Types, 185 generations live from the second build on, and the lowering generations stayed at main's counts; with the settle the pin passes (d87, 2026-12-18). The kept-session tests (`src/test/handoffSlow/keptSession*.ms`, `droppedSessionSymbols.ms`) pass, 13 of 13 on d87. Not measured: the hcr lane's programs and a long watch run.

**A table that outlives a check forgets that check's entries.** The instance hook tables of the instantiation state (`hookScannedInstances`, `hookInstanceTypes`, `hooks`, `hookScans`) hold instance Types strongly, and a Type's arguments are `Unowned`: once the generation holding the Type or its arguments is freed, the Type lives on through the table with dead edges, and the next scan of the same generic read one (a 500-edit LSP stress stopped there at edit 104 with `an Unowned<Type> edge was read after its Type was destroyed`). Each entry records the generations holding its Types (`generationsNaming`), and the tables drop the entries of a freed generation before they are read (`forgetFreedInstances`, keyed by `generationDeaths`); an entry made under the process's or a session's hold names no generation and stays.

**A context's hook must not hold its context.** Lambda lifting gives one environment per scope, so a hook written beside a lambda that captures the collect's context shares that environment, and the context holds itself through its hook: a cycle only the cycle collector frees, and it did not run between edits. `adoptHook` (`adopt.ms`) builds the collect hook apart. `settleAdoption` empties the previous program's declaration maps (pin "a settled adoption holds none of the previous program's declarations and refuses a later statement").

Measured on rtx, 2026-12-17, `msc lsp` on a candidate of the slice against its merge base 7e01a4d33106 (load 3-13):

| run | slice | main |
|---|---|---|
| 40 private edits of `src/compiler/lsp/handlers/completion.ms` | live generations 1289 -> 1290, resident 1640 -> 1575 MB | 1490 -> 1685 MB (an earlier main, 90ce97b608a6) |
| 40 exports added and reverted in `src/analyzer/index.ms` | 1199 generations from the first export on, 1432 -> 1345 MB | 1433 -> 1727 MB (90ce97b608a6) |
| the memory inbox's driver: 25 rounds of `src/checker/fit.ms`, an edit and a hover each | 1015 -> 1020 MB from edit 1 (+0.5 %) | 1106 -> 1526 MB (+38 %) |
| 500 edits over four documents (private, export, generic-instance and macro edits, a close and reopen every 50, a hover every 10) | no stop on a `MS_DRC_LEDGER` build or a plain one; the Types every module's live generations hold sum to 115480 at edit 100 and 115269 at edit 500; 0.21 MB per edit | 110 edits of the same: 2181 -> 2927 MB |
| edit to publish, three interleaved rounds (`lspSteps`) | completion.ms 39-62 ms, analyzer/index.ms 20-35 ms | 34-50 ms, 19-33 ms |

Every diagnostics digest equals main's. A batch db has no generations, and a batch build is no slower: on d87, 2026-12-18, main 448c2650103c against it with the generation commits reverted, three interleaved rounds, `check src/index.ms` took 73.0-73.3 s with them and 72.8-74.8 s without, `--emit=c` of `711-jsxParseNative.ms` 23.0-23.6 s and 22.3-24.5 s. Not measured: Windows, and m1m beyond one loaded run (load 9-13, completion.ms edits 85-145 ms on the slice before the reseal waited for the settle). Pins: `src/test/handoff/icCheckGenerations.ms` (a replaced check frees its generation; a kept importer reads live objects across its exporter's edits; modules importing each other free the checks an edit replaces; the prelude belongs to no check; a generic instance over a replaced check's own types leaves the hook tables with it).

### Left out

| Feature | Reference file | Why |
|---------|----------------|-----|
| Disk cache | `disk_cache.zig` | Batch builds do not need persistence; an LSP-startup concern |
| Network cache | `network_cache.zig` | Not built |
| Generic instance cache | `generic_cache.zig` | Not built; the hub caches per file, not per instance |
| Parallel / async expansion | `cancellation.zig` (atomics) | The engine runs single-threaded |
| Highlight, completion, format caches | `highlight.zig`, `completion.zig`, `format.zig` | LSP-side concerns, outside the engine |
| AST arena management | `transam.zig` | DRC owns the trees |
| String interner | `intern.zig` | Query keys are sequential file ids; nothing reads an interned id |

## 7. File cross-reference

| Self-hosted | Reference Zig | rust-analyzer |
|-------------|---------------|---------------|
| `revision.ms` | `types.zig` | `salsa::Revision` |
| `query.ms` | `types.zig` | `salsa::QueryValue` |
| `cache.ms` | `cache.zig` | the memo table's dependency records; `#[salsa::lru(N)]` has no counterpart here |
| `redGreen.ms` | `red_green.zig` | `salsa::tryMarkGreen` (internal) |
| `fileInput.ms` | `input_queries.zig` | `base-db/src/lib.rs` |
| `moduleDeps.ms` | `module_graph.zig` | `hir-def/src/db.rs` (import tracking) |
| `cancel.ms` | `cancellation.zig` | `ide-db/src/apply_change.rs` |

## Not verified here

The "Reference" columns describe a Zig implementation that was not available when this file was written; its file names are carried over from the original design notes, its line numbers were dropped. Performance effects (the speedup from durability) are not measured in this document. The record-limit measurement in §6 was not repeated on Linux or Windows, and no session above 1104 records was measured. The graph-bound timings in §5 come from one loaded Windows host; Linux and macOS were not measured, and the LSP path was not re-timed after the bound-db changes (they do not run there).
