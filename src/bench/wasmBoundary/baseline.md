# wasmBoundary baseline

Command, from the recompiler root on m1m (quiet window, `run-remote.sh --host m1m --quiet 25`):

```bash
source ~/projects/emsdk/emsdk_env.sh; export PATH=$HOME/.cargo/bin:$PATH
export CHROME="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
MSC=./msc src/bench/run.sh wasmBoundary 5 && node src/bench/wasmBoundary/accept.mjs
```

Arms: `mixed` is `bench.ms` built `--target=js --danger` with its `@wasm` functions in wasm; `jsonly`
is the same program with `--wasm-placement=off`; `neon` is the same rows in Rust through neon-bindings
1.1.2 (N-API, native, `neon/`); `wasmbindgen` is the same rows in Rust compiled to
`wasm32-unknown-unknown` with wasm-bindgen 0.2.130 glue (`wasmbindgen/`). `mixed-chrome` and `wasmbindgen-chrome` are the
`mixed` and `wasmbindgen` builds run in headless Chrome through `src/test/wasmmix/browser/runPage.mjs`
(skipped without `CHROME`). Every arm runs the shared
harness (`src/bench/harness.mjs`). A row named `x1000` is one op of 1000 calls, so its `us/op` reads
as ns per call; the other rows are one call per op.

## 2026-11-07, m1m

Apple M1 Pro, Darwin arm64, node v24.1.0, Emscripten 5.0.5, cargo 1.99.1, commit `5b4883a0e3b`
(main `804c40e867a` plus the bench), load 5.94 before, 4.13 after. Median of 5 rounds, us/op.

| row | mixed | jsonly | neon | wasmbindgen | accept |
|---|---|---|---|---|---|
| add x1000 | 2.828 | 0.484 | 39.833 | 11.63 | ok |
| add64 x1000 | 4.619 | 2.014 | 52.428 | 4.266 | ok |
| strLen16 x1000 | 39.167 | 6.046 | 70.999 | 25.256 | slower than wasmbindgen |
| echo16 x1000 | 140.53 | 0.325 | 86.213 | 150.348 | slower than neon |
| mid x1000 | 52.096 | 0.886 | 362.634 | 327.395 | ok |
| sumVec 1k Array | 1.718 | 3.045 | 51.814 | 1.471 | slower than wasmbindgen |
| sumSpan 1k Float32Array | 1.035 | 2.687 | 1.038 | 1.006 | ok |
| scaleSpan 1k Float32Array | 0.283 | 0.518 | 0.157 | 0.414 | slower than neon |
| makeVec 1k | 2.574 | 3.297 | 0.853 | 0.925 | slower than neon, wasmbindgen |
| callback 1k | 6.7 | 0.428 | 49.517 | 114.513 | ok |
| primes 2M | 5764.027 | 20702.453 | 4420.19 | 5230.478 | slower than neon, wasmbindgen |

`accept: 5/11 rows meet neon and wasmbindgen (mixed at most 10% above)`. A busy-host run of the same
tree an hour earlier (load 14 → 7, 3 rounds) gave the same verdicts with every median within 3%.

## 2026-11-08, m1m

Same machine and toolchains, main `0fd7cd6b524` (argument encoders return the pointer; owned ASCII
strings up to 24 chars take a short path). A `--quiet 25` window, but load 22.3 before and 11.4 after
from work outside the host picker; every row the change does not reach is within 3% of the
2026-11-07 table. Median of 5 rounds, us/op.

| row | mixed | jsonly | neon | wasmbindgen | accept |
|---|---|---|---|---|---|
| add x1000 | 2.876 | 0.482 | 40.431 | 11.58 | ok |
| add64 x1000 | 4.731 | 2.058 | 53.303 | 4.359 | ok |
| strLen16 x1000 | 23.408 | 6.098 | 72.298 | 25.835 | ok |
| echo16 x1000 | 124.377 | 0.324 | 87.974 | 151.796 | slower than neon |
| mid x1000 | 52.871 | 0.884 | 368.506 | 327.485 | ok |
| sumVec 1k Array | 1.715 | 3.019 | 52.568 | 1.48 | slower than wasmbindgen |
| sumSpan 1k Float32Array | 1.029 | 2.69 | 1.038 | 1.007 | ok |
| scaleSpan 1k Float32Array | 0.283 | 0.527 | 0.158 | 0.423 | slower than neon |
| makeVec 1k | 2.633 | 3.388 | 0.868 | 0.895 | slower than neon, wasmbindgen |
| callback 1k | 6.82 | 0.429 | 49.557 | 116.98 | ok |
| primes 2M | 5771.215 | 21252.292 | 4436.433 | 5224.994 | slower than neon, wasmbindgen |

`accept: 6/11 rows meet neon and wasmbindgen (mixed at most 10% above)`.

## 2026-11-08, m1m, after the adopted Vec argument

Main `0c9e750d5af` (a Vec argument crosses as a payload the wasm side adopts). A `--quiet 25` window,
load 9.7 before and 2.4 after. Median of 5 rounds, us/op.

| row | mixed | jsonly | neon | wasmbindgen | accept |
|---|---|---|---|---|---|
| add x1000 | 2.843 | 0.481 | 40.023 | 11.665 | ok |
| add64 x1000 | 4.74 | 2.034 | 53.197 | 4.34 | ok |
| strLen16 x1000 | 23.135 | 6.118 | 71.884 | 25.187 | ok |
| echo16 x1000 | 120.906 | 0.324 | 86.674 | 149.548 | slower than neon |
| mid x1000 | 51.802 | 0.882 | 367.201 | 326.27 | ok |
| sumVec 1k Array | 1.48 | 3.026 | 52.33 | 1.471 | ok |
| sumSpan 1k Float32Array | 1.026 | 2.68 | 1.036 | 1.002 | ok |
| scaleSpan 1k Float32Array | 0.282 | 0.516 | 0.158 | 0.412 | slower than neon |
| makeVec 1k | 2.547 | 3.283 | 0.812 | 0.922 | slower than neon, wasmbindgen |
| callback 1k | 6.855 | 0.428 | 49.601 | 114.471 | ok |
| primes 2M | 5732.016 | 20705.047 | 4399.302 | 5165.419 | slower than neon, wasmbindgen |

`accept: 7/11 rows meet neon and wasmbindgen (mixed at most 10% above)`.

## 2026-11-08, m1m, with the callee-held row

Same tree plus the `scaleBox` row: the 1000 floats live on the callee's side and are scaled in
place, through a `Handle<VecBox<float32>>` on `mixed`, a `JsBox` holding a `Vec<f32>` on `neon`,
and a `#[wasm_bindgen]` struct holding a `Vec<f32>` on `wasmbindgen`, so no arm copies.
`scaleSpan` stays the copy row: wasm cannot address a JS-owned buffer, so a writable Span is
copied in and back, as wasm-bindgen's `&mut [f32]` is; `neon` scales the JS buffer natively.
A `--quiet 25` window, load 8.9 before and 2.9 after. Median of 5 rounds, us/op.

