# Trans-Am — incremental query engine

Demand-driven cache of compilation results with red-green invalidation and change-revision early cutoff. Callers: `src/compiler/lsp/` and `checkModuleGraph` (`src/checker/orchestrator.ms`), the graph check of every batch command. Design, query DAG and the comparison with the reference: [`docs/TRANSAM.md`](../../../docs/TRANSAM.md).

## Rules

- **One concern per file, `index.ms` is the hub** — each store below is its own file with its inline tests; `TransAmDb` holds the stores beside the bound graph, the tree and context maps and the project's global-import state, so a new concern gets a file, not a field-by-field growth of `TransAmDb`.
- **Every exported type carries the `Ta` prefix** — interfaces share one global C namespace (`TaQueryKey`, `TaCacheStore`, `TaRevision`); `TransAmDb` is the one exception.
- **Arrays are bare `T[]` fields** — they pass by pointer, `push()` reaches the caller; no `interface FooList { items: Foo[] }` wrappers.
- **A query records its dependencies through the frame, never by hand at the call site** — `pushFrame`, compute, then `executeQueryWith` takes the frame's dependencies and minimum durability.
- **Every derived query passes the revision its output changed at** — `executeQueryWith` stores it as `changedAt`: the current revision, unless an exact comparison shows the output equals the previous one (`Preprocess` by its text, `Parse` by taking its `Preprocess`'s, `TypeCheck` by its interface text, which closes over the foreign declarations and folded constants it names (`digest.ms` `putForeign`), `Impl` by its parse text while its check kept its own). Validity never rests on a hash, because two texts with one hash are not equal content.
- **A backdated check hands its importers the Symbols they already hold** — a recheck adopts the previous export Symbols (`adopt.ms`), because an importer that stayed GREEN keeps the old ones and a fresh `Box` beside them reads as `Box is not a Box`.
- **A cancelled bind or a discarded check keeps its tree while the module's export Symbols are held** — adoption moved those Symbols' declarations into that tree, and an export entry (`dbInvalidateExports` keeps a std module's) or `previousExports` still holds them, so dropping the tree hands the next bind's `earlyAdoptions` dead declarations (`holdDiscardedTree` puts it in the module's export tree slot). An editor request arriving mid-check (`inlayHint` right after `didOpen`) is what cancels one.
- **A write records its own revision** — `setFileText` takes the revision of the write and sets the file's `changedAt` and the durability change markers itself; `dbSetFileText` passes the next revision and increments only when the text differs.
- **YELLOW means a cycle and answers false** — verification never recurses into an entry that is being verified.
- **HIGH durability is for the std root only** — such a dependency is not walked while no HIGH input changed since the entry was verified (`getLastChange`); it invalidates only when its `changedAt` is after the entry's `verifiedAt`, and a HIGH change walks it.
- **A query is cancelled by version or by flag** — it captures the version at start and asks `isCancelled` (`src/checker/context.ms`); `requestCancel` bumps the version, and `stopForInput` sets `cancelled` and `stoppedForInput` without a bump, because input pending while a check runs stops it without invalidating anything; `resetCancel` clears both flags.

## File map

| File | Key exports |
|------|-------------|
| `revision.ms` | `TaQueryKind`, `TaQueryState`, `TaDurability`, `TaRevision`, `TaQueryKey`, `createQueryKey`, `queryKeysEqual` |
| `query.ms` | `TaCacheEntry`, `TaDependencyStack`, `pushFrame`, `popFrame`, `recordDependency`, `recordDurability` |
| `cache.ms` | `TaCacheStore`, `cacheGet`, `cachePut`, `cacheRemove` |
| `redGreen.ms` | `tryMarkGreen` (re-executes a failed dependency through its `TaRefresh`), `executeQueryWith` |
| `fileInput.ms` | `TaFileInputStore`, `setFileText`, `getFileText`, `getFileChangedAt`, `getFileId`, `getFileDurability`, `setFileDurability`, `getLastChange` |
| `moduleDeps.ms` | `TaModuleDepGraph`, `recordModuleImport`, `clearImportsFor`, `getTransitiveDependents`, `detectCycle` |
| `hash.ms` | `taHashString`, `nodeText`, `surfaceText`, `TaText` |
| `digest.ms` | `ifaceDigest` (a check's exact interface text), `implDigest` |
| `outputs.ms` | `TaOutputStore`, `outputChangedAt` |
| `exportStore.ms` | `TaExportStore`: the exports a written module held (`keepPreviousExports`), a module's implementation `changedAt` (`recordImpl`) and the revision its exports were collected at (`markCollected`) |
| `adopt.ms` | `adoptDecls`, `settleAdoption` |
| `absentProbes.ms` | `TaAbsentProbes`, `enterCheckProbes`, `leaveCheckProbes`, `knownAbsentAt`, `recordAbsentAt` |
| `lexAhead.ms` | `TaLexAhead`, `queueLex`, `takeLex`, `settleLexAhead`: an import walk's lexes on the pool |
| `cancel.ms` | `getCancelVersion`, `requestCancel`, `resetCancel` (`CancelCtx` lives in `src/checker/context.ms`) |
| `index.ms` | `TransAmDb`, `createTransAmDb`, `dbBindGraph`, `dbSetGlobalImports`, `dbSetFileText`, `dbPreprocess`, `dbParse`, `dbTypeCheck`, `dbCheckIsCurrent`, `dbLower`, `dbTransform`, `dbAnalyze`, `dbResolveImport`, `dbEnsureModuleExports` |

## Tests

```bash
msc test src/compiler/transam/index.ms
```
