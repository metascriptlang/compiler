# Raiser bench baseline

A table that states no other method is one `src/bench/run.sh raiser 3` run: the median of three runs per arm, each run
itself the median of three rounds of at least 250 ms. Every row but `fib(25)` and `sha256` runs a loop of 1000
iterations, so its us/op reads as ns per iteration, loop included; `int add loop 1k` is the loop with one add.

- `raiser` is `msc run --target=raiser bench.ms` with a candidate built as it ships: `--danger`, thin LTO (`--cc=clang`
  on macOS, where the default compiler cannot link LTO).
- `c` is the same `bench.ms` on C `--release`.
- `luajit-joff`, `luajit-jon` and `lua54` run `bench.lua` under LuaJIT 2.1 `ea9eb7edb5e` (interpreter, then JIT) and
  Lua 5.4.7, built from source by `src/bench/buildLua.sh`. `bench.lua` times with `os.clock` (process CPU time), since
  Lua has no portable wall clock; `bench.ms` times with `performance.now`.

The command, from the worktree:

```
~/metascript/.gate-host/run-remote.sh <host flags> -- bash -c 'cp "$(command -v msc)" builder && \
  ./builder build src/index.ms --danger [--cc=clang] --output=msc-cand && \
  MSC=./msc-cand MSBENCH_COMMIT=<sha> src/bench/run.sh raiser 3'
```

The hosts are shared, so a table carries its load; compare a new run against the table of the same host only.

Where the arms do different work for the same row: LuaJIT numbers are doubles, so `int to float` converts nothing
there, and Lua 5.4 converts inside the add. Under `-jon`, `object alloc` is sunk by the JIT and allocates nothing.
`string concat` is a new interned (hashed) string per step in LuaJIT and in Lua 5.4 a new copied string, which is why
the Raiser leads that row. `sha256 64 KB host bridge` has no Lua twin; against `c` it measures the `uint8[]` crossing
into the host bridge, which copies the buffer.

A row reads a module-level variable only when its name says so. A first one-round run, where `field read/write`,
`array index` and `closure call` read module-level objects inside the loop, measured them at 220, 73 and 93 us/op on
rtx, against 7.5, 7.0 and 19 us/op with a local copy below. `module object read 1k` names that cost.

## rtx — AMD Ryzen 9 9950X, Linux x86_64

### 2026-12-12

Main `772177d4f6cc`, 2026-12-12. One `run-remote.sh` call per host (`--host rtx --ab --cores 8`, `--mac --host m1m --ab
--cores 8`) builds the candidate as it ships (`./builder build src/index.ms --danger`, the default bundle, thin LTO),
LuaJIT `ea9eb7edb5e` by `buildLua.sh` and the C arm (`--release`), builder msc `cb79f81ba307` (3 commits behind, none in
`std`, `runtime` or `src/raiser`), then runs three alternated rounds of raiser, c, `luajit -joff` and `luajit -jon`;
each cell is the best of the three rounds (the lowest us/op, the highest MB/s), each round itself the harness's median
of three. `lua54` was not run. `raiser / joff` divides the two best cells: below 1.00x the Raiser is ahead.
`src/bench/run.sh` misreads the three rows whose name is 28 characters or more (`struct with string returned 1k`,
`struct with string element 1k`, `struct mutated through ref 1k`): the harness prints no space before their value, so
the value is cut as `1k131.94`; these tables read those rows from the raw lines.

rtx: load 53.6 at the start (its own build beside a gate), 35.5 before the rounds, 36.3, 66.4 and 48.9 after rounds
1, 2 and 3, 40.7 at the end (32 threads); 957 s for the call. **This table is load-noisy and not a clean baseline**: the
Raiser's three rounds differ up to 18x on one row (`module variable read 1k` 8.69, 160.9 and 9.55 us/op; `fib(25)` 4077,
51277 and 7849) while LuaJIT's stay within 6% on most rows, because `bench.ms` times wall time (`performance.now`) and
`bench.lua` process CPU time (`os.clock`), so time lost to other processes counts against the Raiser and C only. The
ratios below most likely read the Raiser slower than it is; the m1m table of the same day is the one to compare against.

| row | unit | raiser | c | luajit-joff | luajit-jon | raiser / joff |
|---|---|---|---|---|---|---|
| int add loop 1k | us/op | 3.2 | 0.212 | 2.474 | 0.523 | 1.29x |
| float add loop 1k | us/op | 4.7 | 0.381 | 2.496 | 0.389 | 1.88x |
| int to float 1k | us/op | 4.566 | 0.535 | 2.567 | 0.521 | 1.78x |
| fib(25) recursion | us/op | 4077.2 | 230.327 | 2289.22 | 324 | 1.78x |
| module variable read 1k | us/op | 8.686 | 0.002 | 3.059 | 0.404 | 2.84x |
| module object read 1k | us/op | 3.795 | 0.064 | 4.853 | 0.4 | 0.78x |
| field read/write 1k | us/op | 11.4 | 0.263 | 11.956 | 0.457 | 0.95x |
| field ref store 1k | us/op | 15.563 | 0.856 | 7.817 | 2.409 | 1.99x |
| ms call 1k | us/op | 4.645 | 0.194 | 8.272 | 0.538 | 0.56x |
| closure call 1k | us/op | 27.185 | 1.874 | 10.951 | 0.594 | 2.48x |
| Math.sqrt host call 1k | us/op | 17.718 | 4.573 | 9.732 | 4.533 | 1.82x |
| user C sqrt call 1k | us/op | 32.679 | 4.54 | 38.438 | 4.642 | 0.85x |
| array push 1k | us/op | 3.507 | 0.578 | 4.336 | 1.889 | 0.81x |
| array index 1k | us/op | 4.533 | 0.202 | 4.429 | 0.427 | 1.02x |
| string concat 1k | us/op | 14.995 | 1.154 | 151.113 | 152.997 | 0.10x |
| Map set 1k | us/op | 142.839 | 3.826 | 16.308 | 2.859 | 8.76x |
| Map get 1k | us/op | 158.35 | 2.3 | 19.659 | 2.194 | 8.05x |
| object alloc 1k | us/op | 40.614 | 5 | 56.26 | 0.529 | 0.72x |
| union string tag 1k | us/op | 80.822 | 0.983 | 19.518 | 2.533 | 4.14x |
| union number tag 1k | us/op | 72.327 | 1.024 | 19.387 | 2.844 | 3.73x |
| int tag record 1k | us/op | 53.721 | 0.92 | 18.651 | 3.491 | 2.88x |
| nullable local 1k | us/op | 28.843 | 0.089 | 7.831 | 2.437 | 3.68x |
| sha256 64 KB host bridge | MB/s | 2084.92 | 2595.64 | - | - | - |
| nullable field 1k | us/op | 30.784 | 0.526 | 11.436 | 0.286 | 2.69x |
| nullable returned 1k | us/op | 54.386 | 0.089 | 12.664 | 2.404 | 4.29x |
| scalar struct returned 1k | us/op | 80.611 | 0.393 | 66.955 | 1.094 | 1.20x |
| nullable string local 1k | us/op | 28.942 | 0.535 | 8.328 | 2.464 | 3.48x |
| struct with string local 1k | us/op | 37.253 | 2.065 | 71.486 | 49.881 | 0.52x |
| struct with string passed 1k | us/op | 74.508 | 1.623 | 76.672 | 0.972 | 0.97x |
| struct with string returned 1k | us/op | 148.369 | 1.498 | 79.059 | 1.082 | 1.88x |
| struct with string field 1k | us/op | 335.219 | 6.22 | 78.111 | 30.302 | 4.29x |
| struct with string element 1k | us/op | 439.123 | 7.213 | 98.067 | 50.807 | 4.48x |
| virtual call 1k | us/op | 77.664 | 1.167 | 26.491 | 8.878 | 2.93x |
| struct mutated through ref 1k | us/op | 91.156 | 0.414 | 74.174 | 5.006 | 1.23x |
| scalar struct field 1k | us/op | 46.366 | 0.402 | 68.002 | 41.177 | 0.68x |
| scalar struct field part 1k | us/op | 4.529 | 0.207 | 10.549 | 0.573 | 0.43x |

