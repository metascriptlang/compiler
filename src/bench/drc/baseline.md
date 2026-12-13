# DRC bench baseline

Question: is MetaScript's DRC (deterministic reference counting plus a cycle collector) on par with the reference
implementation's ARC and ORC, in wall time, memory and work counted? Every arm is one program in `bench.ms` and its
twin in `bench.nim`: the same algorithm, sizes and allocation pattern, one process per arm and variant, printing
`<arm> <checksum>`. `run.sh` stops reading a row when the checksums of an arm differ and marks it `CHECKSUM MISMATCH`.

The table below is one quiet run on m1m on 2026-12-11, with a candidate built from the tree named under it.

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
| `treeHandOver` | the same tree where the node's last use is the add to `kids` (a cycle closed by a last-use hand-over, NIM-REF AN-47) | the reference never collects this arm: it keeps every tree to exit, which shows as RSS |
| `viewSlice` | 20 M calls passing `xs[a..a+64]` (`Readonly<Span<int32>>`; `openArray` in the twin) to a callee that reads it, then may push to the source | the twin reads the view before it pushes: an `openArray` over a grown `seq` is not safe in the reference |
| `viewWhole` | 20 M calls passing the whole array as a view to the same callee | |
| `bigHeap` | a live binary tree of 8.4 M nodes with parent edges (hundreds of MB), then 20 000 small cyclic lists built and dropped beside it | whether the collector's cost depends on the live heap |

## Running

One command, from the repo root of a candidate tree, on m1m only (the README guard applies), in a quiet window. m1m
has no Nim: the run of 2026-12-11 carried a Nim 2.2.2 tree in the job's directory (`bin/` is ignored and does not
travel, so the binary sat in `nimbin/` beside `lib/`) and named it with `NIM`:

```
~/metascript/.gate-host/run-remote.sh --host m1m --quiet 30 --cores 2 --job "<session>: drc bench" -- sh -c \
  'sysctl -n machdep.cpu.brand_string | grep -q "M1 Pro" && cp "$(command -v msc)" builder && \
   ./builder build src/index.ms --danger --lto=off --output=msc-cand >/dev/null && \
   NIM=<nim tree>/nimbin/nim MSC=./msc-cand MSBENCH_COMMIT=<sha> src/bench/drc/run.sh 7'
```

The whole run took 186 s with the candidate already built in the host's cache. `SMOKE=smoke src/bench/drc/run.sh 1` runs every arm at a small size to prove the pairs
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

2026-12-11, m1m (Apple M1 Pro, Darwin arm64), quiet window, tree `928b95a1cb39` (commit 0ea891a25d44 of `wt/udrc-cyclekeep`
on main 9c0a89285182), builder `msc` 54d567431507, Nim 2.2.2, Apple clang 21.0.0, 7 runs. The load line read
`18.80 15.46 14.85` before and `7.45 12.97 14.01` after: the window had just opened, and the minimum and maximum of
each row are the evidence that it was quiet. Every pair printed the same checksum.

