# iteration bench baseline

Each table is one `src/bench/run.sh iter 3` run: the median of three runs per arm, each run itself the median of
three rounds of at least 250 ms. Every row is one walk over 65536 int32 values (a 256x256 grid for the nested row).
`candidate` is `bench.ms` on the C backend built `--release` by the tree's compiler; `rust` is `bench.rs` built
`rustc -C opt-level=3`; `nim` is `bench.nim` built `nim c -d:danger` (Nim 2.2.2, ORC); `node` is `bench.node.mjs`.
`ms/rust` and `ms/nim` divide the candidate's time by the twin's; **slower** marks a row more than 10% behind Rust.
The command:

```
~/metascript/.gate-host/run-remote.sh <host flags> -- sh -c 'cp "$(command -v msc)" builder && \
  ./builder build src/index.ms --danger --lto=off --output=msc-cand >/dev/null && \
  MSC=./msc-cand MSBENCH_COMMIT=<sha> [MSBENCH_RUST=<bin>] [MSBENCH_NIM=<bin>] src/bench/run.sh iter 3'
```

Neither host had Nim, and m1m had no Rust, on 2026-11-04, so those twins were built on the Mac and passed in
prebuilt: Rust 1.98.1 for darwin arm64, Nim 2.2.2 for darwin arm64 (Apple clang) and for linux x86_64 (`zig cc
-target x86_64-linux-gnu.2.28`, zig 0.16.0, `-O3`). The hosts are shared, so a table carries its load; compare a new
run against the table of the same host only.

## Main `4fb8cb042ab7`, 2026-12-15: rtx and m1m, `--release` and `--danger` against Rust

`src/bench/run.sh iter 7` (median of seven runs) in a `run-remote.sh --quiet 25` window on each host, arms `candidate rust`,
`candidate` built once `--release` and once `--danger`; `rust` is `rustc -C opt-level=3 -C target-cpu=native` (rtx: rustc
1.99.1 on the host; m1m: rustc 1.98.1 built on the Mac for darwin arm64 and passed in). Both ratios divide by the same Rust
column: Rust's release build has no overflow checks, MetaScript's `--release` keeps them and `--danger` drops them.
Load (1 min): rtx release 13.6 before, 3.5 after; danger 3.4 / 1.6. m1m release 15.5 / 2.5; danger 4.2 / 1.2. Raw outputs:
`~/metascript/.wt/wt-iter-fusion.scratch/kit-final-{rtx,m1m}.out`.

rtx, AMD Ryzen 9 9950X, Linux x86_64:

| row | release | danger | rust | release/rust | danger/rust |
|---|---|---|---|---|---|
| indexed for int32[] | 1.033 | 1.004 | 1.01 | 1.02 | 0.99 |
| for-of int32[] | 1.011 | 0.989 | 1.015 | 1.00 | 0.97 |
| for-of Vec<int32> | 1.004 | 0.998 | 1.015 | 0.99 | 0.98 |
| for-of values() | 1.002 | 0.992 | 1.013 | 0.99 | 0.98 |
| for-of keys() | 1.029 | 0.995 | 0.995 | 1.03 | 1.00 |
| for-of entries() | 1.257 | 1.018 | 1.026 | 1.23 **slower** | 0.99 |
| for-of nested 256x256 | 2.245 | 1.82 | 1.721 | 1.30 **slower** | 1.06 |
| generator | 0.606 | 0.606 | 0.607 | 1.00 | 1.00 |
| nested generator | 0.606 | 0.602 | 0.604 | 1.00 | 1.00 |
| Iterator.range float64 | 33.987 | 33.53 | 32.516 | 1.05 | 1.03 |
| chain for-of | 17.661 | 13.639 | 15.253 | 1.16 **slower** | 0.89 |
| chain reduce | 17.65 | 13.75 | 15.28 | 1.16 **slower** | 0.90 |
| chain stored in a function | 17.419 | 13.754 | 15.274 | 1.14 **slower** | 0.90 |
| map toArray | 3.075 | 2.587 | 2.571 | 1.20 **slower** | 1.01 |
| zip product | 1.749 | 1.717 | 1.715 | 1.02 | 1.00 |
| eager map filter reduce | 17.869 | 16.921 | 16.285 | 1.10 | 1.04 |

m1m, Apple M1 Pro, macOS arm64:

| row | release | danger | rust | release/rust | danger/rust |
|---|---|---|---|---|---|
| indexed for int32[] | 4.136 | 3.185 | 3.103 | 1.33 **slower** | 1.03 |
| for-of int32[] | 4.139 | 3.141 | 3.103 | 1.33 **slower** | 1.01 |
| for-of Vec<int32> | 4.108 | 3.14 | 3.097 | 1.33 **slower** | 1.01 |
| for-of values() | 4.129 | 3.143 | 3.087 | 1.34 **slower** | 1.02 |
| for-of keys() | 4.165 | 3.144 | 3.12 | 1.33 **slower** | 1.01 |
| for-of entries() | 6.127 | 5.266 | 5.368 | 1.14 **slower** | 0.98 |
| for-of nested 256x256 | 5.457 | 5.022 | 4.361 | 1.25 **slower** | 1.15 **slower** |
| generator | 5.929 | 5.45 | 5.894 | 1.01 | 0.92 |
| nested generator | 5.909 | 5.451 | 5.824 | 1.01 | 0.94 |
| Iterator.range float64 | 60.981 | 60.935 | 61.378 | 0.99 | 0.99 |
| chain for-of | 34.318 | 30.524 | 28.11 | 1.22 **slower** | 1.09 |
| chain reduce | 33.912 | 30.523 | 28.174 | 1.20 **slower** | 1.08 |
| chain stored in a function | 33.998 | 30.52 | 28.026 | 1.21 **slower** | 1.09 |
| map toArray | 10.22 | 8.927 | 8.762 | 1.17 **slower** | 1.02 |
| zip product | 9.109 | 6.173 | 6.276 | 1.45 **slower** | 0.98 |
| eager map filter reduce | 31.118 | 29.542 | 46.131 | 0.67 | 0.64 |

Reasons for the rows more than 10% behind Rust:
- `--release` vs `--danger` on the same row is the cost of the overflow check that the language keeps and Rust's release drops.
  With checks off, every rtx row is within 10% of Rust (nested 1.06), and `chain` is faster than Rust (0.89-0.90). On m1m only
  nested (1.15) stays behind with checks off.
- The M1 release sum rows (1.33) pay for the block guard's per-term magnitude on NEON, 2 ops per vector where AVX-512 needs 1
  (traces/iter-fusion/o-5-arm64-checks.md, after the `|x|` change of 9c07328de9d6; it was 1.72 before).
- `chain` release on rtx (1.14-1.16; 1.37 on 2026-12-14) comes from the fused loop's second exit, now unrolled behind MS_LOOP_UNROLL
  (traces/iter-fusion/o-4-chain.md), plus the check.
- nested 256x256 is behind even with checks off (1.06 rtx, 1.15 m1m): traces/iter-fusion/o-3-nested.md found no cause the row
  layout explains; it is still open.
- zip product release on m1m (1.45, 0.98 with checks off) is the check alone; not decomposed.

## rtx, both arms for the host CPU — AMD Ryzen 9 9950X, Linux x86_64, rustc 1.99.1

Main `d08a69b819d`, 2026-12-01, `src/bench/run.sh iter 7` (median of seven runs) in a quiet window
(`run-remote.sh --host rtx --quiet 25`, arms `candidate rust`): load 3.8 before, 1.1 after. `candidate` is
`--release` with the compiler's default `-march=native`; `rust` is `rustc -C opt-level=3 -C target-cpu=native`.
Nim and node were not rerun. Against the table of 2026-11-24 on main `c9f14fe9286` every row moved by 0.02 or less;
eager went from 1.10 to 1.09.

| row | candidate us/op | rust | ms/rust |
|---|---|---|---|
| indexed for int32[] | 1.057 | 0.969 | 1.09 |
| for-of int32[] | 0.982 | 0.976 | 1.01 |
| for-of Vec<int32> | 0.959 | 0.976 | 0.98 |
| for-of values() | 0.976 | 0.976 | 1.00 |
| for-of keys() | 0.978 | 0.97 | 1.01 |
| for-of entries() | 1.255 | 0.995 | 1.26 **slower** |
| for-of nested 256x256 | 2.092 | 1.669 | 1.25 **slower** |
| generator | 0.593 | 0.592 | 1.00 |
| nested generator | 0.593 | 0.593 | 1.00 |
| Iterator.range float64 | 32.881 | 31.261 | 1.05 |
| chain for-of | 20.311 | 14.631 | 1.39 **slower** |
| chain reduce | 20.263 | 14.607 | 1.39 **slower** |
| chain stored in a function | 20.246 | 14.619 | 1.38 **slower** |
| map toArray | 2.855 | 2.44 | 1.17 **slower** |
| zip product | 1.71 | 1.65 | 1.04 |
| eager map filter reduce | 17.078 | 15.686 | 1.09 |