11 of 35 rows at or past `-joff` at this load (module object read, field read/write, ms call, user C sqrt, array push,
string concat, object alloc, struct with string local and passed, scalar struct field and field part). Not compared
with 2026-11-22 (load 16): the noise above is larger than any change between the two.

### 2026-11-22

Commit `430727b2c56` (main), 2026-11-22, load 16.8 before, 16.2 after (32 threads), not a quiet window. Host flags
`--linux --host rtx --cores 16`; candidate built `--danger` (thin LTO).

| row | unit | raiser | c | luajit-joff | luajit-jon | lua54 |
|---|---|---|---|---|---|---|
| int add loop 1k | us/op | 2.222 | 0.193 | 2.295 | 0.499 | 2.208 |
| float add loop 1k | us/op | 2.628 | 0.352 | 2.278 | 0.36 | 2.33 |
| int to float 1k | us/op | 2.658 | 0.497 | 2.327 | 0.51 | 2.357 |
| fib(25) recursion | us/op | 3682.528 | 212.362 | 1764.663 | 293.269 | 2500.842 |
| module variable read 1k | us/op | 7.429 | 0.002 | 2.363 | 0.356 | 3.391 |
| module object read 1k | us/op | 4.583 | 0.049 | 3.121 | 0.361 | 3.835 |
| field read/write 1k | us/op | 7.912 | 0.238 | 8.098 | 0.418 | 11.557 |
| field ref store 1k | us/op | 9.945 | 0.829 | 5.12 | 2.268 | 6.05 |
| ms call 1k | us/op | 3.31 | 0.181 | 5.318 | 0.513 | 8.949 |
| closure call 1k | us/op | 16.699 | 0.986 | 7.243 | 0.516 | 10.7 |
| Math.sqrt host call 1k | us/op | 9.908 | 4.345 | 9.241 | 4.256 | 9.514 |
| user C sqrt call 1k | us/op | 13.363 | 4.355 | 33.315 | 4.284 | - |
| array push 1k | us/op | 2.882 | 0.619 | 4.21 | 1.168 | 5.98 |
| array index 1k | us/op | 3.93 | 0.189 | 2.886 | 0.377 | 3.371 |
| string concat 1k | us/op | 12.065 | 0.79 | 141.145 | 94.4 | 32.61 |
| Map set 1k | us/op | 214.429 | 3.725 | 12.199 | 1.799 | 4.194 |
| Map get 1k | us/op | 229.718 | 2.368 | 14.392 | 1.815 | 6.685 |
| object alloc 1k | us/op | 45.473 | 6.057 | 31.674 | 0.508 | 54.829 |
| union string tag 1k | us/op | 48.189 | 1.025 | 13.709 | 2.439 | 19.109 |
| union number tag 1k | us/op | 44.002 | 1.019 | 13.452 | 2.827 | 17.494 |
| int tag record 1k | us/op | 45.458 | 2.314 | 13.132 | 3.137 | 17.04 |
| sha256 64 KB host bridge | MB/s | 2225.993 | 2543.712 | - | - | - |

`fib(25)` and `module variable read` read high at that load. Remeasured the same hour at load 8.5-9.9, the tree's
compiler against one built from the main before it (`f4562186016`), two alternated rounds each (`msc run
--target=raiser bench.ms`): fib 2465 and 2430 us/op against 2501 and 2440; module variable read 4.38 and 4.25 against
4.62 and 4.44. So neither row regressed; at that load they sit 1.4x and 1.9x behind `-joff`. Six rows reach `-joff`
(int add, field read/write, ms call, user C sqrt, array push, string concat); furthest behind: Map set and get (18x,
16x), the three union and tag rows (3.4-3.5x), closure call (2.3x), field ref store (1.9x).

### 2026-11-13

Commit `b8cd6f4631e2` (main), builder msc `1b493b622aca`, 2026-11-13, load 11.1 before, 4.9 after (32 threads). Host
flags `--linux --host rtx --cores 16`; candidate built `--danger --cc=clang --passC=-g --passL=-g` (thin LTO).

| row | unit | raiser | c | luajit-joff | luajit-jon | lua54 |
|---|---|---|---|---|---|---|
| int add loop 1k | us/op | 2.285 | 0.188 | 2.21 | 0.475 | 2.188 |
| float add loop 1k | us/op | 2.683 | 0.339 | 2.227 | 0.349 | 2.249 |
| int to float 1k | us/op | 3.215 | 0.474 | 2.206 | 0.48 | 2.248 |
| fib(25) recursion | us/op | 2516.141 | 199.788 | 1684.635 | 268.442 | 2317.336 |
| module variable read 1k | us/op | 4.137 | 0.002 | 2.237 | 0.35 | 2.637 |
| module object read 1k | us/op | 4.845 | 0.099 | 3.114 | 0.347 | 3.82 |
| field read/write 1k | us/op | 7.693 | 0.198 | 7.71 | 0.404 | 11.754 |
| ms call 1k | us/op | 3.208 | 0.177 | 5.309 | 0.496 | 8.914 |
| closure call 1k | us/op | 16.065 | 0.924 | 6.682 | 0.491 | 10.141 |
| Math.sqrt host call 1k | us/op | 9.533 | 4.136 | 8.797 | 4.128 | 9.36 |
| user C sqrt call 1k | us/op | 12.827 | 4.072 | 31.19 | 4.139 | - |
| array push 1k | us/op | 2.991 | 0.511 | 3.666 | 1.081 | 5.242 |
| array index 1k | us/op | 3.761 | 0.194 | 2.738 | 0.355 | 3.32 |
| string concat 1k | us/op | 11.543 | 0.967 | 133.474 | 90.357 | 32.499 |
| Map set 1k | us/op | 286.361 | 3.069 | 11.431 | 1.656 | 3.996 |
| Map get 1k | us/op | 230.816 | 2.168 | 13.399 | 1.726 | 6.404 |
| object alloc 1k | us/op | 51.658 | 3.679 | 29.227 | 0.486 | 53.198 |
| union string tag 1k | us/op | 52.974 | 1.049 | 13.016 | 2.261 | 18.481 |
| union number tag 1k | us/op | 44.51 | 0.906 | 12.702 | 2.528 | 17.131 |
| int tag record 1k | us/op | 43.161 | 1.064 | 12.089 | 2.962 | 16.535 |
| sha256 64 KB host bridge | MB/s | 2658.575 | 2692.286 | - | - | - |