| row | mixed | jsonly | neon | wasmbindgen | accept |
|---|---|---|---|---|---|
| add x1000 | 2.825 | 0.481 | 39.726 | 11.656 | ok |
| add64 x1000 | 4.616 | 2.006 | 51.29 | 4.326 | ok |
| strLen16 x1000 | 22.945 | 5.916 | 70.991 | 25.191 | ok |
| echo16 x1000 | 121.041 | 0.324 | 84.904 | 150.782 | slower than neon |
| mid x1000 | 51.73 | 0.883 | 362.285 | 327.001 | ok |
| sumVec 1k Array | 1.484 | 3.011 | 51.401 | 1.464 | ok |
| sumSpan 1k Float32Array | 1.025 | 2.702 | 1.036 | 1.003 | ok |
| scaleSpan 1k Float32Array | 0.277 | 0.516 | 0.155 | 0.413 | slower than neon |
| scaleBox 1k held by callee | 0.117 | 1.014 | 0.094 | 0.187 | slower than neon |
| makeVec 1k | 2.572 | 3.288 | 0.816 | 0.819 | slower than neon, wasmbindgen |
| callback 1k | 6.679 | 0.429 | 48.817 | 115.061 | ok |
| primes 2M | 5729.638 | 20704.143 | 4403.99 | 5167.635 | slower than neon, wasmbindgen |

`accept: 7/12 rows meet neon and wasmbindgen (mixed at most 10% above)`. A handle call with no
loop measured 0.013 us (probe, same day), against about 0.04 us per neon call (`add x1000`), so
`scaleBox` trails `neon` in the scaling loop itself: wasm SIMD against native code, the class of
`primes`, not the boundary.

Differences between the arms that are not the boundary: `makeVec` returns a JS `Array` on `mixed`
(a `Vec<float32>` is an Array in JS) and a `Float32Array` on the Rust arms; `neon` runs native code,
so `primes` and the in-place `scaleSpan` measure native against wasm there; wasm-bindgen's `mid`
allocates a `Point` in wasm per call and frees it, its idiomatic struct path.

## 2026-11-08, m1m, the bar is wasm-bindgen on the same runtime

The arc ships JS calling wasm in the browser. MetaScript has no N-API bridge, and `neon` is a
native Node addon a page cannot load, so from this table on the bar is wasm-bindgen on the same
runtime: `mixed` against `wasmbindgen` on Node, `mixed-chrome` against `wasmbindgen-chrome` in
Chrome. `neon` stays a Node-only reference column. Main `69d3d241bb7` plus the Chrome arms,
Chrome 149.0.7827.114. A `--quiet 30` window, load 7.4 before and 1.8 after. Median of 5 rounds,
us/op.

| row | mixed | wasmbindgen | mixed-chrome | wasmbindgen-chrome | neon (reference) |
|---|---|---|---|---|---|
| add x1000 | 2.932 | 11.556 | 2.903 | 3.542 | 40.452 |
| add64 x1000 | 4.742 | 4.356 | 4.118 | 4.776 | 52.273 |
| strLen16 x1000 | 23.536 | 25.664 | 23.959 | 25.465 | 73.061 |
| echo16 x1000 | 124.203 | 154.493 | 129.333 | 213.171 | 87.178 |
| mid x1000 | 53.199 | 329.204 | 58.029 | 210.079 | 368.576 |
| sumVec 1k Array | 1.528 | 1.473 | 1.612 | 1.61 | 52.465 |
| sumSpan 1k Float32Array | 1.056 | 1.004 | 1.034 | 1.006 | 1.044 |
| scaleSpan 1k Float32Array | 0.285 | 0.423 | 0.279 | 0.434 | 0.158 |
| scaleBox 1k held by callee | 0.121 | 0.191 | 0.118 | 0.196 | 0.096 |
| makeVec 1k | 2.633 | 0.896 | 2.482 | 1.07 | 0.82 |
| callback 1k | 6.959 | 116.402 | 8.479 | 120.051 | 49.651 |
| primes 2M | 5891.718 | 5213.07 | 6064 | 5588.889 | 4491.787 |