| arm | variant | wall s (min–max) | RSS MB | G instructions | counts (MetaScript side: alloc / collect / traced / register) |
|---|---|---|---|---|---|
| `binaryTrees` | ms | 0.840 (0.840–0.840) | 99.1 | 13.66 | 68 332 208 / 0 / 0 / 0, `rc.inc` 0 |
| | nim-orc | 1.150 (1.140–1.420) | 66.5 | 16.25 | |
| | nim-arc | 1.040 (1.040–1.300) | 66.5 | 15.40 | |
| `cyclicList` | ms | 0.560 (0.560–0.560) | 1.6 | 9.54 | 10 000 002 / 20 003 / 19 782 364 / 18 761 324 |
| | nim-orc | 0.950 (0.950–0.960) | 1.5 | 12.66 | |
| `stringChurn` | ms | 0.320 (0.310–0.320) | 1.4 | 6.09 | 2 / 0 / 0 / 0 |
| | nim-orc | 0.490 (0.480–0.490) | 1.4 | 7.51 | |
| | nim-arc | 0.490 (0.480–0.490) | 1.4 | 7.51 | |
| `mapChurn` | ms | 0.240 (0.240–0.240) | 10.9 | 2.73 | 3 / 0 / 0 / 0 |
| | nim-orc | 0.260 (0.260–0.260) | 9.7 | 2.83 | |
| | nim-arc | 0.260 (0.260–0.260) | 9.7 | 2.83 | |
| `structVec` | ms | 0.270 (0.270–0.270) | 33.8 | 2.77 | 8 / 0 / 0 / 0 |
| | nim-orc | 0.410 (0.410–0.410) | 51.5 | 3.75 | |
| | nim-arc | 0.410 (0.400–0.410) | 51.4 | 3.75 | |
| `closures` | ms | 1.010 (1.000–1.010) | 37.3 | 16.87 | 50 000 302 / 0 / 0 / 0, `rc.inc` 50 000 000 |
| | nim-orc | 1.110 (1.110–1.120) | 3091.6 | 14.95 | |
| | nim-arc | 1.050 (1.040–1.070) | 2318.5 | 13.74 | |
| `treeBack` | ms | 1.290 (1.260–1.300) | 78.5 | 13.72 | 20 971 502 / 76 / 25 370 486 / 10 485 750 |
| | nim-orc | 1.080 (1.080–1.090) | 68.2 | 12.03 | |
| `treeBackOwned` | ms | 0.440 (0.440–0.440) | 38.1 | 6.58 | 20 971 502 / 0 / 0 / 0, `rc.inc` 10 485 720 |
| | nim-orc | 0.460 (0.460–0.470) | 41.2 | 6.21 | |
| | nim-arc | 0.350 (0.350–0.360) | 21.7 | 4.74 | |
| `treeHandOver` | ms | 1.240 (1.240–1.250) | 78.5 | 13.73 | 20 971 502 / 76 / 25 370 294 / 10 485 750 |
| | nim-orc | 0.310 (0.310–0.310) | 611.1 | 3.97 | the reference's allocator: 13 107 183 allocations, 0 frees |
| `viewSlice` | ms | 1.830 (1.820–1.840) | 1.4 | 28.42 | 3 / 0 / 0 / 0, `rc.inc` 20 000 000 |
| | nim-orc | 0.060 (0.060–0.060) | 1.4 | 1.27 | |
| | nim-arc | 0.060 (0.060–0.060) | 1.4 | 1.27 | |
| `viewWhole` | ms | 2.530 (2.520–2.550) | 1.5 | 42.94 | 3 / 0 / 0 / 0, `rc.inc` 0 |
| | nim-orc | 0.830 (0.830–0.840) | 1.4 | 16.37 | |
| | nim-arc | 0.830 (0.830–0.840) | 1.4 | 16.37 | |
| `bigHeap` | ms | 0.170 (0.170–0.170) | 521.8 | 2.58 | 10 388 609 / 19 999 / 2 899 839 / 2 879 941 |
| | nim-orc | 0.290 (0.290–0.290) | 391.7 | 3.96 | |

## Reading

Against the reference's ORC, by median wall time:

- Ahead on seven arms: `binaryTrees` 0.73x, `cyclicList` 0.59x, `stringChurn` 0.65x, `mapChurn` 0.92x, `structVec`
  0.66x, `closures` 0.91x with 37 MB against 3092 MB, `bigHeap` 0.59x with 522 MB against 392 MB.
- Level on `treeBackOwned` (0.96x of ORC; ARC is 0.80x of MetaScript there).
- Behind on `treeBack`, 1.19x: the same tree, with the cycle collector doing the work on both sides.
- Not comparable on `treeHandOver`: MetaScript collects every tree at the cost `treeBack` pays (the same collector
  counts, 1.240 s against 1.290 s, 78.5 MB), the reference frees nothing (0 frees, 611 MB) and takes 0.310 s. This is
  the cost of the kept hand-over of AN-47, stated on a tree build: the hand-over shape costs what the shape with one
  later read costs. A constructor fed temporaries pays nothing (`binaryTrees`: `rc.inc` 0, no registration).