Against the 2026-11-08 table (`25e95678cd3`): module variable read 7.87 → 4.14 (module TDZ guard), Math.sqrt 22.7 → 9.53
and user C sqrt 25.6 → 12.8 (in-place host call); other rows within 10%, except `int to float` 2.64 → 3.22, one
run, not rechecked. Six of 20 rows reach `-joff` as before (field read/write, ms call, user C sqrt, array push, string
concat, int add at 1.03x).

### Where each row's gap comes from

Instructions per iteration, on main `25e95678cd3` (the 2026-11-08 table): Raiser counted at run time (a per-opcode counter applied to a probe
build only, each row's program run with and without the row, divided by 1000), LuaJIT read from `luajit -bl
bench.lua`. One plain instruction costs about 1.1 ns on both sides, so a row at parity runs as many instructions as
LuaJIT and a row behind runs more of them or dearer ones.

| row | Raiser | LuaJIT | what the extra is |
|---|---|---|---|
| int add, field read/write | 2, 8 | 2, 8 | none: parity |
| float add, int to float | 3 | 2 | a loop-invariant constant reloaded; the int conversion LuaJIT does not need |
| module variable / object read | 6 / 7 | 3 / 4 | a TDZ guard (LoadGlobal, BTruthy, two Jump) inside the loop; gone since `5a5d1a68eaf` (a binding is guarded only when a routine entered before its declaration reads it): 7.97 → 4.00 and 8.95 → 4.83 us/op on rtx, one low-load round (load 11 → 8), LuaJIT -joff 2.27 / 3.01 |
| fib(25), per call | 4.5 | 7.5 | fewer instructions: CallDirect+Ret costs about 7.7 ns against about 2 |
| closure call | 7 | 8 | CallClosureTyped about 10 ns |
| Math.sqrt | 5 | 5 | CallHost about 18 ns; LuaJIT runs `math.sqrt` as a fast function |
| object alloc | 18 | 6 | constructor not inlined; Try/Finally around each iteration, a constructor being assumed to raise |
| union / tag rows | 25–29 | ~13 | the `for of` element was an owned copy (RcInc, MoveR, WasMoved, Try/Finally/RcDec per element); a cursor since `b275ad7da4f`, the loop 18 → 10 instructions per element, but the rows moved only 3–6% (int tag 47.3 → 44.5 us/op, rtx): what remains is the call to `area` and its body |
| Map get / set | 94 / 102 | 6 / 3 | the std Map runs as bytecode across 6–8 routines; LuaJIT runs one table instruction in C |

The ns costs of the call opcodes are differences between rows, not measured in isolation. Not measured: m1m.

## m1m — Apple M1 Pro, macOS arm64

### 2026-12-12

Same method and tip as the rtx table of 2026-12-12. m1m: load 12.2 at the start (its own build), 10.7 before the rounds,
12.0, 12.6 and 16.3 after rounds 1, 2 and 3, 13.2 at the end (8 cores); 722 s for the call. The Raiser's rounds agree
within 5% on 25 of 36 rows; round 2 read 18-29% slower on the first five rows (`int add` 4.005, 5.09, 4.031 us/op;
`fib(25)` 4000, 5173, 4004), and the best of three drops it.

| row | unit | raiser | c | luajit-joff | luajit-jon | raiser / joff |
|---|---|---|---|---|---|---|
| int add loop 1k | us/op | 4.005 | 0.329 | 6.018 | 0.34 | 0.67x |
| float add loop 1k | us/op | 4.805 | 0.826 | 6.256 | 0.901 | 0.77x |
| int to float 1k | us/op | 4.631 | 0.848 | 5.975 | 0.339 | 0.78x |
| fib(25) recursion | us/op | 3999.91 | 292.127 | 3090.38 | 504.023 | 1.29x |
| module variable read 1k | us/op | 7.041 | 0.004 | 6.371 | 0.336 | 1.11x |
| module object read 1k | us/op | 4.742 | 0.332 | 7.348 | 0.361 | 0.65x |
| field read/write 1k | us/op | 9.649 | 0.332 | 14.197 | 0.572 | 0.68x |
| field ref store 1k | us/op | 15.929 | 2.765 | 20.557 | 1.668 | 0.77x |
| ms call 1k | us/op | 4.851 | 0.33 | 10.167 | 0.495 | 0.48x |
| closure call 1k | us/op | 23.478 | 1.302 | 11.114 | 0.583 | 2.11x |
| Math.sqrt host call 1k | us/op | 15.926 | 4.93 | 11.34 | 4.951 | 1.40x |
| user C sqrt call 1k | us/op | 29.143 | 4.93 | 36.305 | 5.008 | 0.80x |
| array push 1k | us/op | 4.995 | 1.098 | 8.508 | 1.566 | 0.59x |
| array index 1k | us/op | 4.992 | 0.486 | 7.248 | 0.589 | 0.69x |
| string concat 1k | us/op | 19.932 | 2.505 | 170.444 | 44.695 | 0.12x |
| Map set 1k | us/op | 105.487 | 6.538 | 14.398 | 2.039 | 7.33x |
| Map get 1k | us/op | 134.527 | 3.959 | 29.638 | 2.4 | 4.54x |
| object alloc 1k | us/op | 45.787 | 6.104 | 46.184 | 0.355 | 0.99x |
| union string tag 1k | us/op | 67.713 | 2.383 | 31.261 | 4.573 | 2.17x |
| union number tag 1k | us/op | 63.169 | 1.846 | 31.978 | 4.822 | 1.98x |
| int tag record 1k | us/op | 61.337 | 1.192 | 31.464 | 4.934 | 1.95x |
| nullable local 1k | us/op | 33.643 | 0.645 | 25.749 | 1.63 | 1.31x |
| sha256 64 KB host bridge | MB/s | 1999.29 | 2391.62 | - | - | - |
| nullable field 1k | us/op | 40.949 | 0.647 | 33.042 | 0.436 | 1.24x |
| nullable returned 1k | us/op | 46.794 | 0.646 | 34.623 | 1.634 | 1.35x |
| scalar struct returned 1k | us/op | 59.942 | 0.637 | 58.887 | 0.676 | 1.02x |
| nullable string local 1k | us/op | 26.464 | 0.966 | 26.049 | 1.671 | 1.02x |
| struct with string local 1k | us/op | 32.352 | 2.574 | 55.777 | 37.347 | 0.58x |
| struct with string passed 1k | us/op | 57.499 | 2.257 | 62.319 | 1.226 | 0.92x |
| struct with string returned 1k | us/op | 126.057 | 2.258 | 63.58 | 1.012 | 1.98x |
| struct with string field 1k | us/op | 376.253 | 2.569 | 59.967 | 37.816 | 6.27x |
| struct with string element 1k | us/op | 381.569 | 2.893 | 70.208 | 38.792 | 5.43x |
| virtual call 1k | us/op | 97.746 | 2.124 | 36.307 | 9.116 | 2.69x |
| struct mutated through ref 1k | us/op | 74.912 | 0.618 | 62.983 | 2.979 | 1.19x |
| scalar struct field 1k | us/op | 38.533 | 0.794 | 54.681 | 36.946 | 0.70x |
| scalar struct field part 1k | us/op | 5.369 | 0.323 | 12.05 | 0.487 | 0.45x |

16 of 35 rows at or past `-joff`: int add, float add, int to float, module object read, field read/write, field ref store,
ms call, user C sqrt, array push, array index, string concat, object alloc (0.99x), struct with string local and passed,
scalar struct field and field part. Furthest behind: Map set (7.3x), struct with string field (6.3x) and element (5.4x),
Map get (4.5x), virtual call (2.7x), union string tag (2.2x), closure call (2.1x), union number tag, struct with string
returned and int tag record (2.0x). Against `-jon` only string concat and struct with string local lead.

Against 2026-11-30 (main `f092ec8e44b` plus spine step 7.1, load 15-19 at the start), where `-joff` reads within 5% of
then on each row named here: Map set 287 -> 105 us/op and Map get 342 -> 135. Slower than then, in all three rounds:
user C sqrt call 19.9 -> 29.1, field ref store 12.2 -> 15.9, module variable read 4.98 -> 7.04 (now behind `-joff`,
1.11x), object alloc 39.7 -> 45.8, fib(25) 3620 -> 4000. Not bisected and not A/B'd against a control in one call, so
these are leads, not measured regressions.

### 2026-11-30

Main `f092ec8e44b` plus spine step 7.1 (since landed as `4776bd34cf2`), without the Map callbacks of `cb1e6261e17`; candidate built `--danger` (thin LTO) on m1m by `run-remote.sh --mac --host m1m`, two calls on the same tree, each two alternated rounds of raiser, c (`--release`), LuaJIT `-joff` and `-jon`; the table holds the best of the four rounds per arm. Load 18.9 and 15.4 at the start of each call (its own compiler build), 5.1 and 4.9 after. The two calls agree to within 3% on every row.

| row | unit | raiser | c | luajit-joff | luajit-jon |
|---|---|---|---|---|---|
| int add loop 1k | us/op | 3.814 | 0.319 | 5.89 | 0.328 |
| float add loop 1k | us/op | 4.499 | 0.801 | 6.121 | 0.869 |
| int to float 1k | us/op | 4.322 | 0.823 | 5.891 | 0.327 |
| fib(25) recursion | us/op | 3619.723 | 283.234 | 3015.47 | 469.933 |
| module variable read 1k | us/op | 4.976 | 0.003 | 6.263 | 0.324 |
| module object read 1k | us/op | 4.473 | 0.32 | 7.128 | 0.348 |
| field read/write 1k | us/op | 9.219 | 0.322 | 13.896 | 0.535 |
| field ref store 1k | us/op | 12.196 | 2.68 | 20.483 | 1.596 |
| ms call 1k | us/op | 4.615 | 0.319 | 9.931 | 0.478 |
| closure call 1k | us/op | 22.088 | 1.262 | 10.754 | 0.559 |
| Math.sqrt host call 1k | us/op | 14.457 | 4.785 | 10.947 | 4.787 |
| user C sqrt call 1k | us/op | 19.877 | 4.784 | 34.823 | 4.851 |
| array push 1k | us/op | 4.862 | 1.072 | 8.076 | 1.532 |
| array index 1k | us/op | 4.584 | 0.472 | 7.037 | 0.567 |
| string concat 1k | us/op | 18.967 | 2.282 | 197.183 | 42.42 |
| Map set 1k | us/op | 286.668 | 6.399 | 13.956 | 1.961 |
| Map get 1k | us/op | 341.599 | 3.738 | 28.37 | 2.308 |
| object alloc 1k | us/op | 39.718 | 9.364 | 44.149 | 0.342 |
| union string tag 1k | us/op | 65.123 | 2.725 | 29.586 | 4.549 |
| union number tag 1k | us/op | 59.887 | 2.285 | 29.882 | 4.726 |
| int tag record 1k | us/op | 58.033 | 1.484 | 26.532 | 4.779 |
| sha256 64 KB host bridge | MB/s | 2048.744 | 2429.233 | - | - |

13 of 21 rows at or past `-joff` (11 of 20 on 2026-11-13). Since 11-13: object alloc 76.2 -> 39.7 us (past `-joff` 44.3); `field ref store` is a new row and passes. Behind `-joff`: Map set and get (before the Map callbacks), the three union and tag rows (2.0-2.2x), closure call (2.1x), Math.sqrt host call (1.3x), fib(25) (1.2x). Against `-jon` every row but string concat is behind. Apps on the same candidate: rowsEl 3576 ms (17.3x its C), haro 3867 ms (33.1x its C).

### 2026-11-13

Commit `b8cd6f4631e2` (main), builder msc `1b493b622aca`, 2026-11-13, load 15.3 before, 9.1 after (8 cores): loaded,
so `-joff` itself reads slower than on 11-04. Host flags `--mac --cores 8`, `--cc=clang` on the candidate build. Lua 5.4
did not build on the host.

| row | unit | raiser | c | luajit-joff | luajit-jon | lua54 |
|---|---|---|---|---|---|---|
| int add loop 1k | us/op | 4.067 | 0.321 | 6.074 | 0.338 | - |
| float add loop 1k | us/op | 4.947 | 0.814 | 6.312 | 0.897 | - |
| int to float 1k | us/op | 4.556 | 0.829 | 6.076 | 0.337 | - |
| fib(25) recursion | us/op | 3745.463 | 290.015 | 3105.165 | 495.117 | - |
| module variable read 1k | us/op | 4.693 | 0.003 | 6.449 | 0.337 | - |
| module object read 1k | us/op | 5.563 | 0.321 | 7.343 | 0.363 | - |
| field read/write 1k | us/op | 9.149 | 0.329 | 14.529 | 0.571 | - |
| ms call 1k | us/op | 4.828 | 0.33 | 10.232 | 0.496 | - |
| closure call 1k | us/op | 22.94 | 1.305 | 11.083 | 0.607 | - |
| Math.sqrt host call 1k | us/op | 12.975 | 4.961 | 11.295 | 5.053 | - |
| user C sqrt call 1k | us/op | 17.396 | 4.829 | 35.943 | 5.015 | - |
| array push 1k | us/op | 5.097 | 1.101 | 8.328 | 1.584 | - |
| array index 1k | us/op | 4.795 | 0.487 | 7.325 | 0.591 | - |
| string concat 1k | us/op | 16.194 | 2.325 | 208.11 | 46.106 | - |
| Map set 1k | us/op | 415.66 | 6.484 | 14.432 | 2.051 | - |
| Map get 1k | us/op | 359.968 | 3.864 | 29.356 | 2.407 | - |
| object alloc 1k | us/op | 76.169 | 7.952 | 45.738 | 0.359 | - |
| union string tag 1k | us/op | 72.661 | 3.138 | 30.585 | 4.736 | - |
| union number tag 1k | us/op | 62.647 | 2.679 | 30.82 | 4.885 | - |
| int tag record 1k | us/op | 60.396 | 1.513 | 27.149 | 5.028 | - |
| sha256 64 KB host bridge | MB/s | 2368.275 | 2364.225 | - | - | - |

Against 2026-11-04 (`1b4eafd7173`): Map set 817 → 416 and get 842 → 360, module object read 78.3 → 5.56, ms call
24.0 → 4.83, Math.sqrt 92.7 → 13.0, sha256 bridge 316 → 2368 MB/s. Furthest from `-joff`: Map set (29x), Map get
(12x), int tag record, union string tag and union number tag (2.0-2.4x), closure call (2.1x), object alloc (1.7x).

## wasm — the Raiser inside the compiler built to wasm

`src/bench/raiser/wasm/run.sh 3` builds this tree's compiler with `--os=emcc --danger` and runs it under node
(`--experimental-wasm-jspi`) as `run --target=raiser`; the C arm is the same program built by emcc `--danger`, and the
native Raiser arm runs in the same call. It ends with rowsEl and haro on all three arms.

### 2026-12-12: the wasm compiler does not build on main

Main `772177d4f6cc`, rtx (`run-remote.sh --linux-kernel emsdk --cores 8`, load 38.8 at the start), builder msc
`cb79f81ba307`, whose std is the tree's (no std, runtime or `src/raiser` change between the two). The `--os=emcc` build
of `src/index.ms` stops in the checker, so no row ran, rowsEl and haro included (paths cut to the std tree):

```
error: implicit uint64 → CSize conversion narrows — the constant is typed uint64, so its type decides, not its value 4096; write an explicit 'as CSize'
  --> std/io/index.cms:127:30
error: implicit uint64 → CSize conversion in 'copyBytes' arg 2 narrows — write an explicit 'as CSize'
  --> std/compress/zip.cms:103:99
error: implicit uint64 → CSize conversion in 'readerInitMem' arg 2 narrows — write an explicit 'as CSize'
  --> std/compress/zip.cms:104:106
error: implicit uint64 → CSize conversion in 'writerAddMem' arg 3 narrows — write an explicit 'as CSize'
  --> std/compress/zip.cms:200:60
error: 4 type error(s) found, stopping before codegen
```

Each site writes a value cast `as uint64` into a `CSize` slot (a local at `std/io`, a parameter at `zip.cms`), and
`CSize` is 32 bits on wasm32, so the conversion narrows on that target only. Not bisected. So whether rowsEl now runs on
the wasm Raiser, after the register file stopped reserving its deepest stack up front (`07c37383f11`: 1024 slots, grown
by segments), is not measured yet.

### 2026-12-12: rowsEl and haro run on the wasm Raiser

`1a6258c21355` writes the four sites `as CSize`. On its tree (rtx, `run-remote.sh --linux-kernel emsdk --cores 8`, load
not recorded; the wasm compiler built by a native candidate of the same tree, because the host `msc` reads its installed
std), `msc build src/index.ms --os=emcc --danger` took 727 s and the apps ran under node `--experimental-wasm-jspi` as
`run --target=raiser --danger`, one run each:

```
wasm compiler build rc=0 in 727 s
wasm raiser rowsEl rc=0 wall 13 s: rows iter=20 ms=6933 check=903171
wasm raiser haro rc=0 wall 9 s: haro iter=40 ms=5419 check=45922760
```

rowsEl now runs on the wasm Raiser, checksum equal to C. One run on a loaded host: compare with a native arm measured in
the same call before reading a ratio; the micro rows of this section were not rerun.

### 2026-11-22

Commit `430727b2c56`, on this Mac (M3 Max, no remote Mac free), load 7.9 before, 12.9 after: compare the ratio of the two
Raiser arms, not the numbers with other tables. node v24.1.0, emcc 5.0.5.

| row | unit | raiser wasm | c wasm | raiser native | wasm / native |
|---|---|---|---|---|---|
| int add loop 1k | us/op | 7.505 | 0.003 | 3.048 | 2.5x |
| float add loop 1k | us/op | 11.991 | 0.828 | 2.388 | 5.0x |
| int to float 1k | us/op | 10.07 | 0.929 | 2.404 | 4.2x |
| fib(25) recursion | us/op | 8155.05 | 334.53 | 2739.85 | 3.0x |
| module variable read 1k | us/op | 14.639 | 0.003 | 4.432 | 3.3x |
| module object read 1k | us/op | 14.464 | 0.003 | 2.639 | 5.5x |
| field read/write 1k | us/op | 41.313 | 0.003 | 11.538 | 3.6x |
| field ref store 1k | us/op | 50.133 | 1.549 | 11.747 | 4.3x |
| ms call 1k | us/op | 11.648 | 0.002 | 2.907 | 4.0x |
| closure call 1k | us/op | 59.23 | 2.356 | 17.232 | 3.4x |
| Math.sqrt host call 1k | us/op | 41.683 | 5.118 | 13.034 | 3.2x |
| array push 1k | us/op | 12.174 | 1.398 | 3.892 | 3.1x |
| array index 1k | us/op | 16.209 | 0.281 | 4.457 | 3.6x |
| string concat 1k | us/op | 30.908 | 2.089 | 14.677 | 2.1x |
| Map set 1k | us/op | 877.336 | 11.033 | 325.372 | 2.7x |
| Map get 1k | us/op | 809.397 | 8.162 | 406.635 | 2.0x |
| object alloc 1k | us/op | 149.819 | 5.6 | 65.996 | 2.3x |
| union string tag 1k | us/op | 165.653 | 3.743 | 70.568 | 2.3x |
| union number tag 1k | us/op | 178.01 | 3.114 | 58.698 | 3.0x |
| int tag record 1k | us/op | 195.296 | 2.637 | 51.942 | 3.8x |
| sha256 64 KB host bridge | MB/s | 254.483 | 328.836 | 1670.181 | 6.6x slower |
| haro | ms | 6611 | 594 | 4059 | 1.6x |

A c-wasm cell of 0.002-0.003 us/op is a loop emcc removed. `user C sqrt call 1k` has no wasm Raiser arm: the Raiser
builds a program's own C bridges by spawning a C compiler, which a wasm process cannot (`spawnSync … ENOSYS`). At this
commit rowsEl did not run on the wasm Raiser (`internal: the host refused 99907776 bytes of VM memory` from
`reserveSlots`): each register file then reserved (MAX_CALL_DEPTH + 2) * 2 * the widest frame up front, about 100 MB,
which wasm32 commits. `07c37383f11` removed that reservation; a run after it is the open item of 2026-12-12.

## App-shaped rows

`apps/` holds two real programs with the modules they import, copied from neon `1973f212` and haro `3dc0935`:
`rowsEl` drives Neon's reactive core on its mock host (a keyed list of 1000 rows: create, update every 10th label,
select, swap, remove, append, clear; 20 iterations), and `haro` drives Haro's workspace model (splits, focus, resize,
a layout after each step) plus `urlSpans` over 2000 terminal lines (40 iterations). Each prints its own timer and a
checksum; `MSC=<candidate> apps/run.sh 3` builds C `--danger`, runs both arms and refuses a checksum that differs.
The Raiser time excludes its front end, which is about 19% of a run's wall time on both programs.

Main `772177d4f6cc`, 2026-12-12, `apps/run.sh 3` (median of three runs) in the same call as that day's micro table, on
its candidate; checksums equal on both arms and hosts (rowsEl `check=903171`, haro `check=45922760`):

| host | rowsEl c ms | rowsEl raiser ms | ratio | haro c ms | haro raiser ms | ratio |
|---|---|---|---|---|---|---|
| m1m, load 16.3 before, 13.2 after | 225 | 3883 | 17.3x | 121 | 3823 | 31.6x |
| rtx, load 48.9 before, 40.7 after | 493 | 5662 | 11.5x | 154 | 3512 | 22.8x |

The rtx row is load-noisy: its rowsEl C arm reads 493 ms against 135 ms in the quiet windows below, so its low ratios
come from a slowed C arm, not a faster Raiser. On m1m against 2026-11-30: rowsEl 3576 -> 3883 ms (17.3x both), haro
3867 -> 3823 ms (33.1x -> 31.6x).

Main `b8cd6f4631e2`, 2026-11-13, median of three runs:

| host | rowsEl c ms | rowsEl raiser ms | ratio | haro c ms | haro raiser ms | ratio |
|---|---|---|---|---|---|---|
| rtx, load 4-11 | 185 | 5893 | 32x | 96 | 5107 | 53x |
| m1m, load 15-21 | 279 | 7642 | 27x | 152 | 7770 | 51x |

Against the 2026-11-04 profile (`56ad1fdf80f`, rtx): rowsEl 32x → 32x, haro 88x → 53x. A run at load 23-26 on rtx
read 21x and 50x, its C arm slowed more than the Raiser: compare ratios at similar load only.

Where the Raiser's run time goes on rtx (LD_PRELOAD SIGPROF sampler, about 1 ms of CPU per sample, 6185 and 4927
run-time samples; categories by opcode arm and function):

| category | rowsEl | haro |
|---|---|---|
| alloc and counts (`allocBlock`, `findRegion`, `writeRef`, `rcDecIsLast`, RcDec, WasMoved) | 33.3% | 15.6% |
| fast dispatch (loop head, indirect jumps) | 12.4% | 17.3% |
| slow-path bridge and boxed register access (`writeAbs`, `setRegConform`, `getDyn`) | 9.5% | 15.8% |
| calls and returns (CallDirect, Ret, `leaveFrame`, safepoints) | 10.1% | 9.2% |
| moves, constants, conversions | 4.8% | 9.8% |
| field and global reads and writes | 7.0% | 4.7% |
| array ops | 6.1% | 5.9% |
| strings | 0.3% | 4.7% |
| cycle collector | 2.4% | 0.1% |

The slow-path bridge fell from 26-36% (11-04) since RcInc, RcDec and WasMoved run in the dispatch loop; allocation and
counts now lead rowsEl, and on haro the boxed register path is what remains of the bridge.

### Counted: what each app row executes against C

Per run of each program on rtx, 2026-11-13. Raiser counts come from a probe build of tree `d31a173a7b37` (an opcode
counter at the dispatch loop head and a counter in `allocBlock`, applied to a copy of the tree); C counts from
`--passC=-DMS_DRC_STAT` with `MS_DRC_STAT=<file>`. C's DRC counters cover ref cells, not string payloads, so the
allocation rows compare cells only on rowsEl, where strings are few.

| | rowsEl raiser | rowsEl c | haro raiser | haro c |
|---|---|---|---|---|
| instructions | 1.67G | - | 2.44G | - |
| RcInc + RcDec | 221M | 38M | 208M | 1.4M |
| VM block or cell allocations | 13.9M | 2.9M | 17.5M | 0.09M |
| Try + Finally + FinallyEnd | 44M | - | 207M | - |

Before `c644004eed43`, 7.7M of rowsEl's allocations were boxes holding the address of a `Ret` that left a Try/Finally
the analyzer puts around a local's cleanup; that commit and `a974c44d0850` (the finally run inline before the `Ret`)
took rowsEl to 6.3M allocations and haro to 15.7M, at the same instruction count. Wall time of the two together, a
quiet rtx window (load 2-3), five interleaved rounds of LTO candidates, control = tree `01d71ae1f5a9` with both diffs
reversed: rowsEl 5253 → 5066 ms (-3.6%), haro 5034 → 4898 ms (-2.7%), lower in every round. So halving the
allocations bought about 4%: the "alloc and counts" share of the profile above is mostly the count operations and the
boxed register path, not the allocator.

Left after both, by the same probe: rowsEl boxes Object values loaded into Dyn registers (`LoadSlot`, about 1M);
haro boxes Int fields read into Dyn registers (`LoadFieldRequired` in `changes`, 0.82M) and allocates strings and
arrays in `CallHost` (4.5M), `StrSlice` (3.7M), `NewArray` (2.4M) and `ConcatStrR` (2.3M).

haro's gap was one function: in `schemeAt`, `for (const scheme of SCHEMES)` reads each element borrowed on C and
owned on the Raiser, with a count, a `WasMoved` and a Try/Finally per element. The Raiser keeps `scheme.charCodeAt(0)`
as a member call for its opcode, and cursor inference marked the receiver of any member call written, where C sees
the same call as `charCodeAt(scheme, 0)` and judges `scheme` as an argument. Since `642e2092cf78` the receiver of an
extension called in member form is judged as that argument. Same probe, rtx, tree `642e2092cf78`, checksums equal
to C:

| | rowsEl raiser | haro raiser |
|---|---|---|
| instructions | 1.66G (1.67G) | 1.57G (2.44G) |
| RcInc + RcDec | 221M (221M) | 9.0M (208M) |
| Try + Finally + FinallyEnd | 44M (44M) | 8.4M (207M) |
| VM block or cell allocations | 6.3M (6.3M) | 15.7M (15.7M) |

`schemeAt` went from 54 instructions to 37. rowsEl does not take this path, so its counts stand. Wall time not yet
measured in a quiet window.

rowsEl's gap was `splice`, by a probe that keys RcInc, RcDec and Try by function: the generic `.rms` body shifted
every kept element with a counted copy, and `T[].splice` over `ref MockNode` carried 119M of rowsEl's 207M RcInc +
RcDec and 590M of its 1.59G instructions (both arms in danger mode). C rotates the payload with no count. Since
`7ea12454f96c` the generic `splice` and `reverse` run the `ArraySplice`, `ArraySplice3` and `ArrayReverse` opcodes,
which move the elements and release only those taken out (corpus `spliceReleasesOnlyRemovedElements`). Same probe,
rtx, both arms `--danger` (before: 1.59G instructions, 207M RcInc + RcDec): rowsEl 1.00G instructions, checksums
equal to C. `apps/run.sh` runs the Raiser arm in danger mode since `6aa07d7c365d`; until then it ran debug mode,
with Neon's `when (debug)` blocks and range checks, which cost rowsEl 4% of its instructions (1.66G against 1.59G).

### T0 bytecode slices, 2026-11-14

Four slices that change only the emitted bytecode, every program keeping its output: a for-of binding the analyzer
makes a cursor is bound by its element load with no `null` stored first (`2ef118fbb4e`, `tryHoistVar` in
`src/analyzer/inject.ms`); a loop reads each `const` module binding from a register loaded before it
(`07ec16cacc72`, `loadConstGlobalsBeforeLoop` in `src/codegen/raiser/statements.ms`); a branch into a test of a flag
its straight run just loaded with a constant lands where that constant leads (`a8ba553459f`, `threadConstantTests`,
which makes the `&&`/`||` flag of a fresh right operand cost nothing on the first operand's exit); a test of a Bool or
Word register is one `BrNeI64Imm`/`BrEqI64Imm r #0` (`b916f0053f3`, `jumpIfValue` in `expressions.ms`).

Same probe as above, rtx, both arms `--danger`, checksums equal to C, main `71bf722e2624` before and `b916f0053f3`
after:

| | before | after |
|---|---|---|
| haro instructions | 1.572G | 1.245G (-20.8%) |
| haro `schemeAt` | 1.048G | 0.725G |
| haro `LoadGlobal` | 139M | 11M |
| rowsEl instructions | 1.002G | 0.970G (-3.2%) |
| rowsEl `Jump` | 78M | 48M |
| rowsEl `BTruthy` | 38M | none |

Wall time, `apps/run.sh 3` medians in quiet rtx windows (`run-remote.sh --quiet 15`), C arm and Raiser arm both
`--danger`; the window before ran main `71bf722e2624` with the first slice applied, at load 8.8, and the one after
ran `b916f0053f3` at load 4.5:

| | rowsEl c ms | rowsEl raiser ms | ratio | haro c ms | haro raiser ms | ratio |
|---|---|---|---|---|---|---|
| before | 152 | 3798 | 25.0x | 82 | 3986 | 48.6x |
| after | 137 | 3342 | 24.4x | 81 | 3599 | 44.4x |

The C arm of rowsEl ran 10% faster in the second window, so compare the ratios: haro -8.6%, rowsEl -2.4%. What
rowsEl still executes most: `LoadSlotR` 111M, `MoveR` 68M, `LoadConst` 63M, `RcDec` 59M, `LoadInt` 56M, and a
Try/Finally around each scope's cleanup in its reactive core (`link`, `recompute`).

Two more on haro's `schemeAt`: a string read whose receiver and index a loop never writes is made once before
the loop (`2c7821f9306`, `loadInvariantReadsBeforeLoop`), and `charCodeAt` at a literal index is one
`StrCharCodeAtImm` (`44bfd693925`). Same probe on `44bfd693925`: haro 1.117G instructions (1.245G after the first
four, 1.572G at `71bf722e2624`, -28.9% in all), `schemeAt` 0.596G; rowsEl 0.970G, unchanged. Quiet rtx window at
load 2.3: rowsEl c 134 ms, raiser 3307 ms (24.7x); haro c 82 ms, raiser 3445 ms (42.0x, from 44.4x after the first
four and 48.6x before them). rowsEl takes neither path, so its 24.4x to 24.7x is the windows' spread. What haro's
`schemeAt` still runs per scheme: the `&&` flag's initial `LoadConstW` (113M in all of haro), dead once the branch
is threaded past its test, which a dead-store pass needs a per-opcode read/write table to remove.

A constant load into a Word, Bool or Float register that every path overwrites before reading it is dropped
(`4e72d876b67`, `dropDeadConstantLoads`): the `&&` flag's initial store once its test is branched past. Same probe:
haro 1.048G instructions (-6.1%; `LoadConstW` 113M to 46M; -33.3% from `71bf722e2624`), `schemeAt` 0.529G; rowsEl
0.969G. Quiet rtx window at load 3.8: rowsEl c 139 ms, raiser 3319 ms (23.9x); haro c 82 ms, raiser 3405 ms (41.5x
from 42.0x). The dropped loads are among the cheapest instructions, so wall time moves less than the count.

A for-of over a const bound to an array literal under a read-only array type checks no length after each element
(`forOfLower` `holdsFixedLength`, on every backend): no mutable alias of that array exists and a read-only view never
converts back, so the check could never fire. It was haro's `SCHEMES` loop in `schemeAt`, an `ArrayLen` and a branch
per scheme. Same probe on the slice's candidate: haro 0.916G instructions (-12.6%; -41.7% from `71bf722e2624`),
`schemeAt` 0.397G; rowsEl 0.969G, unchanged. Wall time not yet taken in a quiet window.

A try with no catch falls from its body into its finally instead of taking a `Jump 0` there, one dispatch per
cleanup scope run (`compileTryCatchStmt`). Same probe on the slice's candidate: rowsEl 0.962G instructions (from
0.969G), haro 0.914G (from 0.916G).

