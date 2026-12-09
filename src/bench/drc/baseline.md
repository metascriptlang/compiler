# DRC bench baseline

Question: is MetaScript's DRC (deterministic reference counting plus a cycle collector) on par with the reference
implementation's ARC and ORC, in wall time, memory and work counted? Every arm is one program in `bench.ms` and its
twin in `bench.nim`: the same algorithm, sizes and allocation pattern, one process per arm and variant, printing
`<arm> <checksum>`. `run.sh` stops reading a row when the checksums of an arm differ and marks it `CHECKSUM MISMATCH`.

No timing has been recorded for this area yet. The table below stays empty until the quiet run on m1m after the
`wt/udrc-cyclekeep` slice (Q4) is on main, and a number is written only from that run.

## The arms

| arm | what it measures | twin notes |
|---|---|---|
| `binaryTrees` | allocate and free binary trees, 68 M nodes, no cycle | |
| `cyclicList` | 10 000 doubly linked lists of 1000 links, each dropped as a cycle | ARC leaks this arm, so it has no ARC variant |
| `stringChurn` | 4 M string concatenations, slices and compares | |
| `mapChurn` | 4 M set, get and delete on a string-keyed map | |
| `structVec` | 300 000 value structs holding a string: push, swap, sort, pop, six rounds | |
| `closures` | 500 000 live closures per round capturing a counter and a shared box, 100 rounds | the reference's closures held about 3 GB RSS at this size on 2026-12-06 |
| `treeBack` | a 4-ary tree of 350 k nodes with a `parent` back edge, built, walked through the edge and dropped, 30 rounds; plain edges in both | the add to `kids` is not the last use of the node |
| `treeBackOwned` | the same tree with `kids: Owned<T>[]` and `parent: Unowned<T>`; the reference arm is `parent {.cursor.}` | acyclic in both, so it also has an ARC variant |
| `treeHandOver` | the same tree where the node's last use is the add to `kids` (the Q4 shape, `zprobe/q4/shapes.ms` of `wt/udrc-cyclekeep`) | before Q4 reaches main both sides may keep the garbage to exit, which shows as RSS |
| `viewSlice` | 20 M calls passing `xs[a..a+64]` (`Readonly<Span<int32>>`; `openArray` in the twin) to a callee that reads it, then may push to the source | the twin reads the view before it pushes: an `openArray` over a grown `seq` is not safe in the reference |
| `viewWhole` | 20 M calls passing the whole array as a view to the same callee | |
| `bigHeap` | a live binary tree of 8.4 M nodes with parent edges (hundreds of MB), then 20 000 small cyclic lists built and dropped beside it | whether the collector's cost depends on the live heap |

## Running

One command, from the repo root of a candidate tree, on m1m only (the README guard applies), in a quiet window:

```
~/metascript/.gate-host/run-remote.sh --mac --quiet 30 --cores 2 --job "udrc-bench: drc" -- sh -c \
  'sysctl -n machdep.cpu.brand_string | grep -q "M1 Pro" && cp "$(command -v msc)" builder && \
   ./builder build src/index.ms --danger --lto=off --output=msc-cand >/dev/null && \
   MSC=./msc-cand MSBENCH_COMMIT=<sha> src/bench/drc/run.sh 7'
```

The remote flags are the README's (`src/bench/README.md` §Running, `.gate-host/README.md` §Quiet measurement); this
exact form has not been run. `SMOKE=smoke src/bench/drc/run.sh 1` runs every arm at a small size to prove the pairs
build, run and agree; it measures nothing. The run builds `bench.ms` with `msc build --danger` and again with
`--passC=-DMS_DRC_STAT`, and `bench.nim` with `nim c -d:danger` under `--mm:orc`, under `--mm:arc` (arms marked `arc` in
`arms`) and under `--mm:orc -d:nimAllocStats`. It prints host, commit, `msc --version`, the installed binary's
provenance, the Nim and C compiler versions, the flags and the load before and after, then the table, then the counts.

Per arm and variant, `runs` runs give the median, minimum and maximum of wall time, the median of max RSS and of
instructions retired (both from `/usr/bin/time -l`, macOS only; Linux reports no instructions). Wall time has the 10 ms
resolution of `time`. The counts come from one run: MetaScript's flows (`alloc`, `free`, `rc.inc`, `rc.dec`, `collect`,
`collect.traced`, `cycle.register`) from `MS_DRC_STAT`, the reference's allocator calls from `-d:nimAllocStats`. The two
sides count different things (MetaScript counts heap objects of the DRC, the reference every allocator call, strings
included), so compare a count across runs of one side, not across sides. The reference reports no collection count.

## Table

Filled by the run above; empty until then.

| arm | variant | wall s (min–max) | RSS MB | G instructions | counts |
|---|---|---|---|---|---|

## Earlier numbers, not a baseline

Six of these arms ran once on 2026-12-06 on m1m at load 18.86, with the candidate commit not recorded, wall time
at 10 ms resolution, no instruction or allocation counts: `~/metascript/.wt/wt-unified-drc/udrcp/closeout/perf/`
(`results-quiet-2026-12-06.log`, `results-closures-2026-12-06.log`). Unverified. The `closures` pair printed different checksums in the first log (MetaScript 3750037500000, reference
18750007500000) and the same one in the second; the cause is not verified. The pairs here were rechecked at the small size only.

## What the set does not cover