- The view arms of this table are superseded by the next section: `viewSlice` was 30x (28.4 G instructions against
  1.27 G, one `rc.inc` per call) and `viewWhole` 3.0x (42.9 G against 16.4 G) here, from a whole-array copy before
  each call and a counted temp of the source.

Not verified: any arm on Linux or x86-64, the reference's other managers, and why the load line still read 18.80 as the
window opened.

## The view arms after arc unified-drc (2026-12-13)

m1m (Apple M1 Pro), quiet window (`run-remote.sh --host m1m --quiet 20`), main 07e679f39b7f built by the host's `msc`
as `--danger --lto=off`, `bench.ms` built `--danger`; the reference is Nim 2.2.2's C for `bench.nim` (`-d:danger
--mm:orc`) compiled with `clang -O3`, as in the table above; 7 runs each, `/usr/bin/time -l`. The load line read
`13.30 8.83 5.31` at the start (the decay of jobs that had just ended) and `13.79 9.17 5.49` at the end; the 7 runs of
each row span at most 0.12% in instructions (the reference's first `viewSlice` run took 0.35 s wall, the others 0.07). Every pair printed the same checksum. Recipe: `zprobe/viewcost/run9.sh` of
worktree unified-drc (untracked); the arms' other columns were not rerun.

| arm | variant | wall s (median) | G instructions (median, min–max) |
|---|---|---|---|
| `viewSlice` | ms | 0.08 | 1.972 (1.972–1.973) |
| | nim-orc | 0.07 | 1.271 (1.271–1.273) |
| `viewWhole` | ms | 0.84 | 16.452 (16.452–16.453) |
| | nim-orc | 0.83 | 16.372 (16.372–16.373) |

`viewWhole` is level (1.005x in instructions). `viewSlice` is 1.55x in instructions and within the 10 ms resolution in
wall time. What changed: the keep no longer copies the source when the callee reads the view only before it may write
the source, and a `let` no statement writes takes no counted temp (NIM-REF AN-36, ledger
`~/metascript/.wt/traces/unified-drc/view-argument-cost.md` R7, R12). What remains of `viewSlice` is the approved wrap rule meeting the arm's `int32` index: `--danger` passes
`-fwrapv` (NIM-REF CG-14), so `at + 64` may wrap before it widens and clang cannot fold the window length `(at + 64) - at`
to 64. Measured on m1m with the delivered `msc` f0f6da2a6337 (3 runs, median, not a quiet window; instructions):
without `-fwrapv` the arm is 1.292 G (1.016x the reference); with a 64-bit start (`const at: int64`) and `-fwrapv`
kept, 1.292 G as well; the reference is 1.2715 G with or without `-fwrapv`. The twins differ here, not the languages:
`bench.nim` widens before it adds (`toOpenArray(int(at), int(at) + 63)`), and written as `bench.ms` is
(`toOpenArray(at, at + 63)`, an int32 add) the reference is 2.113 G under `-fwrapv` and folds without it only because
its signed overflow is undefined. Ledger R13-R18.
A callee that reads the view
after it may grow the source still copies the whole array (card `~/metascript/.inbox/compiler/2026-12-13-a-kept-slice-copies-the-whole-array-not-its-window.md`); no arm measures it.

## Earlier numbers, not a baseline

Six of these arms ran once on 2026-12-06 on m1m at load 18.86, with the candidate commit not recorded, wall time
at 10 ms resolution, no instruction or allocation counts: `paper/udrcp/closeout/perf/`
(`results-quiet-2026-12-06.log`, `results-closures-2026-12-06.log`). Unverified. The `closures` pair printed different checksums in the first log (MetaScript 3750037500000, reference
18750007500000) and the same one in the second; the cause is not verified. The pairs here were rechecked at the small size only.

## What the set does not cover

- Threads and actors: no arm, because no twin exists on both sides yet.
- A heap beyond one machine's RAM, and any x86-64 or Linux measurement: the arms run there but have no recorded table.
- The reference's other managers (`--mm:atomicArc`, `--mm:yrc`) and `--mm:refc`.
- Pause time: the table has totals, not the longest collection.
- Source of the RSS difference between the two sides on `binaryTrees` (99 MB against 67 MB): not explained.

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