`===` and `!==` between two class instances held in Ref registers branch on their handles (`BeqR`/`BrNeR`, which
the register verifier already ranked from the integer forms) instead of the general value compare `EqVal`, which
ran on the VM's slow path (`compileCompareTest`, `holdsClassInstance`). Same probe on the slice's candidate: rowsEl
0.932G instructions (from 0.962G; `EqVal` 31M became `BrNeR` on the fast path), haro unchanged at 0.914G.

Quiet rtx window on main `9519f3e558c` (after the fixed-length for-of, try fall-through and identity branch slices),
load 3.0: rowsEl c 135 ms, raiser 2992 ms (22.2x, from 23.9x); haro c 82 ms, raiser 3071 ms (37.5x, from 41.5x and
48.6x at `71bf722e2624`).

The value of `&&` and `||` whose result register is a Bool or a Word tests the left operand with one counted branch
(`jumpIfValue`, as the condition form does) instead of `BTruthy` and one or two `Jump`s (`compileLogicalExpr`).
Same probe on the slice's candidate: haro 0.899G instructions (from 0.914G; `Jump` 17M left in all of it), rowsEl
0.931G.

A null test of a value held in a Ref register is one branch on the register being 0 (`BrNilR`/`BrLiveR`, the
Ref-file counterpart of `BrEqR`; nil is 0 in a Ref register and a box never sits in one) instead of `IsKind` and a
branch on its bool. Same probe on the slice's candidate: rowsEl 0.913G instructions (from 0.931G), haro 0.899G.

