# std/core/buffer and std/fs bench baseline

Each table is one `src/bench/run.sh io 3` run: the median of three runs per arm, each run itself the median of three
rounds of at least 250 ms. `candidate` is std Buffer and std/fs on the C backend built `--release`; `node` is
`bench.node.mjs` on node's `Buffer` and `node:fs`. The command:

```
~/metascript/.gate-host/run-remote.sh <host flags> -- sh -c 'cp "$(command -v msc)" builder && \
  ./builder build src/index.ms --danger --lto=off --output=msc-cand && \
  MSC=./msc-cand MSBENCH_COMMIT=<sha> src/bench/run.sh io 3'
```

The hosts are shared, so a table carries its load; compare a new run against the table of the same host only.

What the rows compare:

- std/fs is synchronous and has no file handle, so node's rows use its `*Sync` calls, and `fs append` reopens the file
  for each write in both arms (`appendFile`, `appendFileSync`). The fs rows time the page cache of a temp dir, not the
  disk.
- `fs stat size` is std `fileSize` against node `statSync(path).size`, which also builds a `Stats` object.
- std `slice` copies; node's row copies too (`Buffer.from(buf.subarray(...))`), since node's `slice` is a view.
- `alloc 1 MB` reads only the length afterwards in both arms, so no page is touched: its MB/s is allocation time per
  megabyte, not memory bandwidth.
- The utf8 rows use mixed ASCII and multibyte text; node converts to and from its UTF-16 strings there, std's strings
  are UTF-8 already.

## m1m — Apple M1 Pro, macOS arm64, node 24.1.0

Commit `80f4952e8bf`, tree `e51ad6d2df3`, 2026-11-04, load 2.5 before, 2.4 after (8 cores).

| row | unit | candidate | node |
|---|---|---|---|
| alloc 1 KB | us/op | 0.047 | 0.181 |
| alloc 1 MB | MB/s | 1231696 | 114994 |
| from string utf8 1 MB | MB/s | 24425 | 522.7 |
| toString utf8 1 MB | MB/s | 1808 | 617.1 |
| base64 encode 1 MB | MB/s | 1960 | 16459 |
| base64 decode 1 MB | MB/s | 685.5 | 8194 |
| hex encode 1 MB | MB/s | 1888 | 1997 |
| hex decode 1 MB | MB/s | 7415 | 1531 |
| concat 2x512 KB | MB/s | 72354 | 30068 |
| slice copy 64 KB | MB/s | 31511 | 28634 |
| copyTo 64 KB | MB/s | 26085 | 25839 |
| indexOf byte 1 MB | MB/s | 2148 | 43076 |
| indexOf 16 B needle 1 MB | MB/s | 5141 | 43029 |
| fs write+read 4 KB | MB/s | 71.28 | 70.92 |
| fs write+read 1 MB | MB/s | 2782 | 2682 |
| fs readFile utf8 1 MB | MB/s | 1673 | 572 |
| fs stat size | us/op | 1.483 | 1.759 |
| fs readdir 32 entries | us/op | 25.73 | 27.45 |
| fs append 100x64 B | us/op | 2174 | 2209 |

## rtx — AMD Ryzen 9 9950X, Linux x86_64, node 24.1.0

Commit `5e328c6222e`, tree `082d453c198`, 2026-11-04, load 9.0 before, 4.8 after (32 threads).

| row | unit | candidate | node |
|---|---|---|---|
| alloc 1 KB | us/op | 0.015 | 0.634 |
| alloc 1 MB | MB/s | 199926 | 18633 |
| from string utf8 1 MB | MB/s | 50639 | 1264 |
| toString utf8 1 MB | MB/s | 4753 | 879.2 |
| base64 encode 1 MB | MB/s | 3399 | 13801 |
| base64 decode 1 MB | MB/s | 1413 | 12875 |
| hex encode 1 MB | MB/s | 3188 | 2590 |
| hex decode 1 MB | MB/s | 11284 | 2231 |
| concat 2x512 KB | MB/s | 85195 | 13764 |
| slice copy 64 KB | MB/s | 111999 | 15923 |
| copyTo 64 KB | MB/s | 120126 | 105228 |
| indexOf byte 1 MB | MB/s | 5246 | 218393 |
| indexOf 16 B needle 1 MB | MB/s | 7214 | 223793 |
| fs write+read 4 KB | MB/s | 1499 | 1111 |
| fs write+read 1 MB | MB/s | 7295 | 5680 |
| fs readFile utf8 1 MB | MB/s | 4345 | 828.2 |
| fs stat size | us/op | 0.2 | 0.408 |
| fs readdir 32 entries | us/op | 2.796 | 3.885 |
| fs append 100x64 B | us/op | 98.61 | 108.2 |

The rows behind node on both hosts are Buffer `indexOf` (byte 20x on m1m and 42x on rtx, 16-byte needle 8.4x and 31x)
and base64 (encode 8.4x and 4.1x, decode 12x and 9.1x); `hex encode` is within 6% on m1m. The fs rows tie or lead.

## The region heap against libc — rtx, 2026-11-08

Three arms, built on rtx with three compilers, each reading its own `runtime/`: `region heap` is main `804c40e867a`
(tree `f954f3def3d`), the first main whose desktop programs allocate from the region heap; `heap off` is the same tree
with `MS_HEAP_ENABLED 0` in `runtime/allocator.h` (allocation through libc); `before the allocator` is main
`44612a83c22` (tree `a49fc6310ad`). In the io run, `nm` showed `msHeapAlloc` only in the first arm's binary. The arms ran
interleaved, six runs each, and each row keeps its best run, because the load
(26.42, 36.16, 42.43 before, 19.81, 57.91, 56.09 after) moved a five-round median by
more than the differences measured here. `heap / off` is the region heap's speed over the heap-off arm's (above 1 is
faster). Heap off matches the pre-allocator main on every row (0.97-1.08), so the column isolates the allocator.

| row | unit | region heap | heap off | before the allocator | heap / off |
|---|---|---|---|---|---|
| alloc 1 KB | us/op | 0.01 | 0.015 | 0.015 | 1.50 |
| alloc 1 MB | MB/s | 188870 | 192243 | 183424 | 0.98 |
| from string utf8 1 MB | MB/s | 47901 | 49348 | 50153 | 0.97 |
| toString utf8 1 MB | MB/s | 4600 | 4630 | 4387 | 0.99 |
| base64 encode 1 MB | MB/s | 29277 | 28833 | 29808 | 1.02 |
| base64 decode 1 MB | MB/s | 30829 | 30406 | 30690 | 1.01 |
| hex encode 1 MB | MB/s | 3104 | 3052 | 3122 | 1.02 |
| hex decode 1 MB | MB/s | 11574 | 11581 | 11767 | 1.00 |
| concat 2x512 KB | MB/s | 87939 | 87362 | 83430 | 1.01 |
| slice copy 64 KB | MB/s | 102694 | 112398 | 113216 | 0.91 |
| copyTo 64 KB | MB/s | 93766 | 118865 | 119947 | 0.79 |
| indexOf byte 1 MB | MB/s | 170612 | 216301 | 220109 | 0.79 |
| indexOf 16 B needle 1 MB | MB/s | 171057 | 222459 | 222337 | 0.77 |
| fs write+read 4 KB | MB/s | 1454 | 1466 | 1465 | 0.99 |
| fs write+read 1 MB | MB/s | 6786 | 7012 | 6930 | 0.97 |
| fs readFile utf8 1 MB | MB/s | 4214 | 4278 | 3972 | 0.98 |
| fs stat size | us/op | 0.21 | 0.212 | 0.212 | 1.01 |
| fs readdir 32 entries | us/op | 2.668 | 2.808 | 2.813 | 1.05 |
| fs append 100x64 B | us/op | 100.2 | 102.1 | 103.1 | 1.02 |