`accept node: 10/12 rows meet wasmbindgen`, `accept chrome: 11/12 rows meet wasmbindgen-chrome`
(at most 10% above). The misses: `makeVec` on both (a `Vec<float32>` is a JS `Array`, wasm-bindgen
returns a `Float32Array`; a typed array result waits for the std typed arrays), and `primes` on
Node, 13% above (MetaScript's wasm code for the sieve, not the boundary; not traced).

## 2026-11-08, m1m, after the typed array result

Main `2ab90f5bd97`: `makeVec` returns a `Float32Array` written through a `Span` of it, as the
wasm-bindgen arm returns one. A `--quiet 30` window. Median of 5 rounds, us/op.

| row | mixed | wasmbindgen | mixed-chrome | wasmbindgen-chrome | neon (reference) |
|---|---|---|---|---|---|
| add x1000 | 2.856 | 11.528 | 2.869 | 3.475 | 39.889 |
| add64 x1000 | 4.592 | 4.248 | 4.005 | 4.653 | 51.358 |
| strLen16 x1000 | 23.294 | 25.187 | 23.477 | 24.955 | 71.747 |
| echo16 x1000 | 121.95 | 150.714 | 128.171 | 205.394 | 85.709 |
| mid x1000 | 52.39 | 326.685 | 57.438 | 206.899 | 360.561 |
| sumVec 1k Array | 1.481 | 1.466 | 1.613 | 1.593 | 51.767 |
| sumSpan 1k Float32Array | 1.026 | 1.004 | 1.027 | 1.006 | 1.036 |
| scaleSpan 1k Float32Array | 0.276 | 0.412 | 0.27 | 0.427 | 0.155 |
| scaleBox 1k held by callee | 0.117 | 0.189 | 0.118 | 0.192 | 0.095 |
| makeVec 1k | 0.643 | 0.95 | 1.166 | 1.052 | 0.823 |
| callback 1k | 6.81 | 115.012 | 8.336 | 118.5 | 48.79 |
| primes 2M | 5716.727 | 5164.906 | 6069.388 | 5575.472 | 4411.961 |

`accept node: 11/12`, `accept chrome: 11/12`. The misses: `primes` on Node, 11% above
(MetaScript's wasm code for the sieve; compiler card 2026-11-08-wasm-sieve-13-percent-behind-rust-wasm),
and `makeVec` in Chrome, 10.8% above, one run, not split yet.

## 2026-11-08, m1m, ship baseline

Branch `wt/js-wasm-one-program` at `8d9131964ef`, compiler unchanged since main `5e2b893c5bc`;
`primes 2M` on Node parked on compiler card 2026-11-08-wasm-sieve-13-percent-behind-rust-wasm. A
`--quiet 30` window. Median of 5 rounds, us/op.

| row | mixed | wasmbindgen | mixed-chrome | wasmbindgen-chrome | neon (reference) |
|---|---|---|---|---|---|
| add x1000 | 2.905 | 11.532 | 2.878 | 3.516 | 39.759 |
| add64 x1000 | 4.672 | 4.322 | 4.083 | 4.712 | 51.925 |
| strLen16 x1000 | 23.485 | 25.353 | 23.523 | 24.863 | 71.774 |
| echo16 x1000 | 122.431 | 149.133 | 127.098 | 205.933 | 85.721 |
| mid x1000 | 52.04 | 327.349 | 57.192 | 207.733 | 362.841 |
| sumVec 1k Array | 1.48 | 1.465 | 1.601 | 1.599 | 52.42 |
| sumSpan 1k Float32Array | 1.026 | 1.004 | 1.027 | 1.007 | 1.036 |
| scaleSpan 1k Float32Array | 0.278 | 0.417 | 0.272 | 0.425 | 0.158 |
| scaleBox 1k held by callee | 0.118 | 0.19 | 0.119 | 0.194 | 0.096 |
| makeVec 1k | 0.65 | 1.003 | 1.16 | 1.059 | 0.856 |
| callback 1k | 6.894 | 114.382 | 8.451 | 119.628 | 49.879 |
| primes 2M | 5717.469 | 5173.54 | 6052 | 5578.182 | 4396.824 |

`accept node: 11/12 rows meet wasmbindgen, 1 slower row(s) parked on a card`, `accept chrome:
12/12`, exit 0. `makeVec` in Chrome is 9.5% above, under the 10% bar by little. The row measures
what the rows before it leave behind: in one page, `makeVec` measured right after
`echo16 x1000` takes 1.08-1.24 us, measured before the string rows 0.74-0.81, and the same
function alone 0.76-0.79 against wasm-bindgen's 1.06-1.13 (3 to 5 rounds, m1m, not quiet). A
forced `gc()` before it keeps it at 1.06-1.15; Node shows none of it (0.64-0.71 everywhere).
Which row precedes the slow phase changes from run to run (after `echo16` in one, after `scaleBox`
in another). A Chrome CPU profile of the row early and late in one page (m1m, 2 rounds, 0.84 against
1.25 us) keeps the wasm fill loop at about 0.28 us and grows the JS taker
`new C(HEAPU8.slice(...).buffer, o, k)` from about 0.50 to 0.85 us, garbage collection from 1.5% to
5%: the cost is Chrome allocating the result's `ArrayBuffer`, which a copy result needs and
wasm-bindgen's `.slice()` pays too, so no glue change within the copy contract reaches it. Probe:
`--js-flags=--expose-gc` and `console.profile` around the rows, read through CDP
`Profiler.consoleProfileFinished`.

## 2026-11-10, m1m, members of a wasm-owned object

Branch `wt/js-wasm-one-program` on main `f0d98fca7d4`, with the constructor, the direct member
calls and the handle's pointer kept on it. New rows: `method x1000` (`h.value().bump(1)`),
`field x1000` (`h.value().n`), `construct x1000` (`Handle.retain(new Counter(i))` then
`release()`), against a `#[wasm_bindgen]` struct with a constructor, a `&mut self` method and a
`pub` field. Not a quiet window. Median of 5 rounds, us/op.

| row | mixed | wasmbindgen | mixed-chrome | wasmbindgen-chrome | neon (reference) |
|---|---|---|---|---|---|
| add x1000 | 2.89 | 11.875 | 2.933 | 3.601 | 40.894 |
| add64 x1000 | 4.817 | 4.485 | 4.15 | 4.899 | 52.844 |
| strLen16 x1000 | 23.997 | 25.94 | 24.24 | 26.058 | 73.13 |
| echo16 x1000 | 129.078 | 153.505 | 136.393 | 215.087 | 87.49 |
| mid x1000 | 53.009 | 330.062 | 58.583 | 214.943 | 372.567 |
| sumVec 1k Array | 1.525 | 1.51 | 1.648 | 1.658 | 53.015 |
| sumSpan 1k Float32Array | 1.056 | 1.035 | 1.059 | 1.038 | 1.068 |
| scaleSpan 1k Float32Array | 0.285 | 0.424 | 0.278 | 0.437 | 0.16 |
| scaleBox 1k held by callee | 0.112 | 0.192 | 0.117 | 0.197 | 0.098 |
| makeVec 1k | 1.125 | 0.891 | 1.12 | 1.095 | 0.884 |
| callback 1k | 6.906 | 117.683 | 8.646 | 121.502 | 50.339 |
| method x1000 | 3.84 | 12.968 | 4.185 | 4.472 | - |
| field x1000 | 3.917 | 2.849 | 4.397 | 4.268 | - |
| construct x1000 | 49.826 | 157.296 | 45.491 | 97.385 | - |
| primes 2M | 5920.51 | 5243.233 | 6174 | 6339.583 | 4527.603 |

`accept node: 12/15 rows meet wasmbindgen, 1 slower row(s) parked on a card`, `accept chrome:
15/15`. The Node misses: `field x1000`, 37% above, and `makeVec 1k`. `makeVec` is the garbage
collection phase recorded above, not this change: run alone in 5 interleaved rounds with only
the mixed arm, it measured 0.649 us (median) built by the installed compiler `60ecbc206ed`
without the new rows, 0.646 by the candidate without them, and 0.655 by the candidate with
them, one round of 1.023 at 42% spread. Before the direct calls, with each member call going
through `value()` and a proxy, `method x1000` measured 20.11 and `field x1000` 20.31 on Node.

## 2026-11-12, m1m, warmed rows; one-flag `enter`, cursor receiver, struct result slots

Candidate of tree `932ebf68601b` (main `3ed9ec329be6` plus the struct result slots) with the
`x1000` rows of all three sources changed as below. Not a quiet window (load 211 before from other
jobs, 8 after). Median of 5 rounds, us/op.

| row | mixed | wasmbindgen | mixed-chrome | wasmbindgen-chrome | neon (reference) |
|---|---|---|---|---|---|
| add x1000 | 2.882 | 2.516 | 3.186 | 3.889 | 40.51 |
| add64 x1000 | 4.594 | 16.059 | 4.425 | 15.542 | 62.655 |
| strLen16 x1000 | 23.641 | 26.154 | 24.088 | 25.415 | 72.966 |
| echo16 x1000 | 127.07 | 153.455 | 135.426 | 209.897 | 86.943 |
| mid x1000 | 5.12 | 324.247 | 5.802 | 214.51 | 369.148 |
| sumVec 1k Array | 1.489 | 1.466 | 1.611 | 1.598 | 52.43 |
| sumSpan 1k Float32Array | 1.026 | 1.007 | 1.026 | 1.008 | 1.036 |
| scaleSpan 1k Float32Array | 0.282 | 0.42 | 0.269 | 0.432 | 0.158 |
| scaleBox 1k held by callee | 0.111 | 0.191 | 0.114 | 0.196 | 0.096 |
| makeVec 1k | 0.679 | 0.925 | 1.174 | 1.138 | 0.852 |
| callback 1k | 6.844 | 117.263 | 8.34 | 120.419 | 49.936 |
| method x1000 | 3.124 | 3.354 | 3.717 | 4.783 | - |
| field x1000 | 3.202 | 3.283 | 3.858 | 4.502 | - |
| construct x1000 | 49.065 | 158.474 | 42.336 | 97.058 | - |
| primes 2M | 5815.505 | 5182.404 | 6010 | 6214 | 4418.832 |

`accept node: 13/15`, the misses `add x1000` (14.5% above) and the parked `primes`; `accept chrome: 15/15`.

**An `x1000` row reads its bound from a module variable and is warmed by 400 one-call ops**
(`benchWarmed`). With the constant bound `i < 1000` used until this table, wasm-bindgen's Node rows
`add x1000` and `method x1000` read 11.5 and 13 ns, and its own `field` row 2.85: `node --trace-opt`
on those rows shows its glue function `add` compiled for Maglev only, while `get n` reaches TurboFan.
The same rows warmed read 2.5 and 3.3 ns, so the earlier tables credit `mixed` with a win on `add`
and `method` it does not have. The shape cuts the other way on one row: warmed, wasm-bindgen's
`add64` reads 16 ns here and in Chrome, against 4.3 to 4.5 with the constant bound, so this table's
`ok` on `add64` compares with a wasm-bindgen that is not at its best (`mixed` 4.59 is 7% above 4.3).
Its `field` reads 2.85 with the constant bound and 3.28 warmed. Tried and not kept: warming inside
the shared harness with the bound passed as a parameter (`method` came down to 3.4, `add` stayed at
12.2); returning the row's value instead of adding it to `sink` (one `--trace-deopt` bailout instead
of 131, `add` still 12.3). Not explained: why V8 leaves the glue function in Maglev.

**Where a scalar call's time goes** (the same day, Node, hand-edited copies of the glue the installed
compiler `6db51a10fb06` emitted for `add`, `h.value().bump(1)` and `h.value().n`, warmed rows, 5
interleaved rounds, spreads under 4%, ns per call):