A one-character ASCII string from `String.fromCharCode` or `charAt` is the interned constant, as C's
`msStringAsciiChar` gives (`asciiCharString` in `src/raiser/value.ms`), and the Raiser tier of `std/core/string` has
C's one-code `fromCharCode`, which builds no argument array. It was haro's `isUrlChar`:
`URL_PUNCTUATION.indexOf(String.fromCharCode(c))` built an argument array, appended to an empty string and allocated
the host's result on every call. Same probe, rtx, both arms `--danger`, checksums equal to C: haro 6.69M VM block
allocations (15.66M before; `CallHost` 4.48M, `NewArray` 2.41M and `ConcatStrR` 2.34M became 0, 0.16M and none),
0.873G instructions (0.899G); rowsEl 0.913G instructions, unchanged. Wall time not yet taken in a quiet window.
What haro still allocates most: `StrSlice` 3.68M (`text.slice(i, i + scheme.length) == scheme` in `schemeAt`, which C
allocates too), `NewObject` 1.07M and `LoadFieldRequired` 1.02M (Int fields boxed while a struct is packed in `changes`).

A struct value read from a field of a typed struct cell into a packed value is copied slot by slot into registers of
the slots' classes (`packBySlot` in `src/codegen/raiser/packedValues.ms`), where it went through the untyped legacy
boundary: a box of the cell, a kind check, and per field a lookup by name into a boxed register, a kind check and a
narrowing. It was haro's `changes`, `rect: p.rect` of each placed pane. Same probe: haro 5.43M VM block allocations
(6.69M; `LoadFieldRequired` 1.02M and `Box` 0.27M became 0.01M and 0.02M), 0.865G instructions (0.873G). Wall time
not yet taken in a quiet window.