```
~/metascript/.gate-host/run-remote.sh --cores 2 --host rtx -- bash -c '
  for arm in cand noheap pre; do M=<that arm's compiler: 804c40e867a, the same tree with the heap off, 44612a83c22>
    $M build src/bench/io/bench.ms --release --output=out/io-$arm; done
  for r in 1 2 3 4 5 6; do for arm in cand noheap pre; do ./out/io-$arm | sed "s/^/$arm\t/"; done; done'
```

Why the four slower rows are slower; probes and counters were pinned to one core (`taskset -c 31`) on the same arms:

- **indexOf byte, indexOf 16 B needle (0.79, 0.77): the libc arm scans the zero page.** `scan` is `Buffer.alloc(1 MB)`
  with 16 bytes written. libc `calloc` returns fresh `mmap` pages that nothing touches, and every one of them maps the
  kernel's shared zero page, so `memchr` reads one 4 KB page from L1: L1-dcache-load-misses 0.2M against 328M, the
  same 1.968e9 instructions, 515M against 693M cycles. The region heap zeroes what it hands out, as the reference
  does (Nim `rawAlloc0` → `zeroMem`), so its pages are real and the scan runs at L2 speed. Real buffers have been
  written; the row measures an untouched one. Transparent huge pages are not involved (`madvise` mode, 0 KB
  `AnonHugePages` in both arms).
- **copyTo, slice copy (0.79, 0.91): 4K aliasing between source and destination.** Both arms copy with the same libc
  `__memmove_avx512_unaligned_erms` (95-99.9% of samples). Moving the destination of a 64 KB copy across a page gives
  the same curve in both arms: within about 64-256 bytes of the source's page offset 77-91 GB/s, farther 100-115 GB/s.
  The region heap puts every big chunk's payload at the page-aligned chunk plus a fixed header, so two big buffers
  always share a page offset, the slow end; glibc packs chunks with 16-byte headers and its offsets fall where the
  sizes put them. The reference places big chunks the same way (Nim `15dd34468` `lib/system/alloc.nim:1085-1091`,
  `addr(c.data)` of a page-aligned chunk), with no offset or colouring.

Open: spreading big-chunk payload offsets (jemalloc's `cache_oblivious` random cache-line offset, not traced yet)
would move these rows off the slow end. Placement changes no program's result, so it is not a divergence from the
reference (`~/metascript/CLAUDE.md` §Language behaviour); it waits on a trace and an A/B.

## Calloc skips memory fresh from the OS — rtx and m1m, 2026-11-08

`msHeapCalloc` now zeroes only memory that has been handed out before: a big chunk carries a `zeroed` bit (set when
its pages come from `mmap`/`VirtualAlloc`, inherited by a split, cleared on free and on every coalesce) and a small
chunk remembers whether its bump area came from such a chunk; a cell from a free list is always zeroed. The bare and
Wasm page sources reuse their storage, so they never claim zero (`MS_HEAP_FRESH_PAGES_ZERO`). Nim zeroes every
`rawAlloc0` (`15dd34468` `lib/system/alloc.nim:1115-1117`); the tracking follows mimalloc's `free_is_zero`
(`v1.8.7` `src/segment.c:621`, `v3.1.5` `src/arena.c:183-185,702`) and jemalloc's extent `zeroed` flag (`5.3.0`
`src/extent.c:145,763,1198,1281`). Every program keeps its result, so this is not a divergence. Pinned by the guard
`allocatorZeroOnlyWhenDirty` (red on the previous `allocator.c` and on a free that keeps the bit).

Two arms on one candidate compiler (tree of this change), differing only in `runtime/allocator.{c,h}` (main
`038c602e732` for `base`), interleaved best of 8; rtx pinned to one core (`taskset -c 31`). Rows that moved the same way in every run (three on m1m, four on rtx):

| host | row | cand | base | speed |
|---|---|---|---|---|
| rtx | indexOf byte 1 MB (MB/s) | 219123 | 171586 | 1.28 |
| rtx | indexOf 16 B needle 1 MB (MB/s) | 219888 | 169396 | 1.30 |
| m1m | toString utf8 1 MB (MB/s) | 1811 | 1402 | 1.29 |
| m1m | fs readFile utf8 1 MB (MB/s) | 1682 | 1322 | 1.27 |

The indexOf rows now match the libc arm above (216301 / 222459), which closes their cause. Rows that moved in one run
and not in another on the same code are left out, among them m1m `slice copy 64 KB` (0.80-1.55 across four runs) and
`alloc 1 MB` (bimodal 47-107 GB/s within one process, P-core against E-core; 75 interleaved runs gave best 107264
against 106163), rtx `array slice 10k` (0.94, then 1.00 pinned). Not measured: Windows.

## Realloc in place and spread big payloads — rtx, 2026-11-08

Two runtime changes, each keeping every program's result. Realloc copies by the block's own size, as the reference
does (Nim `15dd34468` `lib/system/alloc.nim:1329-1337`), keeps the block when the new size still fits with at most half
of it unused (mimalloc `v2.1.7` `src/alloc.c:246`), and grows a big chunk into its free right neighbour (jemalloc
`5.3.0` `src/large.c:84-128`); array growth zeroes only the tail not known to be zero (Rust `grow_zeroed`). Big payloads
start at a deterministic multiple of 64 bytes inside the chunk's slack, stride 27 over 64 slots (jemalloc
`opt_cache_oblivious`, `arena_inlines_b.h:427-450`, without its extra page), so two big buffers rarely share a page
offset. Pinned by `allocatorCoreContracts`, `allocatorZeroOnlyWhenDirty` and `allocatorThreadRegions`.

Three arms on one candidate compiler: `base` is the runtime of main `d3033574822`, `realloc` adds the first change,
`full` both. Interleaved best of 8, pinned to one core (`taskset -c 31`), load 15-22 (other gates). Rows outside
0.95-1.05 against `base`:

| row | realloc | full |
|---|---|---|
| copyTo 64 KB (MB/s) | 0.88 | 1.16 (118220; the libc arm above is 119947) |
| slice copy 64 KB (MB/s) | 1.00 | 1.16 |
| array push 10k (us/op, collections) | 1.09 | 1.11 |
| array spread 10k (us/op, collections) | — | 1.14 |
| toString utf8 1 MB (MB/s) | 0.93 | 0.93 |
| fs readFile utf8 1 MB (MB/s) | 0.93 | 0.94 |

The two utf8 rows run no realloc (`utf8String` allocates, scans and copies). The same loop alone, with the setup's
`repeat` and `fromString`, has identical instructions in all three arms (4.0840e10) and cycles 5.57-5.70e9 in each, so
the row moves with where the bench's earlier buffers leave the heap, not with a slower path. `copyTo` under `realloc`
alone (0.88) is the same placement effect, which the spread removes. Not measured: Windows; m1m runs of these arms
moved 0.8-2.3x between runs on the copy rows (P/E-core placement) and are left out.