| glue | add | method | field |
|---|---|---|---|
| as emitted before this day | 3.23 | 3.95 | 4.05 |
| `enter()` behind one flag test | 2.83 | 3.69 | 3.80 |
| that, and the member entry borrowing its receiver | 2.81 | 3.10 | 3.24 |
| every check removed, with the borrowed receiver | 2.74 | 3.05 | 3.19 |
| wasm-bindgen 0.2.130 | 2.49 | 3.31 | 3.28 |

Removing the `try`/`die` around the call, the `dirty` test or `__msb.at` alone moved no row, so
the checks stay: together they cost 0.05 to 0.07 ns. The time was in `enter()` as a method that
tests a closure variable (0.25 to 0.40 ns) and in the member entry counting its receiver up and
down (0.6 ns; `wasm-dis` shows an i64 load, two i64 stores and a last-reference branch around the
field load, and one `i32.load` once the receiver is a `Cursor`). What is left on `add` against
wasm-bindgen is how the wrapper reaches the export: the same wrapper inside a closure that holds
the export in a `const` read 2.59 against wasm-bindgen's 2.60, where the module-scope function
read 2.81 (one probe, `add` only; the loop the JS backend emits, the Emscripten instance and the
wrapper's body each measured no difference).

## 2026-11-12, m1m, scalar fields read and written by the JS side

Candidate of tree `44794f184cda` (main `831706c55c03` plus the warmed rows and the direct field
access). Not a quiet window (load 110 before, 1.7 after). Median of 5 rounds, us/op.

| row | mixed | wasmbindgen | mixed-chrome | wasmbindgen-chrome | neon (reference) |
|---|---|---|---|---|---|
| add x1000 | 2.849 | 2.515 | 3.11 | 3.858 | 40.435 |
| add64 x1000 | 4.591 | 16.042 | 4.366 | 15.531 | 62.51 |
| strLen16 x1000 | 23.61 | 26.077 | 23.771 | 25.355 | 72.52 |
| echo16 x1000 | 124.111 | 148.399 | 132.135 | 203.733 | 86.581 |
| mid x1000 | 5.14 | 322.796 | 5.654 | 205.756 | 370.831 |
| sumVec 1k Array | 1.484 | 1.467 | 1.6 | 1.593 | 52.359 |
| sumSpan 1k Float32Array | 1.024 | 1.005 | 1.025 | 1.006 | 1.036 |
| scaleSpan 1k Float32Array | 0.28 | 0.418 | 0.268 | 0.425 | 0.158 |
| scaleBox 1k held by callee | 0.11 | 0.19 | 0.114 | 0.195 | 0.096 |
| makeVec 1k | 0.658 | 0.864 | 1.149 | 1.095 | 0.819 |
| callback 1k | 6.841 | 114.338 | 8.29 | 117.657 | 49.751 |
| method x1000 | 3.092 | 3.348 | 3.65 | 4.744 | - |
| field x1000 | 1.438 | 3.231 | 1.295 | 4.459 | - |
| construct x1000 | 49.924 | 154.186 | 41.808 | 96.219 | - |
| primes 2M | 5713.947 | 5090.069 | 6002 | 6185.714 | 4403.355 |

`accept node: 13/15`, the misses `add x1000` (13% above) and the parked `primes`; `accept chrome:
15/15`. `field x1000` is under wasm-bindgen's best getter of either row shape (2.85). The `add64`
caveat of the section above holds here too.

## 2026-11-12, the bar is the lower of the run's wasm-bindgen and its recorded best

The four scalar `x1000` rows are the ones where wasm-bindgen's number depends on the row shape
(constant bound against warmed variable bound, the section of the warmed rows above), so a run
can meet a wasm-bindgen that is not at its best. `accept.mjs` now takes as a row's bar the lower
of wasm-bindgen's median in the run and `WASM_BINDGEN_BEST_SEEN`, the lowest value any table of
this file holds for that row:

| row | Node | from | Chrome | from |
|---|---|---|---|---|
| add x1000 | 2.515 | 2026-11-12, warmed | 3.475 | 2026-11-08, constant bound |
| add64 x1000 | 4.248 | 2026-11-08, constant bound | 4.653 | 2026-11-08, constant bound |
| method x1000 | 3.348 | 2026-11-12, warmed | 4.472 | 2026-11-10, constant bound |
| field x1000 | 2.849 | 2026-11-10, constant bound | 4.268 | 2026-11-10, constant bound |

Run on the `runs.tsv` of the section above (no new measurement), the verdicts do not move: Node
13/15 with the same two misses, Chrome 15/15. The rows that now answer to the recorded number:

```
add64 x1000                          4.591              16.042         62.51  ok against wasmbindgen's recorded best 4.248
field x1000                          1.438               3.231             -  ok against wasmbindgen's recorded best 2.849
add x1000                             3.11               3.858  ok against wasmbindgen-chrome's recorded best 3.475
add64 x1000                          4.366              15.531  ok against wasmbindgen-chrome's recorded best 4.653
method x1000                          3.65               4.744  ok against wasmbindgen-chrome's recorded best 4.472
field x1000                          1.295               4.459  ok against wasmbindgen-chrome's recorded best 4.268
```

The other rows keep the run's own wasm-bindgen as their bar: they do not change shape, so their
tables differ by the load of each run only, and a minimum over those would turn noise into a miss
(`makeVec 1k` in Chrome: 1.149 measured here against a lowest recorded 1.052). The recorded numbers come from runs of
different load, so they move only by hand, when a table of this file shows a lower one.

## 2026-11-12, m1m, a wrapper holding its export in a closure: measured and not kept

Each wrapper emitted as `const name = ((wasm) => function name(…) { … wasm(…) … })(__msbMod._export)`
instead of a function declaration that reads `__msbMod._export` on every call. Compiler sources of
main `27db20347291`; `base` is that compiler, `closure` the same with the wrapper form changed.
Node 24.1.0, Chrome 149.0.7827.114, load 11 to 17. us/op.

The bench run (5 rounds, Node) and the same two bundles in Chrome (3 interleaved rounds, each
round shown):

| row | Node base | Node closure | Chrome base | Chrome closure |
|---|---|---|---|---|
| add x1000 | 2.876 | 2.71 | 3.169 3.152 3.143 | 3.324 3.219 3.171 |
| add64 x1000 | 5.051 | 4.996 | 4.28 4.403 4.358 | 4.294 4.294 4.357 |
| strLen16 x1000 | 23.892 | 23.924 | 24.42 24.282 24.17 | 24.031 24.14 24 |
| echo16 x1000 | 130.764 | 132.926 | 138.131 141.16 136.745 | 139.866 136.254 135.314 |
| mid x1000 | 5.155 | 5.062 | 5.671 5.704 5.653 | 9.09 8.952 9.06 |
| callback 1k | 6.987 | 6.901 | 8.548 8.448 8.557 | 8.449 8.481 8.356 |
| method x1000 | 3.174 | 3.073 | 3.731 3.656 3.655 | 3.752 3.704 3.727 |
| field x1000 | 1.506 | 1.502 | 1.173 1.176 1.181 | 1.171 1.168 1.162 |
| construct x1000 | 51.152 | 50.767 | 43.154 42.748 43.099 | 43.532 42.632 43.088 |

Hand-edited copies of the base bundle, to try the form only on the wrappers that have no cleanup
(8 of 16: `add`, `add64`, `primes`, `makeBox`, `scaleBox`, `peek`, the constructor, `bump`).
Median of 5 interleaved rounds on Node and of 3 in Chrome:

| row | Node base | all | no cleanup | Chrome base | all | no cleanup |
|---|---|---|---|---|---|---|
| add x1000 | 2.857 | 2.719 | 2.735 | 3.149 | 3.268 | 3.261 |
| add64 x1000 | 5.071 | 5.005 | 4.942 | 4.242 | 4.36 | 4.422 |
| mid x1000 | 5.256 | 5.1 | 5.133 | 5.635 | 9.378 | 5.843 |
| method x1000 | 3.205 | 3.056 | 2.991 | 3.733 | 3.698 | 3.842 |
| field x1000 | 1.535 | 1.535 | 1.482 | 1.173 | 1.176 | 1.173 |
| callback 1k | 6.92 | 6.91 | 6.962 | 8.552 | 8.536 | 8.386 |

On Node the form is worth 4 to 6% on `add` and 3 to 7% on `method`, and with it `add x1000` met
wasm-bindgen for the first time (2.71 against 2.582 in the run). In Chrome it is worth nothing and
costs: `mid` 60 to 66% with every wrapper changed, `add` and `add64` 3 to 4% with the narrowed set (their
round ranges touch the base's, 3.143-3.216 against 3.209-3.327 for `add`, in both Chrome runs). No
variant leaves every row as fast, so the wrappers stay as they are. Not explained: why Chrome
slows `mid`; `mid` in the narrowed set (not changed there) reads 5.84 against 5.64, the noise of
three rounds.

**Main since the morning.** `add64 x1000` reads 5.05 on Node with the base compiler here, against
4.59 in the table of the direct field access, with the same row and wrapper text; the bundle went
from 6950 to 805 lines in between (main removes unused units from a bundle now). Not traced. With
the bar of the section above, the base compiler's verdict from this run is `accept node: 12/15`:
`add x1000` 11% above the run's wasm-bindgen, `add64 x1000` 19% above its recorded best 4.248, and
the parked `primes`. Chrome was not run through `accept.mjs` for the base compiler; its rounds
above are under wasm-bindgen's on every row shown.

## 2026-11-22, m1m, a pinned young generation for the Node arms: measured and not kept

Node 24 starts the semi-space at 1 MB and grows it to 64 MB as a run allocates, so a row could read
V8's heap sizing instead of the boundary. `run.sh` passes an area's `nodeFlags` file, or
`MSBENCH_NODE_FLAGS` over it, to every Node arm; the pin tried is
`--min-semi-space-size=64 --max-semi-space-size=64`, against the empty control
`MSBENCH_NODE_FLAGS=`. Compiler sources of `61078817070`, arms `mixed jsonly wasmbindgen`, control
and pin interleaved twice at 3 rounds each. Not a quiet machine: load 19 before the first run and 83
to 315 later, so only ratios between interleaved arms are usable. Median and range of the 6 rounds,
us/op, for the rows that moved more than 3%:

| row | arm | control | pinned | |
|---|---|---|---|---|
| add64 x1000 | mixed | 5.000 (4.968-5.038) | 4.230 (4.201-4.258) | -15% |
| add64 x1000 | jsonly | 2.428 (2.417-2.476) | 1.751 (1.747-1.790) | -28% |
| add64 x1000 | wasmbindgen | 16.099 (16.043-16.182) | 14.966 (14.863-15.100) | -7% |
| makeVec 1k | mixed | 0.649 (0.636-0.809) | 0.953 (0.876-1.102) | +47% |
| makeVec 1k | jsonly | 1.304 (1.245-1.345) | 1.442 (1.413-1.494) | +11% |
| method x1000 | jsonly | 9.236 (9.195-10.784) | 9.691 (9.218-10.818) | +5% |
| mid x1000 | wasmbindgen | 326.342 (320.829-330.534) | 309.842 (308.801-316.259) | -5% |
| echo16 x1000 | wasmbindgen | 153.614 (149.581-168.403) | 147.234 (144.946-149.434) | -4% |

Every other row of the three arms stays within 3%. The pin moves rows both ways instead of
steadying them: `add64` (a BigInt per call) gains in every arm, `makeVec 1k` in `mixed` loses 47%
and spreads wider. Both settings measure one heap or the other, not the boundary alone, and every
arm runs under the same flags either way, so no area keeps a `nodeFlags` file;
`MSBENCH_NODE_FLAGS` stays for the next such A/B.


## 2026-11-23, m1m, a wrapper without cleanup bound after the scratch block

Each wrapper without a `finally` is emitted as `const name = function name(…) { … };` in the
prelude, after the scratch lines and before `_MsMain()`; wrappers with a `finally` stay function
declarations in their module (`docs/WASM.md` §Decisions). Compiler sources of `0367f701eba` on
main `ce376938790`; `base` is the installed compiler `f66a1b9997f`, the same rows with every wrapper
a declaration. Quiet window, load 12 before and 4 after, Node 24.1.0, Chrome 149.0.7827.114, median
of 5, us/op:

| row | mixed | base | wasmbindgen | mixed-chrome | wasmbindgen-chrome |
|---|---|---|---|---|---|
| add x1000 | 2.705 | 2.817 | 2.566 | 3.071 | 3.845 |
| add64 x1000 | 4.874 | 4.908 | 16.044 | 4.228 | 15.564 |
| strLen16 x1000 | 22.718 | 22.761 | 25.841 | 24.133 | 25.142 |
| echo16 x1000 | 123.692 | 123.879 | 149.895 | 128.303 | 204.53 |
| mid x1000 | 5.131 | 5.098 | 321.664 | 5.536 | 207.216 |
| sumVec 1k Array | 1.481 | 1.481 | 1.47 | 1.598 | 1.592 |
| sumSpan 1k Float32Array | 1.026 | 1.025 | 1.004 | 1.025 | 1.006 |
| scaleSpan 1k Float32Array | 0.277 | 0.279 | 0.411 | 0.264 | 0.418 |
| scaleBox 1k held by callee | 0.108 | 0.108 | 0.187 | 0.112 | 0.193 |
| makeVec 1k | 0.651 | 0.633 | 0.913 | 1.225 | 1.14 |
| callback 1k | 6.807 | 6.797 | 114.383 | 8.31 | 117.531 |
| method x1000 | 2.909 | 3.098 | 3.293 | 3.547 | 4.659 |
| field x1000 | 1.283 | 1.444 | 3.229 | 0.948 | 4.445 |
| construct x1000 | 50.307 | 50.368 | 153.997 | 42.18 | 95.875 |
| primes 2M | 5717.36 | 5710.296 | 5084.198 | 5942 | 6116 |

`accept.mjs`: Node `add x1000` 2.705 against wasm-bindgen's recorded best 2.515 (7.6% above; base
12%), Chrome 15/15. `add64 x1000` misses on both compilers (4.874 and 4.908 against the recorded
4.248).

**Where `add`'s time was** (2026-11-22 and 23, hand-edited copies of a `bench.ms` bundle, ns per
call, medians of 5 interleaved rounds unless noted). The wasm side is the same as wasm-bindgen's:
both exports are one `i32.add` of two i32 parameters (`wasm-dis`). Called from a JS row in one
process: our raw export 2.474, wasm-bindgen's raw export 2.478, wasm-bindgen's glue 2.592, our
wrapper 2.861, so the whole gap was our wrapper. Its parts, each removed alone from the MetaScript
row: the try/catch 0.10, the `lent`/`dirty` tests 0.04; the module object is in fast mode
(`%HasFastProperties`, 32 keys) and reading the export from an object literal or a module `const`
per export moved nothing. The same full body as a hoisted declaration 2.789 and as a `const`
expression after the prelude 2.540 (raw export 2.488 in that process). Placements of the bound
wrappers, Node / Chrome, against the base in the same window:

| variant | add | field | method | mid |
|---|---|---|---|---|
| every wrapper bound, right after the factory | -7% / -2% | -11% / +1% | -5% / -1% | +83% / +53% |
| every wrapper bound, after the scratch lines | -6% / -1% | -14% / 0% | -1% / +1% | -4% / +60% |
| no-`finally` wrappers bound, after the scratch lines | -6% / +1% | -12% / 0% | -5% / -1% | 0% / +1% |
| `var __msb`, `var __msbMod`, wrappers kept as declarations | +54% / -1% | +69% / 0% | +51% / +1% | +39% / +2% |

The emitter first shipped the third set right after the factory line; the bench read `mid` 9.38
on Node and 8.58 in Chrome, so the bound wrappers follow the scratch lines, and the scratch block is
now reserved before `_MsMain()`.

**`add64 x1000` against wasm-bindgen** (one process, JS rows, median of 3 runs): with the warmed
variable bound our raw export 16.02, our wrapper 15.94, wasm-bindgen's glue 16.07 and raw export
15.97; with a constant bound our wrapper 4.29 and wasm-bindgen's glue 4.36. Row for row the two meet. The bar
4.248 is wasm-bindgen's constant-bound row (2026-11-08), while the MetaScript row runs the warmed
shape (4.87 here), so that row misses the bar on every compiler since the warmed rows.