`s.slice(a, b) == t` and `!=` compare the range in place instead of building the slice, on C and the Raiser
(`fuseSliceCompares` in `src/transform/native/stringOpLower.ms`, `msStringSliceEquals`, Raiser opcode `StrSliceEq`); a `t`
with an effect keeps the slice, because the source evaluates `t` after it. It was haro's `schemeAt`. Same probe, rtx,
checksums equal: haro 1.75M VM block allocations (5.43M; `StrSlice` 3.68M became none), `RcDec` 3.06M (4.90M), but
0.979G instructions (0.857G): the fused call is a call, and an `&&` whose right operand has an effect becomes an
if/else assigning a `$cond` temp in the analyzer (`processGuardedBool`), one more instruction on each scheme the first
character rejects. Wall, rtx at load 8-12, one round each, two alternations: haro raiser 2942 and 2980 ms before,
3015 and 2975 ms after; no change measurable at that load.

An `&&` or `||` whose right operand is a call that needs no statement stays one expression in the analyzer
(`processGuardedBool` in `src/analyzer/inject.ms`), so on the Raiser `if (a && f())` is a chain of branches again
instead of a `$cond` bool and a branch on it; an operand that builds a temporary keeps the if/else. Same probe, rtx,
checksums equal: haro 0.845G instructions (0.979G after the slice compare, 0.857G before it), rowsEl 0.908G (0.910G).