## Remote frees in runs — rtx, 2026-11-09

A small cell freed by a thread that does not own it now waits in that thread's open run for its owner and size class,
and the run reaches the owner's shared list in one compare-and-swap with its length in its first cell (ULTRALOCK M10,
snmalloc `0.7.1` `remotecache.h`, `remoteallocator.h`); the owner counts a fetched list by run lengths instead of
visiting every cell. Every program keeps its result. Pinned then by `allocatorThreadRegions` (`remoteRuns`); runs
gave way to claimed address batches on 2026-11-14 (§Remote frees as claimed batches), pinned by `remoteBatches`.

The probe is C over the allocator source alone: one owner allocates 4M messages and hands them round-robin to F freer
threads over single-producer rings of 1024; each freer frees what its ring holds. `main` is the allocator of main
`66e6d87e608`, `runs` this change. Interleaved best of 5, cores 24-31, load 15-38 from other jobs, so only the best is
read (means moved up to 5x). ns per message, `main` → `runs`:

| size | F = 1 | F = 2 | F = 4 |
|---|---|---|---|
| 32 B | 11.6 → 4.5 | 17.4 → 10.6 | 31.4 → 11.0 |
| 256 B | 19.6 → 6.4 | 22.2 → 17.8 | 26.2 → 18.2 |
| 1 KiB | 20.5 → 13.3 | 23.8 → 18.5 | 27.6 → 19.9 |

A freer that finds its ring empty pauses 64 times before it looks again. A freer that looks again at once keeps
reading the line the owner writes for every message, and the faster it frees the more it reads: there `runs` still
wins eight rows of nine (F = 4: 34.1 → 20.5, 27.5 → 22.4, 28.4 → 23.3) and loses 32 B at F = 2 (17.4 → 18.7). Batching
the frees alone, with the owner still visiting every cell, lost 10-20% at 256 B and 1 KiB, F = 2, against such a
freer; per-thread profiles put the owner's time in visiting the fetched cells (50-56%) and the extra cost in the
owner's own ring stores. MetaScript's own consumers do not poll this way: actors run when scheduled, workers park, and
the pool's lock spins 40 rounds before it parks.

The owner's local loop (allocate and free 64 live cells, pinned to one core, best of 10) runs 1.0% fewer instructions
at 32 B and 2.8% fewer at 256 B and 1 KiB, the unread `foreignCells` count gone, at 3.34-3.38 ns against 3.38-3.54.
Not measured: m1m, Windows, and the `src/bench` program rows, which free no cell from another thread.

## Remote frees as claimed batches — rtx, 2026-11-14