## 2026-11-30, `makeVec 1k`: a typed array takes its bytes again; the `add64` bar on Node

**`makeVec 1k` had slowed on main** (m1m, quiet, 9 rounds on the installed compiler `2146a812ad9`,
2026-11-28): Node 0.791-0.855 against 0.633-0.651 at the 2026-11-23 table, Chrome 1.27-1.34 against
1.18-1.23, which put Chrome 17% above wasm-bindgen's 1.103.

The cause is the constructor every typed array runs, not the boundary: std `d4c618a63a0`
(2026-11-25) put `checkViewBounds(...)`, which can throw, before `this.own = own`
(`std/core/typed/core.ms` `TypedArray`), and a constructor lends a parameter it stores after a call
(`docs/LANG.md` §Sink Parameters), so each `new Float32Array(n)` copied its fresh payload where it
had moved it. The emitted constructor shows it: `msArrayUint8Copy(...)` on main,
`msArrayUint8WasMoved((*own_p1))` from a compiler of `eccddc2a11e`, while `makeVec`'s own C is the same
on both. Four probe constructors (a plain store, a store after a throwing call, after a read of the
parameter, after both) lend alike on both compilers, so the rule did not move in that range. The
parameter is now `sink own`, and `src/test/c/typedArraySpanEmit.ms` pins that no payload is copied.

The person's Mac (Apple M3 Max, Node 24.1.0, emcc 5.0.5, load 4-8, not a quiet window), the `mixed`
arm only, three builds run in turn for 7 rounds, us/op, median and range. `old` is a compiler built
from `eccddc2a11e` with its own std (tree `990be9af6055`), `main` a candidate of main `f7e7dd2fc6f`
(tree `e488615b29ea`), `fixed` the same candidate with `sink own`:

| row | old | main | fixed |
|---|---|---|---|
| makeVec 1k | 0.599 (0.542-0.667) | 0.723 (0.680-0.803) | 0.599 (0.577-0.722) |

A first run of `old` against `main` in a calmer window read 0.565 (0.538-0.576) against 0.690
(0.670-0.701). Every other row of the three builds stays within 3% of `old`; `callback 1k` read
5.3 to 15.1 in all three, so that row says nothing here. Not measured: Chrome, and the fix on m1m.

**`add64 x1000` on Node answers to the run's wasm-bindgen again.** `accept.mjs` no longer holds a
recorded best for that row: 4.248 was wasm-bindgen's constant-bound row, a shape the MetaScript row
has not run since 2026-11-12, and row for row the two meet (the section above). What it costs: the
run's wasm-bindgen reads about 16 on that row, so the row now fails only above about 17.6 and no
longer catches a slower MetaScript `add64` on Node; the Chrome entry (4.653) stays.

## 2026-11-30, m1m, closing run with the typed array fix

The command at the top of this file, with `./msc` a candidate built in the same call from tree
`7fa66e1059a3` (main `f7e7dd2fc6f` plus `sink own` and the `add64` bar above). `run-remote.sh --mac
--host m1m --quiet 35`; load 10.8 before (the candidate build had just ended) and 3.0 after, Node
24.1.0, Chrome 149.0.7827.114, wasm-bindgen 0.2.130, median of 5, us/op:

| row | mixed | jsonly | neon | wasmbindgen | mixed-chrome | wasmbindgen-chrome |
|---|---|---|---|---|---|---|
| add x1000 | 2.666 | 0.486 | 35.144 | 2.518 | 3.045 | 3.852 |
| add64 x1000 | 4.842 | 2.372 | 56.786 | 16.025 | 4.214 | 15.484 |
| strLen16 x1000 | 22.711 | 6.227 | 68.714 | 25.783 | 23.742 | 25.265 |
| echo16 x1000 | 124.814 | 0.323 | 81.088 | 148.81 | 127.635 | 204.53 |
| mid x1000 | 5.211 | 0.911 | 354.201 | 322.603 | 5.508 | 205.996 |
| sumVec 1k Array | 1.478 | 2.668 | 52.207 | 1.468 | 1.604 | 1.603 |
| sumSpan 1k Float32Array | 1.024 | 2.672 | 1.035 | 1.003 | 1.024 | 1.005 |
| scaleSpan 1k Float32Array | 0.28 | 0.463 | 0.151 | 0.413 | 0.264 | 0.417 |
| scaleBox 1k held by callee | 0.108 | 0.523 | 0.088 | 0.187 | 0.113 | 0.194 |
| makeVec 1k | 0.656 | 1.264 | 0.749 | 0.868 | 1.208 | 1.104 |
| callback 1k | 6.788 | 0.429 | 46.735 | 114.545 | 8.206 | 119.351 |
| method x1000 | 2.962 | 9.872 | - | 3.263 | 3.548 | 4.711 |
| field x1000 | 1.282 | 9.775 | - | 3.176 | 0.946 | 4.448 |
| construct x1000 | 50.119 | 11.54 | - | 152.925 | 41.943 | 94.875 |
| primes 2M | 5704.456 | 20538.518 | 4387.955 | 5079.115 | 5950.98 | 6114 |