Quiet rtx window after both (`26f8f1c3374` against `a9ee76c8b9c`, the main before them), five rounds per arm, two
alternations, load 7.4 at the start falling to 1.5: haro c 81 and 83 ms before, 73 and 73 ms after (C stops building
the slice too); haro raiser 2689 and 2716 ms before, 2613 and 2623 ms after (-3.1%); rowsEl raiser 2849 and 2870 ms
before, 2839 and 2840 ms after. haro's ratio to C rose from 33x to 36x because the C arm gained more.

Where rowsEl's count operations come from (probe of 2026-11-20 on `f4731dcbe68`, rtx; rowsEl `RcDec` 59.0M, `RcInc`
28.5M). The top function is Neon's lifted `effectPhase` closure (`neon/src/core/effect.ms`), 9.68M count operations, about
6 `RcInc` and 16 `RcDec` per call; then `recompute` 7.6M, `runEffectNode` 5.2M, `actualInsertIntoHeap` 4.8M, `link` 4.7M.
In `effectPhase`, `const held = state.latest` and the read of `self.error` are copied and destroyed at every exit,
because the closure calls in their scope (`effect(...)`, `last()`, `onError(...)`) may rewrite `state.latest` and release
the object they point at: a function value or an unknown callee counts as a release while a borrowed local lives
(`writtenWhileAlive` in `src/analyzer/cursors.ms`, `releasesAnything` in `src/analyzer/writeEffects.ms`). Nim would make
`held` a cursor in the `boolean` instance, since only a call argument that carries a pointer marks the borrowed graph
mutated (`compiler/varpartitions.nim:718-724`, `computeCursors` `:1050-1066` @ 15dd34468), which leaves it dangling when
`last()` rewrites `state.latest`; ours keeps the copy for that reason. Fewer counts there need per-closure write summaries
(which closures reach `effect`, what they write), which neither compiler has. `actualInsertIntoHeap`
(`neon/src/core/runtime.ms`) counts as the reference does: four stores of counted references into fields and module
arrays, each an increment of the new value and a decrement of the old, and `tail` read from the module-level `heapTail`,
which Nim does not borrow from (`varpartitions.nim:690-696`). `recompute`, `runEffectNode` and `link` were not traced.