A thread freeing a block it does not own now claims the block with one compare-and-swap (a small cell's second word,
a big chunk's state word) and sends only its address, in a 512-byte batch from its own region; the owner frees an
address only if the block still carries the claim, so every second free is refused whichever threads made the two
frees (ULTRALOCK M10, `allocatorThreadRegions`). Every correct program keeps its result.

The same probe as above, `main` = main `71bf722e2624` (runs), `batches` = this change, quiet rtx (load 1-2, a
whole-host window), interleaved best of 5, cores 24-31. ns per message, `main` → `batches`:

| size | F = 1 | F = 2 | F = 4 |
|---|---|---|---|
| 32 B | 3.8 → 7.8 | 9.4 → 10.9 | 10.0 → 12.7 |
| 256 B | 5.0 → 8.5 | 16.2 → 9.1 | 16.2 → 11.1 |
| 1 KiB | 12.4 → 14.6 | 16.0 → 16.3 | 17.7 → 17.2 |

With one freer the cost is the claim, a locked instruction on x86-64, and the owner putting each received block on
its own chunk's free list before it takes it again (runs handed the fetched cells out directly); with two or four
freers the freer no longer writes the cell, so its line stays with the owner. A batch of 1 KiB or 2 KiB gives 32 B at
F = 1 6.8 and 6.1 instead of 7.7 (an 8-core slot, load 1-5) and moves no other row; it stays 512 B, because a thread
freeing for many owners in turn posts part-filled batches: with a page each, `746-spawnStoredUnawaited` mapped up to
20 MB against main's 7.2 (512 B: 7.1).

The owner's own take and free of one cell in turn (`churn`, pinned, best of 5): 2.35 → 2.51 ns at 32, 256 and 1 KiB;
64 live cells: 2.20 → 2.31 at 32 B, 3.47 → 3.42 at 256 B, 3.64 → 3.58 at 1 KiB; one big chunk taken and freed in
turn: 25.1 → 26.1 ns at 8 KiB. `src/bench` collections and json rows: within 3% either way.
Not measured: m1m, Windows.

## Big takes and frees share a clock reading — rtx and m1m, 2026-11-19

A big free read the clock to stamp the chunk (`msHeapReleaseBig`) and a big take read it again while any chunk was
due (`msHeapGetBig` → `msHeapReturnOld`), so a take and free of one block from 4 KiB up paid two readings. An owner
now reads it on every loop turn and at every 64th big take or free between them (`MS_HEAP_CLOCK_EVERY`,
`msHeapClockOfBigOp`), and stamps from its last reading. A chunk freed by a thread that did neither for a while reads
that much older and can go back that much before its 10 s; `allocatorReturnsIdlePages`
(`bigOpsBetweenTurnsShareAClockReading`) pins the count of readings, the stamp and the loop turn's own reading. The
age comes from jemalloc, which runs its decay once per 1000 allocator events and not per call (5.3.0
`include/jemalloc/internal/arena_inlines_b.h` `arena_decay_ticks`, `arena_types.h` `ARENA_DECAY_NTICKS_PER_UPDATE`);
Pony returns by dirty-unit thresholds and a timer at park (`1addb14a5` `src/libponyrt/mem/POOL_ARENA.md` §Memory
return); Nim's `lib/system/alloc.nim` reads no clock, having no return by age.

One C driver over the allocator source alone takes and frees one block in turn with 64 live, 1M to 4M times. `old` is
main `2a547e1ffec` (tree `ac3e6155938`), `new` tree `f1c88687294`, `no clock` the old source with `MS_HEAP_NOW_MS()` a
constant, `Nim` 2.2.2 `alloc`/`dealloc` under `--mm:arc --threads:on -d:danger` through one more call. Medians of 11
interleaved runs, ns per take and free; rtx cores 8-15 at load 29, m1m unpinned at load 15, so read each row across,
not down:

| size | rtx old → new | rtx no clock | rtx Nim | m1m old → new | m1m no clock | m1m Nim |
|---|---|---|---|---|---|---|
| 32 B | 5.1 → 5.0 | 5.1 | 7.3 | 5.8 → 5.8 | 5.8 | 6.7 |
| 4 KiB | 33.7 → 26.6 | 26.3 | 21.5 | 26.4 → 22.2 | 20.9 | 17.8 |
| 8 KiB | 34.7 → 27.6 | 24.1 | 21.0 | 30.9 → 20.6 | 19.2 | 17.6 |
| 64 KiB | 34.0 → 26.1 | 25.0 | 20.8 | 32.0 → 21.9 | 20.3 | 21.4 |
| 1 MiB | 36.5 → 26.1 | 25.0 | 21.2 | 32.9 → 22.4 | 21.3 | 19.6 |

8 KiB blocks handed to freer threads over rings (the probe of §Remote frees in runs, a freer pausing 64 times on an
empty ring): one freer 84.6 → 74.9 on rtx (Nim 73.4) and 83.1 → 80.3 on m1m (109.2); four freers 113.8 → 105.3
(82.7) and 243.9 → 231.8 (263.8). Not measured: Windows, whose clock is `GetTickCount64`; a quiet host.

Until main `6ac62943dda` (2026-11-21) a loop turn read the clock only while something was due, and a region another
thread took over kept the last owner's reading, so a chunk freed after a quiet spell was stamped that whole spell old
and went back at the next turn. A turn with nothing due and a released region now make the next big take or free read
the clock, and every big take counts toward the 64th; `quietTurnsKeepTheNextStampFresh` was red before (a chunk freed
after 60 s of quiet turns was discarded at the next turn) and red without the release reset on Linux (drc, tsan), and
is green after on Linux (drc, tsan), Windows (drc) and macOS (drc, tsan).

## A big free that joins nothing leaves its right neighbour unwritten — 2026-11-21

A big free rewrote the right neighbour's left size (`msHeapUpdateNext`) even when it joined nothing; it now does so only
after a join (main `c76e32c10fe`). Nim's `freeBigChunk` (`15dd34468` `lib/system/alloc.nim:711-747`) writes no
neighbour at all and lets the field go stale; ours keeps it exact after every size change (split, join, grow in place,
request), which `allocatorCoreContracts` pins, a grow in place without a split included. Under an allocator that aborts
when a free that joins nothing finds a right neighbour whose left size is not its own, a candidate building itself
(g2 building g3) made 262 to 286 thousand such frees on Linux, Windows and macOS, every one exact. The write the free
dropped could also mend a chunk requested from the OS whose left neighbour `msHeapRequest` could not name (left size
0, as Nim's `requestOsChunks` leaves it); that case did not occur in those runs.

Retired instructions per take and free of one block with 64 live (macOS `time -l`, the difference between 2M and 1M
iterations, so load does not move it), Apple clang on an M3 Max; `before` is main `91cdab5d468`'s allocator, `after`
tree `1ec7fce610e`'s, `Nim` 2.2.2 as above; times are medians of 15 interleaved runs:

| size | instructions before → after | Nim | ns before → after | Nim ns |
|---|---|---|---|---|
| 4 KiB | 448 → 432 | 309 | 16.9 → 16.8 | 18.6 |
| 8 KiB | 414 → 399 | 313 | 17.2 → 15.9 | 18.3 |
| 64 KiB | 412 → 407 | 317 | 16.0 → 15.9 | 18.9 |
| 1 MiB | 422 → 406 | 323 | 17.5 → 17.2 | 18.8 |

On rtx (gcc 15.2, load 8 to 20) the same arms ran 0.5 to 1 ns faster after, at 13 to 15 ns against Nim's 11 to 13.
Tried and left: a multiply in place of the payload spread's division (no instruction or time change) and forcing the
matrix helpers inline (none). The remaining 90 instructions over Nim sit, by reading the path and not measured one by
one, in what Nim does not do: the second-free state word, the payload spread, zero tracking and the return clock.

## Against Nim's allocator — rtx and m1m, 2026-11-19

The same driver, arms linked as `runtime/allocator.c` of main `8bf51707d07`, Nim 2.2.2 as above (not the reference
commit `15dd34468`, which has no built compiler on these hosts) and libc. rtx cores 8-15 at load 13-17, medians of 7
to 9 interleaved runs, ns per block, ours / Nim.

One thread, take and free with 64 live: 32 B 3.5 / 6.5, 256 B 4.8 / 6.3, 2 KiB 5.0 / 7.0; zeroed 5.5 / 7.2, 5.6 / 7.3,
14.3 / 14.2; 1M blocks taken then freed within 5% except 256 B (32.3 / 36.7); peak RSS equal. On m1m the small rows
are within 17% either way.

Another thread frees, each freer owning a region as a pool worker does and pausing on an empty ring:

| size | one freer | two | four |
|---|---|---|---|
| 32 B | 24.0 / 15.1 | 18.1 / 26.9 | 19.7 / 41.7 |
| 256 B | 16.0 / 22.3 | 12.2 / 26.2 | 14.6 / 33.5 |
| 2 KiB | 24.7 / 24.7 | 23.6 / 27.2 | 26.8 / 36.3 |
| 8 KiB | 56.7 / 60.5 | 63.6 / 58.1 | 75.1 / 58.2 |

One freer at 32 B is the claim's price recorded in §Remote frees as claimed batches. At 8 KiB from two or four freers
the clock above is 0 to 5 ns of the gap and the rest is not separated. Apart, without the ring (best of 18 rounds):
a remote free costs 5.4 / 4.6 at 32 B and 26.8 / 11.8 at 2 KiB, where the 16 KiB cap posts a batch every 8 cells;
taking the blocks again costs 3.5 / 2.1, 16.5 / 19.7 at 256 B and 80.8 / 722.8 at 8 KiB, where Nim frees at most 20
deferred big chunks per take (`freeDeferredObjects`, `MaxSteps`) and asks the OS for the rest. A freer that polls its
ring without a pause reverses several small rows (one freer 23.5 / 17.3 at 32 B, 41.0 / 29.8 at 2 KiB); the pause
is how this runtime's consumers wait.

A freeing thread that owns no region (it never allocated) takes the shared lock for every free
(`msHeapSendAlone`), and every owner takes it before it receives (`msHeapPostAlone`). Ours without / with a region:
one freer 52.1 / 24.0, 60.6 / 16.0, 156.5 / 24.7 at 32 B, 256 B and 2 KiB; two 87.7 / 18.1, 83.2 / 12.2, 74.9 / 23.6;
four 85.5 / 19.7, 82.2 / 14.6, 144.7 / 26.8; Nim is the same with or without, a free needing nothing of the freeing
thread (`addToSharedFreeList`). Not changed: a thread the runtime did not start and that never allocates is the
only one on that path, and giving it a region on its first free, as Pony gives a thread that only frees its own
chains flushed at thread exit (POOL_ARENA.md §Owner registry, §Thread cleanup) and snmalloc 0.7.1 initialises the
allocator on a first remote free (`src/snmalloc/mem/localalloc.h` `dealloc_remote_slow`), would let it hold back up
to 16 KiB of freed blocks until it frees again or exits, where today any owner posts the shared batches (ULTRALOCK
M10). Swift takes its objects from the platform malloc (`524c8a3ac08` `stdlib/public/runtime/Heap.cpp`
`swift_slowAlloc`); the libc arm ran 150 to 1130 ns on the ring rows.

Changed 2026-11-23: a thread now acquires a region at its first free and the shared batches of regionless threads
are gone (`msHeapSendAlone`, `msHeapPostAlone` deleted), so the without-a-region rows above no longer exist; the
next section measures it.

## Against Nim's allocator at its reference commit — rtx, 2026-11-22 to 2026-11-24

The arms are compiled from source into one driver: `runtime/allocator.c` of the named commit, and Nim's allocator
from the C that Nim `15dd34468` generates, its foreign threads calling `setupForeignThreadGc` (without it they
crash, and with it each has a region). rtx, arms interleaved in one call, ns per block. Raw output, drivers and
scripts: `~/metascript/.wt/runtime-allocator.probes/parity1122/` (`p4.out`, `p7.out`, `p8.out`, `trace2.md`,
`trace6.md`, `trace7.md`); a row of one run is never compared with a row of another.

What changed on 2026-11-23 (`9ae29790768`), before / after / Nim, load 6, medians of 5 (`p4.out`): a region at a
thread's first free, an emptied small chunk left on its class list and queued for the timed return instead of
shelved at the free, the owner's receive freeing a batch in runs of one chunk, an all-free chunk of cells of 128 B
or more bumping again. Four freers on one owner's blocks, each without a region before: 32 B 79.4 / 17.7 / 37.3,
2 KiB 128.5 / 22.2 / 31.5. A remote free from a thread that never allocated: 15.0 / 5.5 / 4.4 at 32 B,
35.5 / 20.7 / 12.7 at 2 KiB. The owner's take after remote frees at 2 KiB: 42.3 / 18.8 / 22.5. The compiler emitting
itself: 32.92 s after against 32.89 s before, peak RSS 5301 MB both.

Where it stands, main (`runtime/allocator.c` of `958d802af3d`) / with the two changes below / Nim, 6 cores at load 5 to 12, medians of 7
(`p7.out`):

| row | 32 B | 256 B | 2 KiB |
|---|---|---|---|
| one thread, take and free with 64 live | 2.97 / 3.01 / 3.08 | 3.83 / 3.47 / 3.50 | 4.21 / 4.39 / 3.91 |
| one thread, 1M taken then freed | 6.36 / 6.04 / 5.75 | 26.95 / 27.19 / 26.87 | 198.9 / 201.5 / 201.6 |
| a free by another thread | 5.42 / 4.83 / 4.29 | 11.30 / 10.52 / 7.47 | 18.77 / 18.75 / 11.39 |
| the owner's take after those frees | 3.27 / 3.19 / 1.98 | 9.05 / 9.58 / 17.05 | 17.16 / 19.20 / 21.47 |
| the owner's own free, 1M in order | 1.52 / 1.52 / 1.37 | 10.15 / 10.64 / 5.53 | 13.66 / 14.75 / 9.79 |
| four freers, a ring each | 17.12 / 18.60 / 34.84 | 19.06 / 16.30 / 32.23 | 24.30 / 23.50 / 32.14 |

One thread with 64 live at the other sizes: 64 B 3.99 / 3.64 / 3.42, 128 B 4.29 / 4.14 / 3.42, 192 B
4.58 / 3.98 / 3.39, 512 B 4.04 / 3.76 / 3.49, 1 KiB 3.95 / 3.79 / 3.44, 64 KiB 14.84 / 14.40 / 15.46 (minima
13.46 / 13.46 / 10.75). Memory: 200,000 blocks of 2 KiB taken and freed, then as many of 256 B, peak at
784 / 784 / 836 MB; four freers on a producer (21 repeats, `p8.out`) 24.3 / 23.2 / 31.7 ns and a 4.1 / 4.3 / 5.9 MB
peak.

The two changes of that table keep every program's result. A small chunk that regains room is linked behind its
class's head chunk instead of in front of it: with the live blocks spanning more than one chunk, each free used to
relist the full chunk and the next take to fill and unlink it again, 4,128,708 relists in 4.19M operations at 64 B
against 1 with 16 live (`trace6.md`); behind the head the count falls 98%. A remote free appends to its open batch
inline when that needs no post. The slowest take over 400,000 stale queue entries and the slowest timed return
looked heavier with them in 11 repeats; counters of every list, queue, carve and OS request are identical in both
arms and 41 repeats give the same tails (`p8.out`), so that was host load.

A burst's pages went back late between 2026-11-23 and this change. With emptied chunks queued and moved at most
16384 a turn, only the first turn's chunks took the first 10 s stamp and the rest waited a whole further generation.
200,000 blocks of 2 KiB freed at once, resident MB at 10 / 12 / 16 / 23 / 30 s after the frees, the loop calling
`msHeapIdleWaitMs` and `msHeapReturnUnused` as the dispatcher does (`m3curve.out`, oci-u, two runs alike): before
2026-11-23 785 / 4 / 4 / 4 / 4; main 785 / 721 / 721 / 4 / 4 (64 MB at second 11, the rest at 22); with chunks
moved in the same clock second sharing that second's stamp 785 / 4 / 4 / 4 / 4. 400,000 blocks of 256 B: 109 / 5,
109 / 45 until second 22, 109 / 5 at 10 / 12 s. A host that only calls `msHeapReturnUnused` every 100 ms takes more
than a second to move such a burst, so the part moved after the second turns over still waits a generation: 721 and
657 MB at 12 s in two runs, back to 4 MB by 30 s, where the allocator before 2026-11-23 drained from second 11 to
16; the mixed burst goes back at 12 s there too. Nim keeps all of it (785 and 109 MB flat for 40 s).

What stays behind Nim, and why it stays:

- A free by another thread. The claim, one compare-and-swap on the freed cell's second word after two reads of it,
  is 2.5, 4.7 and 6.0 ns at 32 B, 256 B and 2 KiB (ours 5.5 / 12.0 / 19.2, with a plain store instead 3.0 / 7.3 /
  13.2, Nim 4.4 / 7.7 / 11.7; `trace7.md`). Nim's one locked operation is on its own list head; ours is on the
  cell, which is what refuses a second free on the freeing thread (ULTRALOCK M10).
- The owner's own free in order. The load of the freed cell's mark is 2.9 of the 3.8 ns gap at 256 B
  (`trace2.md`); the mark is what refuses the owner's second free, where Nim only asserts.
- One thread at 128 B, 192 B and from 512 B up, 0.3 to 0.7 ns (256 B is level). Nim lends the freed cell to the class's active chunk
  (`alloc.nim:1143-1162`), so no list changes at all; lending measured 3.11 to 3.18 ns against Nim's 3.07 to 3.10
  at 64 B to 1 KiB. A lent cell is on another chunk's list, so a chunk's free count stops being exact, which the
  timed return of emptied chunks reads, and by reading the second-free checks, which look at the cell's own chunk,
  would miss it (not run).
- A big take or free, 64 KiB 15.3 against 11.7 (minima, `trace6.md`). Removing the countdown to the 64th
  operation's clock reading and the return check gives 12.9; both are how pages go back on time (§Big takes and
  frees share a clock reading). Two shapes that keep every reading and return where it is gained under the
  control spread. 1.3 ns is not located.
- The take at 32 B after another thread's frees, 3.19 against 1.98: 0.9 ns of it is there with no other thread
  (2.1 against 1.2 after own frees) and is not located; eight variants of the receive and of the take's layout stayed
  inside a 0.3 to 0.5 ns spread (`trace7.md` Part B, oci-u).

Not built, each measured:

- Shelving emptied chunks at the timed return by walking the class lists: the owner's take after remote frees at
  2 KiB went 40 to 18 ns, and one turn cost 6.3 to 9.4 ms at 400,000 half-free chunks (`sweep.out`).
- A chunk header of 80 bytes for the queue link: a cell lost per chunk in 18 of 252 classes (448 B 12%, 1344 B
  50%, 2016 B 100% more pages). The header stays 64 bytes.
- A freed bit per cell in the header in place of the mark load: own free 9.2 to 7.1 ns at 256 B, nothing at 2 KiB,
  64 B more a chunk.
- Claiming a remote free lazily, or through a bit in the chunk header: each reaches Nim at 256 B only, and each
  changes what the second-free refusal refuses.
- The freed state in a byte outside the cell: 15% on an own take and free.
- A 32 or 64 KiB limit on a sender's held bytes in place of 16 KiB: no gain once every thread has a region.
- Leaving a full chunk listed and skipping it at the take: 94 to 97% fewer list operations, 0.3 to 0.7 ns back,
  0.35 ns lost where nothing flipped and up to 2.0 ns at 512 B to 2 KiB (`trace6.md`).

Not measured: any Apple silicon or arm64 host for these rows; the ring with other counts of freers after
2026-11-23; why 128 B and 192 B keep more of the one-thread gap than 256 B.

## The gaps to Nim's allocator located in instructions, and the part closed — rtx and M3 Max, 2026-11-29 to 2026-11-30

The arms are compiled from source into one driver as in the section above: `runtime/allocator.c` of main
(`a425e0c2c02`), of the change (`e820752319b`) and Nim `15dd34468`. Every arm is built twice, with rtx's gcc
15.2 `-O3` and with the clang 23.1.4 msc ships under its danger flags, because the ns tables of the two sections
above were compiled with gcc only and the two compilers disagree on this code: gcc's default stack protector costs
19 to 21 instructions on a big take and free and nothing under clang, and the owner's free carried a frame of ten
instructions under clang against two under gcc. Raw output, drivers and scripts:
`~/metascript/.wt/runtime-allocator.probes/gap1129/` (reports `laneA`, `laneB`, `laneC`, `fixF`; counts
`fixF2/run3.out` and `fixF2/runAll1.out`; time `time1130/x86/summary.out`, `time1130/mac/run1.out`, `run2.out`).

User-space instructions an operation, main / the change / Nim (`perf stat`, the driver's loop subtracted; the same
in every run):

| row | clang | gcc |
|---|---|---|
| take and free with 64 live, 64 B | 113.5 / 78.5 / 98.0 | 104.6 / 81.5 / 92.0 |
| the same, 1 KiB | 129.7 / 95.7 / 98.0 | 121.7 / 102.3 / 92.0 |
| the same, 64 KiB | 428.5 / 410.5 / 326.2 | 429.2 / 412.2 / 283.7 |
| the calloc row, 32 B | 145.0 / 110.0 / 118.0 | 145.0 / 101.0 / 123.0 |
| a free alone, 64 B | 60.3 / 47.3 / 40.0 | 51.4 / 48.3 / 36.0 |
| a free alone, 64 KiB | 290.7 / 285.3 / 114.6 | 281.6 / 281.6 / 105.6 |

The change keeps every program's result: over a fixed clock the hashes of every address handed out, of the zero
flags and of the occupied counts equal main's under both compilers, threads on and off, and 40 refusals compare
equal (`fixF2/run3.out`). A big take hands the cell its search found to the removal instead of mapping the size
again. The reset that lets an all-free chunk bump again runs at the free that empties the chunk, not as a test at
every take. The allocation entries take a cell inline and tail-call the slow and the big path. The owner's small
free is a straight line whose cold calls are tail calls. On Mach-O the read of the thread's region is a call, so
that free reads the chunk header ahead of it: built the other way it was up to 3 ns slower on the M3 Max than the
commit before it (`fixF2/macAB*.out`).

What stays above Nim in instructions is the price of a law, measured before the change by removing one check at a time from
main `571b497d297` (never proposals; instructions a pair):

- A big take and free, gcc / clang. Pages going back on time (ULTRALOCK M12): the countdown to the 64th operation's clock
  reading and the return check at a take 33 / 21, the countdown and the stamp at a free 20 / 21, re-arming a
  discarded chunk 13 / 21, the due test at an insert 8 / 7; together 82 / 68. The left neighbour's lookup at a free
  17 / 23: Nim overwrites the previous chunk's size at a take (`alloc.nim:773`) and so never joins left. The
  payload spread 16 / 18 (§Realloc in place and spread big payloads). The second-free test 2 / 5 (M10).
- A small free at 64 B, gcc. The bound on the cells a chunk handed out 6, the mark test 3, the size test 4, the null
  test 2, the region-at-first-free test 6 (M10), against 11.9 that Nim runs and ours does not (its fetch of shared
  cells and its foreign-cell counts at every take).

Time on rtx, with no quiet window (2026-11-30, load 18 to 24, one core, arms interleaved, 40 repeats; median ns an
operation, main / the change / Nim):

| row | clang | gcc |
|---|---|---|
| take and free with 64 live, 32 B | 5.73 / 4.45 / 7.43 | 5.20 / 4.34 / 5.79 |
| 64 B | 5.88 / 5.23 / 6.98 | 5.90 / 4.60 / 6.14 |
| 128 B | 6.07 / 5.04 / 7.01 | 5.99 / 4.73 / 6.19 |
| 192 B | 6.72 / 6.01 / 7.00 | 6.32 / 5.45 / 6.22 |
| 256 B | 5.84 / 4.86 / 6.95 | 5.56 / 4.52 / 6.21 |
| 1 KiB | 6.79 / 5.90 / 7.40 | 6.85 / 6.09 / 6.10 |
| 8 KiB | 22.63 / 21.20 / 21.77 | 24.44 / 22.13 / 21.00 |
| 64 KiB | 22.43 / 22.08 / 22.26 | 24.56 / 22.62 / 20.53 |
| a free alone, 64 B | 5.53 / 5.24 / 5.91 | 5.47 / 5.19 / 5.38 |
| a free alone, 256 B | 12.47 / 12.44 / 9.43 | 12.10 / 12.05 / 9.51 |
| a free alone, 64 KiB | 15.82 / 16.51 / 17.31 | 15.49 / 15.61 / 16.99 |

Two arms count as apart only when their 10th and 25th percentiles and their medians order the same way and the
medians differ by more than either arm's spread between those percentiles. By that rule the change is below main
at 32 B and 1 KiB under both compilers and at 128 B under clang, below Nim at 32 B under both, and above Nim in one
row, a free alone at 256 B, where it equals main (the load of the freed cell's mark, as in the section above). No
other row is apart: the host has a quiet and a contended mode, and no cell had eight quiet repeats in every arm.
The run was made once.

Apple silicon, the first numbers with Nim's allocator (M3 Max, 2026-11-30, load 25 to 85, Apple clang 21 `-O3`, two
runs of 15 repeats; minimum ns, main / the change / Nim, first run | second run; the medians reached 20 to 340 ns
and are not used):

| row | first run | second run |
|---|---|---|
| take and free with 64 live, 32 B | 13.52 / 8.97 / 12.09 | 9.65 / 8.68 / 11.22 |
| 64 B | 13.74 / 10.83 / 11.01 | 12.48 / 9.03 / 11.85 |
| 256 B | 13.30 / 9.69 / 11.17 | 10.63 / 8.32 / 8.62 |
| 1 KiB | 17.16 / 13.51 / 12.54 | 12.37 / 9.82 / 8.79 |
| 64 KiB | 33.41 / 32.93 / 39.68 | 31.35 / 29.75 / 40.45 |
| 1M taken then freed, 32 B | 18.46 / 14.73 / 12.31 | 18.20 / 15.61 / 13.17 |
| 200,000 taken then freed, 2 KiB | 894.27 / 589.56 / 350.69 | 219.35 / 231.27 / 190.95 |

The change is at or below Nim in both runs at 32 B to 256 B and at 64 KiB, above it at 1 KiB, and Nim is ahead
where blocks are taken in bulk and then freed, as at 32 B on rtx. At 8 KiB the two runs disagree. At load 11 to 19 the
day before, main against the change alone: 32 B 6.90 against 5.26, 1 KiB 8.44 against 7.47 (`fixF2/macAB7.out`).

Not measured: any of these rows on a quiet host or a second time on rtx; calloc, another thread's frees and the
rows without threads in time; instructions on macOS; Linux arm64; Windows.

## The audit's residuals closed, and each remaining gap to Nim's allocator named — rtx and M3 Max, 2026-12-02

An audit of the section above found shapes that cost instructions and keep every program's result. They landed as
two changes: main `ef8b28e0fdf` and main `c55c8904bb4` (tree `f6da99d481e3`, whose `runtime/allocator.c` is the
file measured, blob `b080f91fdfde`). The arms are compiled as above (gcc 15.2 `-O3`, the clang 23.1.4 msc ships
under its danger flags): `runtime/allocator.c` of `e820752319b`, of each change and Nim `15dd34468`. Raw
output, drivers and reports: `~/metascript/.wt/runtime-allocator.probes/audit1202/` (traces `T3` `T4` `T5` `M` `M2`
`R` `L`) and `fix1202/` (counts `small1/cnt.txt`, `big1/counts2.out`, `small2c/m1.out`, `r1.out`, `b2.out`).

User-space instructions an operation on rtx, before / first change / second change / Nim (the same in every pass):

| row | clang | gcc |
|---|---|---|
| take and free with 64 live, 64 B | 78.5 / 78.5 / 74.6 / 98.0 | 81.5 / 81.5 / 79.5 / 92.0 |
| the same, 1 KiB | 95.7 / 95.7 / 92.7 / 98.0 | 102.3 / 102.7 / 101.0 / 92.0 |
| the same, 64 KiB | 410.5 / 380.8 / 349.6 / 326.2 | 412.2 / 387.4 / 378.2 / 283.7 |
| the calloc row, 32 B | 110.0 / 110.0 / 94.0 / 118.0 | 101.0 / 101.0 / 98.0 / 123.0 |
| a free alone, 64 B | 47.3 / 47.3 / 45.3 / 40.0 | 48.3 / 48.4 / 47.4 / 36.0 |
| a free alone, 64 KiB | 284.7 / 256.7 / 244.7 / 114.6 | 281.6 / 262.1 / 259.6 / 105.6 |
| a free by another thread, 32 B | 94.2 / 67.2 / 68.2 / 23.0 | 85.2 / 67.2 / 67.2 / 23.0 |

The first change dispatches a free by another thread once instead of twice and reshapes four spots of the big
path. The second gives one zeroed object its own entry, lets a thread without a region read a sentinel handle so a
take and a free test nothing for it, inlines the big take's search and the big release into their callers in
threaded builds, and makes the small unlink load a neighbour's header before it stores into it. Two rows rise by
one instruction under clang with the second change: a take of 2048 B in bulk (52 to 53) and a free by another
thread (the sentinel). Result hashes over a fixed and a stepping clock equal the tree before under both compilers,
threads on and off (32 lines), and 180 refusals compare equal (`small2c/m1.out`). The bare object's text is equal
at `-O3` under both compilers (`small2c/b2.out`).

The unlink's load is for Apple silicon: when each chunk holds one cell (2048 to 4032 B), a take stored into a cold
neighbour header and paid about 75 ns for it; loading first takes 200,000 takes of 2048 B from 104-108 ns to
25-27 ns on the M3 Max under Apple clang (minimum of 15 repeats, two runs; Nim 27-29; `fix1202/small2/raw/`).
On rtx the same commit is not separated from the one before it on any row (`small2c/c1.out`).

What stays behind Nim, with its measured cause:

- A free by another thread (trace `R`, rtx, paired medians of 31 interleaved repeats, gcc / clang): Nim ahead by
  1.10 / 1.07 ns at 32 B, 4.65 / 4.67 at 256 B, 8.59 / 9.73 at 2 KiB. An arm that only stores the sent mark and
  refuses nothing is within 1.6 ns of Nim at every size, so the gap is the claim that refuses a second free on the
  freeing thread (ULTRALOCK M10). The 44 instructions above Nim are the handed-out bound 6, the claim 8, the size
  refusal 3, the 16 KiB bound on held bytes 4, the test for a thread without a region 4, the call 5 and the batch
  14 (gcc). Inlining the call costs the owner's own free 2 to 3 instructions under clang; asking for the cell's
  line for writing ahead of the claim is not separated under gcc and 0.5 and 2.5 ns slower under clang at 256 B
  and 2 KiB. Neither is kept.
- The owner's own free in address order at 256 B and above: the load of the freed cell's mark (trace `T3`: 50% to
  56% of the gap at 256 B; on the M3 Max 5.3 of 5.5 ns, trace `L`), the refusal of a cell already on its chunk's
  free list (M10).
- An owner whose blocks four spinning threads free (traces `T4`, `T5`, gcc, 32 B): owner cycles 101.2 against 77.9
  at the 10th percentile, ns an operation level (39.6 against 40.9). Nim's owner does no less work on the chunk
  header; its freers run 14 to 60 messages behind the owner and ours 4, so ours read the header line the owner is
  writing. A header of two lines closes it and changes how many cells a page holds, hence the order of addresses:
  not kept.
- 1,000,000 cells of 32 B taken then freed on the M3 Max (trace `L`, paired medians of 30 repeats, Apple clang /
  the bundle's clang): through the measuring shim the free phase is 3.86 / 3.92 ns behind Nim (4.82 / 5.09 in a
  run of 40 repeats), and 3.20 / 3.22 ns of that is the shim, whose free is one branch to `msHeapFree`; called
  directly ours is 0.66 / 0.70 ns behind, about 0.5 of it the mark test. A program msc builds reaches
  `msHeapFree` from 18 call sites, none of them a one-branch function. The Apple silicon bulk row of the section
  above was measured through that shim.
- A big take and free: the laws of the section above (pages going back on time, the left join, the payload
  spread), unchanged.

Not measured: Windows in time or instructions (the allocator guards of the second change ran there and on macOS,
with the verdicts of the tree before); a quiet host for any time above; a free by another thread on Apple silicon
or of a block above 4032 B; why a one-branch function ahead of `msHeapFree` costs 3 ns on the M3 Max. The shape
that keeps the owner's free-list head in the region while four threads free (trace `T5`: 72.2 to 53.8 ns a
message under gcc in the harness) is not built.