`accept.mjs` exits 0: `accept node: 14/15` with `primes 2M` slower and parked on its card, `accept
chrome: 15/15`. `add x1000` on Node is 6.0% above wasm-bindgen's recorded 2.515. `makeVec 1k` is
back at its 2026-11-23 level on both runtimes (Node 0.656 against 0.651 then and 0.791-0.855 on main
before the fix; Chrome 1.208 against 1.225 then), and in Chrome it sits 9.4% above wasm-bindgen's
1.104, inside the 10% by a narrow margin. The machine's GPU driver held 32.6 GB of kernel memory
before and after the run (`ioreg` `AGXAccelerator` `Alloc system memory`), 7 h 23 min after its boot.

## 2026-12-02, m1m, quiet run on main `21d9047e663`: `makeVec 1k` misses in Chrome

The command at the top of this file, with `./msc` a candidate built in the same call from tree
`c0f28600f6cd` (main `21d9047e663` plus two docs commits). `run-remote.sh --mac --host m1m --quiet`;
load 6.25 before (the candidate build had just ended) and 3.03 after, the machine 2 h 50 min after
a restart with 3.8 GB of GPU driver memory, Node 24.1.0, Chrome 149.0.7827.114, wasm-bindgen
0.2.130, emcc 5.0.5, median of 5, us/op:

| row | mixed | jsonly | neon | wasmbindgen | mixed-chrome | wasmbindgen-chrome |
|---|---|---|---|---|---|---|
| add x1000 | 2.686 | 0.488 | 40.48 | 2.568 | 3.155 | 3.939 |
| add64 x1000 | 4.952 | 2.426 | 62.879 | 16.092 | 4.268 | 15.528 |
| strLen16 x1000 | 23.171 | 6.282 | 73.887 | 26.289 | 23.89 | 25.55 |
| echo16 x1000 | 126.392 | 0.324 | 87.445 | 152.35 | 128.208 | 203.574 |
| mid x1000 | 5.121 | 0.915 | 370.974 | 320.932 | 5.558 | 209.844 |
| sumVec 1k Array | 1.48 | 2.672 | 52.392 | 1.466 | 1.609 | 1.599 |
| sumSpan 1k Float32Array | 1.027 | 2.674 | 1.037 | 1.007 | 1.03 | 1.007 |
| scaleSpan 1k Float32Array | 0.282 | 0.471 | 0.158 | 0.418 | 0.268 | 0.426 |
| scaleBox 1k held by callee | 0.11 | 0.532 | 0.096 | 0.19 | 0.114 | 0.197 |
| makeVec 1k | 0.667 | 1.293 | 0.768 | 0.831 | 1.206 | 1.076 |
| callback 1k | 6.826 | 0.43 | 49.592 | 114.517 | 8.248 | 119.25 |
| method x1000 | 2.966 | 10.144 | - | 3.322 | 3.604 | 4.731 |
| field x1000 | 1.284 | 10.057 | - | 3.243 | 0.961 | 4.609 |
| construct x1000 | 50.983 | 11.558 | - | 154.647 | 42.781 | 96.768 |
| primes 2M | 5746.851 | 20652.948 | 4403.679 | 5151.742 | 5958 | 6128 |

`accept.mjs` exits 1: `accept node: 14/15` with `primes 2M` slower and parked, `accept chrome:
14/15`, the miss `makeVec 1k`, 1.206 against wasm-bindgen's 1.076, 12.1% above with a bar of 10%.
The MetaScript row did not move (1.225 on 2026-11-23, 1.208 on 2026-11-30); wasm-bindgen's read
1.14, then 1.104, then 1.076, so the row that passed by 0.6 points on 2026-11-30 fails on the bar's
own drift. The same row on Node is 0.667 against 0.831: the Chrome run of the MetaScript bundle
costs 81% over its Node run, wasm-bindgen's 29%.

## 2026-12-02, the typed result taker: one `slice` when the array views its whole buffer

`makeVec 1k` returns a `Float32Array`, and the JS taker rebuilt it in two steps (`jsSide.ms`
`takerOf`: `HEAPU8.slice(…).buffer`, then a view of the class over it). When the array views its
whole buffer from offset 0, one `HEAPF32.slice` gives the same array (class, length, `byteOffset`
0, a buffer of exactly its bytes); any other view keeps the two steps, and so does a
`Uint8ClampedArray`, which has no heap view of its class.

A/B before the change was written, on the person's Mac (Apple M3 Max, load 5 to 7, not a quiet
window; m1m was down): the bundle the installed compiler `ef8b28e0fdf` builds (`--target=js
--danger`), and the same bundle with the taker's text replaced by the one-slice form, 7 rounds,
before then after in each, headless Chrome through `src/test/wasmmix/browser/runPage.mjs` and
Node; us/op with the row's own spread:

| round | Chrome before | Chrome after | Node before | Node after |
|---|---|---|---|---|
| 1 | 0.764 (1%) | 0.729 (12.7%) | 0.632 (5.4%) | 0.615 (6.6%) |
| 2 | 0.77 (2.7%) | 0.717 (3.9%) | 0.678 (3.3%) | 0.718 (1.2%) |
| 3 | 0.831 (19.8%) | 0.796 (12.6%) | 0.805 (10.2%) | 0.832 (11.3%) |
| 4 | 0.897 (26.4%) | 0.798 (14%) | 0.875 (13.7%) | 0.706 (23.9%) |
| 5 | 0.91 (9.9%) | 0.989 (4.4%) | 0.696 (10.3%) | 0.613 (12.9%) |
| 6 | 1.057 (12.7%) | 0.836 (14.2%) | 0.686 (13.3%) | 0.968 (11.3%) |
| 7 | 0.74 (7.5%) | 0.717 (2.5%) | 0.817 (28.4%) | 0.639 (7.4%) |

Chrome: after is lower in 6 of 7 rounds, medians 0.831 and 0.796 (4.2%); in the two rounds where
both spreads stayed under 8% (2 and 7) it is 6.9% and 3.1% lower. Node: medians 0.696 and 0.706,
no difference outside the noise. Not measured: m1m, where the Chrome row has to come down from
1.206 to 1.183 to meet the bar, a typed class other than `Float32Array`, a quiet window.

## 2026-12-02, m1m, the `makeVec 1k` Chrome gap, traced

Run alone in a fresh process the row has no gap to wasm-bindgen, in Chrome or on Node. After the
bench's earlier rows have run in the same process both arms slow to 1.1-1.2 us in Chrome, in the JS
copy of the typed array, and ours then reads 0.9% to 9.1% above wasm-bindgen's from job to job. The
cause of that slowdown is not isolated, and no taker shape or copy primitive tried here closes it,
so nothing was changed.