What one count costs (2026-11-21). `field ref store 1k` stores a held object into a field 1000 times, alternating two
objects, so each iteration is one `RcInc` of the new value and one `RcDec` of the old; on the Raiser that is five
instructions (`LoadSlotR` of the old value, `StoreSlotR`, `LoadSlotR` of the new value, `RcInc`, `RcDec`) where an
`int64` store is one, because the analyzer places a ref copy into a field as save, store, increment of the stored
field, release of the saved value. rtx, candidate built as it ships (thin LTO): raiser 9.9 us/op, about 1 ns per
instruction like the other rows; C `--release` 0.84 us/op (measured from a scratch copy of the row); LuaJIT not yet
measured on this row. A build without LTO measured 25.4 us/op, because `rcIncrefHandle` and `rcDecUnlessLast` sit in
another module. Count arms that do the object, array and string cases in the dispatch loop measured 9.4 and 9.6 us/op
against 9.9 and 10.0, and nothing on the apps (rowsEl 3177 and 3183 ms against 3390 and 3181), so they were not kept.
rowsEl's 87.5M count operations are about 4% of its time.

Where rowsEl's time goes on the Raiser (`sample` on macOS, 4913 samples over 6 s of a 60-iteration run): `dispatch`
itself 62%; destroying the cells a last release frees (`vmDestroyWalk`, `vmReleaseContents`) about 10%; cycle
collection from `RcDec` (`vmCondemnCycles` and the `orc.ms` trace) 5 to 8%, on the reference's threshold rule; and
`findRegion` 5%, a binary search over VM memory regions that every `heapDealloc` ran to check its pointer. Every caller
uses that answer only to raise an `internal:` error, and the reference's free takes the chunk from the address alone,
so a `--danger` build now checks only the block's state word (a double free still answers false). m1m, load 38 falling
to 15, two alternations: rowsEl raiser 4084 and 3747 ms before, 3883 and 3533 ms after (-5%); haro unchanged (3853 and
3799, 3811 and 3861); `object alloc 1k` 80.3 and 79.7 us/op, 76.1 and 77.1 after; `field ref store 1k`, which frees
nothing, 14.2 and 14.3 before, 15.2 and 15.3 after, not explained (code placement in `dispatch` is a guess, not
measured). Not yet taken on rtx in a quiet window.

Inside `dispatch` (2026-11-22). A line-level profile of rowsEl (`xctrace` Time Profiler on macOS, a thin-LTO build with
`-g`, 10569 samples including the compile) puts 36% of the run in `dispatch`, 37% of that on no source line (the jump
and decode), and calls `writeRef` (6.4%), `enterFrame` (4.1%) and `leaveFrame` (3.7%) out of line although each is
`@inline`, which is a hint the C compiler declines inside a function this large. A Ref register write that moves no
shell is now the store alone, written in the arm (`storedWithoutShells` in `src/raiser/vm.ms`, at `LoadConst`, `MoveR`,
`LoadSlot`, `LoadSlotR` and `LoadIndex`). rtx, quiet window (load 5 falling to 1.4), two alternations: rowsEl raiser 3021
and 3030 ms before, 3005 and 2899 after; haro 2625 and 2616 before, 2599 and 2572 after; `field ref store 1k` 9.70 and
9.65 us/op before, 9.31 and 9.25 after; `union number tag 1k` 42.9 and 43.1, 41.8 and 41.4. Loading a nil constant as
`LoadNil` instead of `LoadConst` measured nothing beyond that (rowsEl 2964 and 3006, haro 2565 and 2574) and was not kept.

A call into a frame and its return whose Ref registers hold no shell now only zero those registers in the arm
(`enteredWithoutShells`, `leftWithoutShells` in `src/raiser/vm.ms`), where `enterFrame` and `leaveFrame` were out-of-line
calls. rtx, quiet window (load 5.7 falling to 2.6), two alternations: `fib(25)` 2438 and 2426 us/op before, 2389 and 2377
after; `closure call 1k` 17.0 and 16.2, 15.3 and 15.5; rowsEl raiser 3067 and 3118 ms before, 3036 and 3059 after; haro
2603 and 2611 before, 2591 and 2585 after.