## Side by side with Nim's allocator at the arc's close — rtx quiet and M3 Max, 2026-12-05 to 2026-12-06

`runtime/allocator.c` of main `09c53ab8bdf` (tree `7410f6f2f0b3`, the file unchanged since `c55c8904bb4`) against
Nim `15dd34468`'s, compiled as above. rtx in a quiet window (load 0.98 to 2.46), 15 interleaved repeats, gcc 15.2
and the bundle clang; a cell is apart only when p10, p25 and the median order the same way and the median gap
exceeds either arm's p25-p10 spread. Raw output, drivers and scripts: `~/metascript/.wt/runtime-allocator.probes/side1205/`
(`x86/quiet.out`, `summary.out`, `report.md`; `mac/t1.txt`, `t2.txt`, `report.md`).

Medians in ns, ours / Nim:

| row | gcc | clang |
|---|---|---|
| take and free with 64 live, 16 B | 1.95 / 2.82 | 2.06 / 3.72 |
| the same, 256 B | 2.72 / 3.21 | 2.60 / 3.57 |
| the same, 2 KiB | 3.52 / 3.41 | 3.54 / 4.15 |
| the same, 64 KiB | 13.20 / 10.57 | 10.36 / 13.34 |
| classes interleaved, 8 | 2.92 / 3.31 | 3.51 / 5.12 |
| 200,000 of 2 KiB taken then freed | 190.59 / 185.59 | 188.79 / 185.50 |
| a free alone, 256 B | 7.57 / 5.83 | 7.60 / 5.75 |
| a free by another thread, 32 B / 256 B / 2 KiB | 4.80 / 4.27, 9.81 / 7.23, 17.43 / 10.90 | 4.89 / 4.47, 9.82 / 7.13, 18.03 / 10.83 |
| the owner's take after those frees, 32 B / 256 B / 2 KiB | 2.89 / 2.03, 8.71 / 15.91, 16.84 / 20.80 | 2.95 / 2.83, 8.53 / 16.06, 17.20 / 21.32 |
| four freers, a ring each, 32 B / 2 KiB | 15.32 / 37.49, 25.20 / 31.35 | 15.93 / 37.12, 23.48 / 30.88 |
| an owner feeding four freers, 32 B / 256 B | 38.09 / 39.02, 33.55 / 39.96 | 38.80 / 38.33, 33.45 / 39.99 |