Why the rows behind Rust stay behind, each measured on rtx in the windows named:

- **entries**: the overflow check, in a loop bound by its arithmetic. The index is checked once per block since
  `7304d13ce63` (2026-11-23, in this table's build); each step still feeds the sum's magnitude. Per 64 elements the
  loop runs 22 vector operations where `keys()` runs 12: its 4 XORs and 4 ORs stay apart where `keys()` fuses them
  into 4 ternary ORs, and the index adds 4 adds of `i & 1`, one AND and one counter step; read in the `-O2 -march=znver5` assembly of main `571b497d297`
  (2026-11-29). With the checks off the row read as Rust (2026-11-22, before the per-block index check).
- **chain**: Rust unrolls `take(n)` only when `n` is a constant, which the kit's Rust twin is; against a twin with
  a runtime limit the row reads about 1.15. The candidate counts `take` in a number, and counting it in an integer
  measured twice as slow (2026-11-22).
- **map toArray**: each element pays its overflow check, kept sticky and asked once per block; with the checks off
  the row reads as Rust (2026-11-22).
- **eager**: Rust's row collects in place and allocates nothing; the candidate allocates the mapped and the filtered
  array (the stage table below, 2026-11-22).
- **nested**: the overflow check. Each 256-element row is one short sum block: per 64 elements the candidate's loop
  runs 4 loads, 4 shifts, 4 adds and 4 ternary ORs for the magnitude where Rust runs 4 adds from memory, and each row
  ends in two horizontal reductions instead of one. A one-file twin on rtx (load 44, min of five, 2026-11-24) read
  2.365 us `--release`, 1.979 `--danger` and 1.816 for Rust; summing every row in one block instead changed nothing
  (2.920 against 2.914 us on the kit's own C, 2026-11-23).

The indexed row depends on the binary, not on this compiler's code for the loop: on 2026-11-22 this kit read 1.71
while the same function in a smaller program built by the same candidate in the same window read 1.03, and on
2026-11-19 the two programs read the other way round (this kit 1.012, the smaller program 1.53). Traced on rtx
2026-11-21: the two binaries read 1.72 and 1.09 over three rounds, while the C of `indexedSum` and the machine code of both bench closures are the same but for
addresses, the array's data sits at the same address in both (gdb), and a C model of the loop reads 1.00 to 1.06 us at
every data offset mod 64. Only the code's placement differs (the kit's loop starts on a 64-byte boundary, the smaller
program's 48 bytes past one), so the row moves with the binary's layout on this CPU, not with the compiler's loop; read
any row against its stage binary before acting on it.

The eager row by stage, in the 2026-11-22 window, spread under 2% (us/op; the filter stage alone, 43,647 of 65,536 kept):

| filter stage | us/op |
|---|---|
| `a.filter(f)`, `--release` | 14.4 |
| `a.filter(f)`, `--danger` | 14.1 |
| `for (const x of a) if (f(x)) out.push(x)`, `--release` | 14.4 |
| the same loop, `--danger` | 14.2 |
| C model of the presized cursor loop, `clang -O2 -march=native` | 13.9 |
| Rust `iter().copied().filter(f).collect()` | 23.5 |
| Rust `Vec::with_capacity(n)` and a push under the test | 25.1 |
| Rust in-place `into_iter().filter(f).collect()`, less the copy that feeds it | 14.2 |

A `--release` build keeps the bound check of the cursor's store and asks it once per block of 1024 steps. Rust's
eager row runs the in-place collect, which allocates nothing; the candidate's row allocates the mapped and the
filtered array (map 3.6, filter 14.4, reduce 1.2 measured apart, 19.2 together).

## rtx, 2026-11-06 — node 24.1.0, rustc 1.99.1 without `target-cpu=native`

Main `39e4132d6c2` (the same patch measured on its tree before a docs-only rebase), 2026-11-06, load 5.3 before,
3.4 after (32 threads). The Nim twin was cross-built on the Mac: `nim c -d:danger --opt:speed --cpu:amd64 --os:linux
--cc:clang --clang.exe:<wrapper running zig cc -target x86_64-linux-gnu.2.28>`, Nim 2.2.2, zig 0.16.0.

| row | candidate us/op | rust | nim | node | ms/rust | ms/nim |
|---|---|---|---|---|---|---|
| indexed for int32[] | 1.931 | 3.035 | 3.109 | 14.036 | 0.64 | 0.62 |
| for-of int32[] | 1.786 | 3.057 | 3.113 | 36.596 | 0.58 | 0.57 |
| for-of Vec<int32> | 1.667 | 3.057 | 3.088 | 287.588 | 0.55 | 0.54 |
| for-of values() | 12.354 | 3.091 | 3.04 | 35.485 | 4.00 **slower** | 4.06 |
| for-of keys() | 31.823 | 3.03 | 3.047 | 48.323 | 10.50 **slower** | 10.44 |
| for-of entries() | 17.376 | 6.046 | 6.061 | 123.522 | 2.87 **slower** | 2.87 |
| for-of nested 256x256 | 2.548 | 3.842 | 3.852 | 33.653 | 0.66 | 0.66 |
| generator | 12.683 | 3.801 | 3.779 | 461.496 | 3.34 **slower** | 3.36 |
| nested generator | 12.725 | 3.799 | 3.788 | 1063.348 | 3.35 **slower** | 3.36 |
| Iterator.range float64 | 37.065 | 32.802 | 32.875 | 479.3 | 1.13 **slower** | 1.13 |
| chain for-of | 20.775 | 16.432 | 25.992 | 1123.699 | 1.26 **slower** | 0.80 |
| chain reduce | 20.649 | 16.057 | 26.12 | 1318.889 | 1.29 **slower** | 0.79 |
| chain stored in a function | 21.601 | 16.592 | 308.085 | 1097.858 | 1.30 **slower** | 0.07 |
| map toArray | 28.386 | 5.544 | 6.714 | 1318.427 | 5.12 **slower** | 4.23 |
| zip product | 1106.19 | 7.41 | 26.297 | 1553.431 | 149.28 **slower** | 42.07 |
| eager map filter reduce | 105.038 | 21.305 | 67.369 | 980.435 | 4.93 **slower** | 1.56 |

## m1m — Apple M1 Pro, macOS arm64, node 24.1.0

Commit `f96cdf53d8f` (compiler as `0bb8fbaec38`), 2026-11-04, load 24.1 before, 14.0 after (8 cores): a loaded host, so read this table for
its ratios and rerun it before quoting an absolute number.

| row | candidate us/op | rust | nim | node | ms/rust | ms/nim |
|---|---|---|---|---|---|---|
| indexed for int32[] | 5.651 | 3.141 | 3.989 | 49.471 | 1.80 **slower** | 1.42 |
| for-of int32[] | 5.664 | 3.14 | 4.005 | 41.912 | 1.80 **slower** | 1.41 |
| for-of Vec<int32> | 5.669 | 3.132 | 3.976 | 478.459 | 1.81 **slower** | 1.43 |
| for-of values() | 20.91 | 3.122 | 3.974 | 41.786 | 6.70 **slower** | 5.26 |
| for-of keys() | 41.781 | 3.126 | 3.955 | 52.108 | 13.37 **slower** | 10.56 |
| for-of entries() | 41.674 | 5.418 | 5.421 | 186.283 | 7.69 **slower** | 7.69 |
| for-of nested 256x256 | 7.981 | 4.355 | 4.81 | 60.04 | 1.83 **slower** | 1.66 |
| generator | 32.476 | 5.879 | 5.844 | 1109.826 | 5.52 **slower** | 5.56 |
| nested generator | 41.525 | 5.893 | 5.843 | 2230.713 | 7.05 **slower** | 7.11 |
| Iterator.range float64 | 62.562 | 62.269 | 62.24 | 1119.918 | 1.00 | 1.01 |
| chain for-of | 35.693 | 28.593 | 35.706 | 1890.146 | 1.25 **slower** | 1.00 |
| chain reduce | 35.714 | 28.843 | 35.682 | 2052.134 | 1.24 **slower** | 1.00 |
| chain stored in a function | 35.689 | 28.622 | 439.484 | 1891.928 | 1.25 **slower** | 0.08 |
| map toArray | 78.666 | 8.485 | 11.33 | 1744.48 | 9.27 **slower** | 6.94 |
| zip product | 2377.464 | 6.362 | 39.406 | 2718.833 | 373.70 **slower** | 60.33 |
| eager map filter reduce | 146.205 | 46.033 | 107.589 | 1293.421 | 3.18 **slower** | 1.36 |

The rows furthest behind Rust on both hosts are `zip product` (290x and 374x), `keys()`, `map toArray`, `values()`,
`entries()` and the generators; the plain array loops lead Rust on rtx and trail it 1.8x on m1m.