Method: edited copies of the built bench bundles (`mixed-chrome.mjs` with its `.wasm.mjs`, and
wasm-bindgen's `wbbench.js`), each variant replacing only the text of the `makeVec` wrapper, of its
taker or of the result import, the wasm files untouched; the bundle already has the one-slice taker
of the section above. Variants are interleaved round by round, one fresh process (Node, or headless
Chrome through `src/test/wasmmix/browser/runPage.mjs`) per sample, us/op. Seven jobs between 22:13
and 23:41, not a quiet window: load 2.5 to 34.6 at their starts and ends, the machine 7 to 8.5 h
after its boot. The scripts were throwaway and are not in the repo.

Alone (the bundle cut before the bench module, one row per process), 7 rounds, medians:

| variant | Node | Chrome |
|---|---|---|
| the built bundle | 0.668 | 0.788 |
| wasm-bindgen | 0.677 | 0.780 |
| the built bundle, its taker doing nothing | 0.313 | 0.292 |
| wasm-bindgen without its `.slice()` | 0.326 | 0.326 |
| the wrapper without the wasm call | 0.041 | 0.033 |
| `HEAPF32.subarray(…).slice()` | 0.685 | 0.786 |
| a heap view cached in a module variable, `.slice(…)` | 0.689 | 0.791 |
| the cached view, `.subarray(…).slice()` | 0.677 | 0.792 |

A second job of the same variants read 0.822 against 0.808 in Chrome, the taker doing nothing 0.300
(its Node rows ranged 0.648 to 1.598 for the built bundle, so they say nothing).

After the earlier rows (the bundle cut after `makeVec 1k`, so `add x1000` to `scaleBox 1k` run
first, as in the bench), Chrome only, medians:

| job | rounds | load before → after | ours | wasm-bindgen | ours above |
|---|---|---|---|---|---|
| 3 | 5 | 3.3 → 34.6 | 1.209 | 1.108 | 9.1% |
| 4 | 7 | 12.4 → 2.5 | 1.181 | 1.095 | 7.9% |
| 5 | 6 | 4.3 → 16.9 | 1.126 | 1.116 | 0.9% |
| A | 12 | 3.3 → 18.2 | 1.172 | 1.122 | 4.5% |
| B | 12 | 14.7 → 9.9 | 1.147 | 1.128 | 1.7% |

(A and B take the median of 12 as the mean of the two middle rounds, and give the earlier rows the
bench's 250 ms rounds; what jobs 3 to 5 gave them the logs do not say.) The wasm part did not move:
the taker doing nothing reads 0.299 after the earlier rows (job 3) against 0.292 and 0.300 alone.
One CPU profile of each arm in that state (job 4, 1.2 s of samples) puts the time in the JS
function that copies: 467 ms in our taker against 452 ms in wasm-bindgen's `makeVec` wrapper, and
168 ms in our two hottest wasm functions against 167 ms in its one.

Tried against the built bundle, and not adopted:

- **A taker with no closure per call.** One module-level taker pushed on `takes`, the import
  replacing the stack top with the taker's result and the wrapper reading it there: in Chrome after
  the earlier rows it read 0.035 lower (below in 9 of 12 rounds) and 0.017 lower (7 of 12), inside
  the rounds' own spread (1.089-1.206 and 1.097-1.252 for the built bundle), and level with
  wasm-bindgen (-0.001 and -0.005). Alone it read 0.670 against 0.647 on Node, above in 6 of 7
  rounds by a median of 0.022 (3.4%), and 0.779 against 0.776 in Chrome. A gain inside the noise in
  one runtime for a loss in the other is no reason to change every result taker. The same taker
  writing a module variable instead read 1.126 against 1.181 (job 4), 1.111 against 1.172 (A) and
  1.114 against 1.147 (B) in Chrome after the earlier rows, and alone 0.827 against 0.788 in
  Chrome and 0.677 against 0.668 on Node.
- **Another copy primitive.** Alone, the last three rows of the first table are within 0.5% of
  the built bundle in Chrome and at most 3.1% above it on Node. After the earlier rows (job 5, 6
  rounds, built bundle 1.126), under one fixed taker the import calls directly: the cached view's
  `.slice` 1.133, a `new Float32Array(k)` filled by `set` of a subarray 1.140, and a view over
  `buffer.slice(q, q + n)` 1.219.

Not measured: a quiet window; which earlier row slows the copy, and whether heap state, garbage
collection or the engine's tiering does it; Node after the earlier rows (one run of the whole
bundle with the stack taker read 0.679); another machine or browser; a typed class other than
`Float32Array`; the compiler tree that built the bundles, which the logs do not name (the host's
installed compiler was `ef8b28e0fdf`); `accept.mjs`, which was not rerun.

## 2026-12-04, m1m, closing quiet run on main `ea0cde52e58`

The command at the top of this file, with `./msc` a candidate built in the same call from tree
`a427742079ce` (main `ea0cde52e58`, which holds the kept `JsFunction`) by the host's installed
compiler `0edda49e39f`. `run-remote.sh --mac --host m1m --quiet 30`, the host empty for the whole
run; load 10.64 before (the candidate build had just ended) and 1.49 after, 0.24 GB of GPU driver
memory in use before the run (`ioreg` `AGXAccelerator` `In use system memory`), Node 24.1.0, Chrome
149.0.7827.114, wasm-bindgen 0.2.130, emcc 5.0.5, median of 5, us/op:

| row | mixed | jsonly | neon | wasmbindgen | mixed-chrome | wasmbindgen-chrome |
|---|---|---|---|---|---|---|
| add x1000 | 2.672 | 0.489 | 40.381 | 2.574 | 3.135 | 3.926 |
| add64 x1000 | 4.921 | 2.419 | 62.461 | 16.06 | 4.281 | 15.51 |
| strLen16 x1000 | 23.14 | 6.279 | 71.858 | 26.07 | 23.734 | 25.398 |
| echo16 x1000 | 128.209 | 0.324 | 85.116 | 150.388 | 128.417 | 203.505 |
| mid x1000 | 5.115 | 0.913 | 370.725 | 321.557 | 5.57 | 207.295 |
| sumVec 1k Array | 1.48 | 2.669 | 52.296 | 1.464 | 1.609 | 1.615 |
| sumSpan 1k Float32Array | 1.026 | 2.674 | 1.036 | 1.004 | 1.026 | 1.006 |
| scaleSpan 1k Float32Array | 0.282 | 0.468 | 0.158 | 0.413 | 0.268 | 0.418 |
| scaleBox 1k held by callee | 0.11 | 0.527 | 0.096 | 0.19 | 0.114 | 0.195 |
| makeVec 1k | 0.642 | 1.284 | 0.767 | 0.888 | 1.181 | 1.093 |
| callback 1k | 6.793 | 0.427 | 49.751 | 114.064 | 8.256 | 118.52 |
| method x1000 | 2.969 | 9.42 | - | 3.325 | 3.543 | 4.752 |
| field x1000 | 1.284 | 9.411 | - | 3.243 | 0.948 | 4.499 |
| construct x1000 | 53.392 | 10.794 | - | 153.278 | 42.77 | 97.267 |
| primes 2M | 5731.733 | 20584.398 | 4431.269 | 5085.15 | 5980.392 | 6120 |

`accept.mjs` exits 0: `accept node: 14/15` with `primes 2M` slower and parked (12.7% above
wasm-bindgen; its record is `docs/WASM.md`, "`primes 2M` against Rust wasm"), `accept chrome: 15/15`.
`add x1000` on Node is 6.2% above wasm-bindgen's recorded 2.515. `makeVec 1k` in Chrome reads 1.181
against 1.093, 8.1% above with a bar of 10%: inside the 0.9% to 9.1% band the trace above gives the
row after the earlier rows, so the next quiet run can land on either side of the bar with no change
in the code.

Not measured: a second quiet run; the machine's time since boot; any row on another machine.