- Threads and actors: no arm, because no twin exists on both sides yet.
- A heap beyond one machine's RAM, and any x86-64 or Linux measurement: the arms run there but have no recorded table.
- The reference's other managers (`--mm:atomicArc`, `--mm:yrc`) and `--mm:refc`.
- Pause time: the table has totals, not the longest collection.
- Source of the RSS difference between the two sides on `binaryTrees` (101 MB against 68 MB on 2026-12-06): not explained.

## Census: lifetime code an author writes

The arc's claim is that an author writes no lifetime code beyond hooks. The census counts, over tracked `.ms`, the
forms that are lifetime code. A match is a candidate: some matches are a word in a string, a comment tail or a foreign
declaration, so the samples below the table are what a reader judges, not the counts.

```
src/bench/drc/census.sh
```

2026-12-09, repos at the commits the script prints (void and sqlite had uncommitted edits in their trees); the app
repos are the tracked `.ms` of the checkout at `~/metascript/<repo>` (tests included), `src` is recompiler's `src/`
outside `src/test` and `src/bench`, `std` is recompiler's `std/`. `terminator` is not checked out here.

```
form                            void      neon       ion     pulse      yoga   alloium    photon    sqlite dashboard       src       std     total
Owned<                             3         0         0         0         0         0         0         0         0        11       185       199
Unowned<                           0         0         0         0         0         0         0         0         0       309        31       340
move x                           225        52         0         2         0         3         0         0         5        60         4       351
sink param                         0         0         0         0         0         0         0         1         0        13        21        35
collectCycles(                     0         0         0         0         0         0         0         0         0         0         0         0
onDestroy/onMove/onCopy            0         0         2         0         1         0         0         2         0        19        16        40
Ptr<                             130        61        53         0        28         1         0        20         0       233       807      1333
free(/destroy(                   271         7         3         0         0         0         0         0         0         5         0       286
@acyclic                           0         0         0         0         0         0         0         0         0         0         0         0
.ms files                       1075      1280       145        45        11       115        16        16        58       486       292
```

Samples (first, middle and last match of each form; `[repo] file:line`):

```
samples Owned< (199)
  [void] src/gpu/texture.ms:33: realloc: Owned<(texture: Texture) => void> | null;
  [recompiler/std] std/meta/node.ms:830: baseExprs: Owned<Node>[] | null; // StructDecl/InterfaceDecl: one node per interfaceExtends entry, t
  [recompiler/std] std/solana/typed.ms:1264: error(where + ": '" + self + "' must be Owned<T>, Mutable<T> or Delegated<T> " +
samples Unowned< (340)
  [recompiler/src] src/analyzer/cursors.ms:437: function callFormals(call: Node): readonly Unowned<Type>[] | null {
  [recompiler/src] src/checker/types.ms:757: export function createUnion(types: readonly Unowned<Type>[]): Type {
  [recompiler/std] std/meta/node.ms:1187: export function strongNodes(nodes: Unowned<Node>[]): Node[] {
samples move x (351)
  [void] src/assets/gif.ms:476: width: g.w, height: g.h, frameCount: layers, pixels: move pixels, delays: move delays,
  [void] src/void3d/morphGeometry.ms:88: return move mesh;
  [recompiler/std] std/core/typed/core.ms:190: made.bytes = move this.own;
samples sink param (35)
  [sqlite] src/database.ms:329: visit: (sink row: T) => boolean,
  [recompiler/std] std/core/system/index.ms:148: extern function msGenericArrayPush(arr: Ptr<void>, sink value: Ptr<void>): void from "msGenericArray
  [recompiler/std] std/serialize/json/parser.ms:192: function store(container: JsonValue, sink value: JsonValue): void {
samples onDestroy/onMove/onCopy (40)
  [ion] tooling/generator/gradle.ms:552: "\tprotected void onDestroy() {",
  [recompiler/src] src/compiler/wasmBoundary/wasmSide.ms:940: "function onDestroy(this k: MsbKept): void { msb_cb_free(k.id); }",
  [recompiler/std] std/crypto/tls/record.ms:36: function onDestroy(this keys: TrafficKeys): void {
samples Ptr< (1333)
  [void] examples/ionViews.ms:28: extern function swapChainVisualAttach(device: Ptr<void>, root: Ptr<void>, swapChain: int64): Ptr<voi
  [recompiler/std] std/core/system/index.ms:394: extern function msDecrefEdge(owner: Ptr<void>, p: Ptr<void>): boolean;
  [recompiler/std] std/solana/typed.ms:261: return msSolPointer(proof.account.recordAddress() + 96) as Ptr<T>;
samples free(/destroy( (286)
  [void] src/gpu/doorGpu.ms:392: device.destroy();
  [void] src/test/webgpuGlCheck.ms:782: device.destroy();
  [recompiler/src] src/raiser/orc.ms:381: destroy(h);
```

Reading the samples: `Ptr<` is foreign-function and native-layout code, not DRC lifetime code; the `onDestroy` hits in
`ion` are Kotlin text inside a string and one `src` hit is generated-code text; the real hooks in the app repos are
`sqlite/src/native.ms:36` and `:47` (a connection and a statement handle closing their native resource) and one test
probe in `yoga`. `free(`/`destroy(` in `void` are GPU device and resource releases. `move` in `void` is concentrated in
`void3d` mesh code (`gltf.ms` 36, `morphGeometry.ms` 12); `Owned<`/`Unowned<` are in the compiler's own tree and the
std meta layer, and in `void` once. `collectCycles(` and `@acyclic` appear nowhere.