Under clang ours is lower in every single-thread take and free row. A burst of 200,000 blocks of 2 KiB freed at
once is resident at 785 / 785 / 577 / 337 / 4 MB 0 / 10 / 12 / 16 / 30 s after the frees (gcc, one run); Nim
keeps 785 MB. Where ours is higher the cause is a law already measured above: the claim on a free by another
thread, the mark load on the owner's own free, pages going back on time on a big take and free, the header line
when four threads free an owner's 32 to 64 B blocks.

The 2 KiB bulk row is the cost of RT-52, the exact free count of a chunk. Page faults (200,476), `mmap` (71),
`munmap` (1), `madvise` (0) and kernel instructions are equal in both arms; the gap is in user space
(`count2048.out`, `small2048.out`, five runs each, rtx under load, so only counts and paired cycles hold):

| user space a cell, ours / Nim | instructions gcc | instructions clang | cycles clang | L1 misses clang |
|---|---|---|---|---|
| 2,000 blocks, 2,000 rounds (cache-resident) | 129.2 / 82.2 | 119.2 / 94.2 | 51.0 / 46.0 | 4.52 / 4.43 |
| 200,000 blocks, 20 rounds | 148.6 / 94.5 | 136.0 / 108.8 | 249.4 / 212.5 | 9.21 / 8.88 |

At 2 KiB a chunk holds one cell, so every free turns a full chunk into an empty one. Nim lends the freed cell to
its class's active chunk (`lib/system/alloc.nim:1150-1162`) and touches no list. Ours relists the chunk behind the
class head and queues it for the timed return, and the next take unlinks it and reads its header, a cold line once
the blocks outgrow the cache. An IBS op profile of the cache-resident run under clang puts 318 of the 359 samples
ours has above Nim in `msHeapRelistSmall` and `msHeapNoteEmptied` (ours 2,089, Nim 1,730; the take side level at
930 against 960). Lending makes the count a guess, which the timed return and the second-free refusal read, so it
stays out. The first round adds the slow path that opens each chunk (gcc calls `msHeapReturnOld` and
`msHeapReceive` there, 252 and 135 samples of the bulk run), which is why gcc's gap over the 4-round row is 86
instructions a cell against 47 cache-resident.

Not traced, by the person's decision (2026-12-06): the owner's take at 32 B after another thread's frees, +0.86
gcc and +0.12 clang here, the 0.9 ns already found without another thread in the 2026-11-22 section.

Apple silicon (M3 Max at load 11 to 21, two runs of 15; m1m never had six free cores in 95 minutes): every row
rtx also has that separates there goes the way it goes on rtx under clang; the 2 KiB bulk row does not separate (take and free 171.96 against 172.52,
Apple clang, run 1).

Not measured: a quiet Apple silicon host, Windows, instructions for the threaded rows, the burst's page curve
under clang or more than once.

## The actor send's pid lookup — rtx and m1m, 2026-11-19

A send resolves its pid through `msActorFromPidSlot`, which publishes the shell in a hazard slot and reads the
generation again, both seq_cst. On arm64 that is `stlr` and `ldar`, the same two instructions a release store and an
acquire load give on aarch64-linux, so there is no fence to drop; on x86-64 the store is an `xchg`. A probe sends 1M
messages to one actor; rtx at load 2.5, cores pinned, medians of 21 to 31 interleaved runs, ns per message, with the
seq_cst pair / with release and acquire (unsafe, the bound): same thread 25.8 / 21.7, another thread's actor
49.6 / 31.1. On an M3 Max at load 28 the two do not differ. `msMpscPush` keeps its own seq_cst exchange either way.

Not built, each measured or read:

- Hazard eras kept between lookups (Ramalhete and Correia, `HazardEras.hpp` of pramalhe/ConcurrencyFreaks, read
  2026-11-17): equal to the bound while no actor dies; with one actor created, sent to and stopped per round it
  keeps 2.4 of the bound's 13.8 ns (130.3 → 127.9), because the reference bumps the clock at every retire
  (`retire`) and clears the era after every operation (`clear`), which costs what the slot does. Keeping the era
  instead delays a stopped actor's state until every thread that looked up parks or looks up again, and Erlang/OTP
  `73ba6e0` `erts/emulator/beam/erl_thr_progress.c` makes a thread that may run long pay per lookup
  (`erts_thr_progress_unmanaged_delay__`).
- A barrier on the reaping side: `membarrier(MEMBARRIER_CMD_PRIVATE_EXPEDITED)` cost 35 ns alone and 637, 906 and
  1745 ns with one, three and seven other running threads, against 130 to 145 ns for a whole create, send and stop;
  folly drops the reader's fence on Linux only and pays the barrier per batch of retired objects
  (`folly/synchronization/AsymmetricThreadFence.h`, `HazptrDomain.h` `kThreshold`, `kSyncTimePeriod`), liburcu
  likewise (`src/urcu.c` `smp_mb_master`).
- No slot when the sender runs on the scheduler that owns the target: same thread 29.3 → 24.8 on rtx and 22.1 → 21.2
  on m1m, create, send and stop 144.9 → 137.9, another thread's actor 47.4 → 48.7. It holds only while one thread
  owns a scheduler, and scheduler 0 can have two. A second loop outside the pool aborts (`msClaimLoopThread`, corpus
  `foreignThreadAwaitFailsLoud`), but a thread the runtime did not start that creates the process's first actor
  takes id 0 in `msActorSystemInit` without opening a loop. A program whose C fixture does that, on the installed
  `eb182f146fe`, 2026-11-19: on macOS (m1m) that thread and the main thread both read `msMySchedulerID` 0 and the
  program exits 0; on Windows (d87) it aborts with exit 127 on the loop claim. The slot covers a send against such
  a second owner today. Not reproduced: damage from the two owners; Linux not run. Compiler inbox card
  `2026-11-19-a-foreign-thread-that-creates-the-first-actor-takes-scheduler-0.md` holds the program and its output.
