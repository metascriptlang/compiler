# Moving runtime C to MetaScript — design rules, A/B method, C inventory

What the code cannot say about the std and runtime ports of arc `std-ms-string` (2026-11): the
rules a port follows, the way a port is measured, and which handwritten runtime C stays and why.
Type shapes, signatures and file contents are in the tree; this file names them and stops.
Inventory counts were taken at `1ce6448d6ab` (tree `2960bec7066b`, `wc -l` and `git ls-files`).
Numbers quoted from earlier measurements say so; they were not re-run for this file.

## Design rules

- **Concepts follow the reference's library, one to one.** `Vec<T>` is its seq, `T[N]` its array,
  `Span<T>` its openArray, `Ptr<T>` with `p[a..b]` its toOpenArray, `T[]` its ref seq.
  `Readonly<Span<T>>` is the input of a std routine. `ByteInput` (`std/core/buffer/bytes.cms`) is a
  constraint on a generic wrapper over a non-generic core taking `Readonly<Span<uint8>>`
  (`std/crypto/index.jms` `digest<D extends ByteInput>`), never a parameter type of the core.
- **`Buffer` is Node's: `class Buffer extends Uint8Array`** (`std/core/buffer/type.ms`). `slice` and
  `subarray` share the bytes, `Buffer.from` copies, `adoptBuffer` (`std/core/buffer/bytes.cms`)
  moves bytes a runtime routine produced into one without a copy. A `uint8[]` is not a `Buffer`
  and a `Buffer` is not a `uint8[]`; both directions are compile errors (probe below).
- **A typed array is a view over one `ArrayBuffer`** (`std/core/typed/core.ms`): created by
  length it owns its bytes, and the first `buffer` or `subarray` moves them into a shared
  `ArrayBuffer`, so `buffer` answers one object. Its elements read and write as a `Span` of the
  element type over those bytes, which is what makes it pass to C without a copy. Its view is two
  `int64` fields, `byteStart` and `count`; `byteOffset` and `length` are `number` getters over
  them, and the constructor refuses a view that leaves the payload or misaligns its elements
  (`checkViewBounds`, `1ea8a0a08a8` on `main`).
- **One declaration per host type.** A `@jsHost` class emits no JS of its own; the JS lowering maps
  its members onto the host object (`src/transform/lowering/jsHostLower.ms`
  `lowerJsHostMembers`, called from `src/transform/index.ms`). C, JS and the Raiser read the same
  declaration, so a std fix lands once.
- **A std routine that calls libc reaches compile time through a host routine** named
  `std/<module>.<name>` (`src/raiser/hostTable.ms`: `registerHostFn`, and the `SYSTEM_ROUTED` list
  for the file routines). Without one, a macro that calls the routine is refused naming it
  (`src/test/handoff/macroDiagnostics.ms`, test "macro std tiers").
- **Thread-local state is `@threadLocal let x: T;`, plain data only** (`docs/LANG.md` §A
  thread-local module let; `paper/NIM-REF.md` CK-186). A std module that uses a language piece
  lands after the compiler slice that adds it is synced, because the builder reads the tree's std.
- **A port keeps the pre-port C's contract** and is measured against that C on the same contract
  (below). Where the port differs on purpose, the header or the commit says so.

## Rules a port learned

Each cost a gate or a run. Cards named here live in the workspace compiler inbox
(`~/metascript/.inbox/compiler/`) and go when closed; the fact stands without them.

- **A runtime C body that stays must not call a MetaScript `@exportName` function.** Under
  `--hcr` the kept C is in the core image and the export may be placed in another image, so
  `core.so` links and then fails to load with `undefined symbol` (card
  `2026-11-23-hcr-core-image-links-with-a-c-body-calling-a-metascript-export-it-does-not-hold`;
  `src/compiler/compile.ms` `hcrCoreModules` selects core members by externs, not by calls out of
  kept C). The `hcrIndirect` case of `src/test/hcr/run.ms` is the only check that sees it; it went
  red 3/3 on the bigint slice and green 3/3 on `main` (gate `q1123003132-oci-u`). Move the caller
  too or keep the callee in C. That is why `runtime/bigint/bigint.c` keeps its fatal stops
  (`281287342dd`) and `runtime/promise/drain.c` keeps `msDrainUntilIdle` (stored as a raw function
  pointer by kept `msArmExitDrain`).
- **`@exportName` names a function or a module `let`** (`mangledGlobalName` in
  `src/codegen/c/names.ms`): no `_Noreturn`; `@inline` with it is refused. A `@threadLocal let` can
  carry a runtime slot's name (`msErr`), but under `--hcr` its module must be in the core image for
  the kept C to link it, and the core group is chosen by `@compilerFunc` function externs only
  (`hcrCoreModules`, `src/compiler/compile.ms`); not yet measured with a runtime slot.
- **A body gives the Raiser a separate branch only through `when (raiser) { … } else { … }`.** A std
  routine that reaches a C extern the Raiser has no host bridge for breaks every macro that calls it.
  Example: `std/crypto/pure/secret.cms` `declassify`.
- **An extern type must be declared with the C type's exact width, and its `sizeof` cannot be
  trusted.** `sizeof` of an extern type folds to its MetaScript base on every target (card
  `2026-11-24-sizeof-of-an-extern-type-folds-to-its-metascript-base-not-the-c-type`, open).
  Measured 2026-11-24 with the installed `msc` (`BUILD` binary `5bacb4cbbd6`):
  `extern type CSize: uint64 from "size_t"; console.log(sizeof(CSize));` built with
  `--os=wasm --cpu=wasm32 --emit=c` emits `msIntToString(8)`, where C's `size_t` is 4. Read the
  width from the C side instead, as `std/core/bigint/ops.cms` did while it ran on mbedtls: it took the
  limb width from `extern const limbMax: uint64 from "MBEDTLS_MPI_UINT_MAX"` (`c12a8ed478a`), a macro
  that is `UINT64_MAX` or `UINT32_MAX` by the configuration
  (`vendor/mbedtls/tf-psa-crypto/drivers/builtin/include/mbedtls/private/bignum.h:123-173`), so a
  wasm32 build had 32-bit limbs.
- **A pointer cast of a span reads element 0 under the bounds check**, so an empty span raises in a
  default build and passes in `--danger`. A port that hands a span to C passes null for an empty
  one, as the C did (`std/compress/deflate.cms`; corpus `compressGzipMembers`, case `stream cutbody`:
  red on the C cell without the null, green with it).
- **A guard proves nothing about a module variable or a captured local**, and a fact does not
  survive a call: `offset as int64` after a `fits` call keeps its check in `--release`. Proving
  that through a call is a new mechanism, parked for the person's decision (commits `8c453927cac`,
  `7304d13ce63`, `fdba82c6703`, `56fd0a5d34e`).
- **A call that passes a function pointer to an extern tests the error flag, and a push skipped on that test loses its message.**
  `extern function msLoopOnce(init: CFunction<() => void>)` called as `msLoopOnce(initFn)` emitted
  `if (MS_UNLIKELY(msErr)) goto BeforeRet_;` after the call, and every caller up the chain (`channelOf`, the pushes)
  inherited it. A worker whose thunk threw settles with `msErr` set, so its release and env messages were not queued:
  corpus `promiseAllCrossThread` under SAN exit 13 and `promiseRaceCrossThread` leaked 50 futures (ledger `msFuture
  alloc=601 destroy=551`), green after the parameter became `Ptr<void>` or the callback was named by a header shim
  (rtx, 2026-12-08). The cause is `passesRoutine` in `src/checker/raises.ms:149-156`, read by `classifyTarget` at `:230`: an
  extern call is raising when any argument has a function type, and neither a `NoThrow<CFunction<...>>` parameter nor a
  `x as NoThrow<...>` argument clears it (probe `zprobe/dispatchs3/nothrowParam.ms`: all three forms emit
  `if (MS_UNLIKELY(msErr))` after the call). The shim and the `Ptr<void>` parameters wait on a compiler fix that reads the
  callee's parameter type (pin `c/dispatchLoopIsStd`, "no call of the channel module tests the error flag"). A C body the port
  replaces tests no flag, so grep the emitted unit for `MS_UNLIKELY(msErr)` before trusting a port of a push.
- **A `Vec<uint8>` grown in 32 KB steps costs 7x more with `--lto=off` on Linux** (83 us with LTO,
  594 us without, to 4 MB; card `2026-11-20-growing-a-vec-uint8-in-32-kb-steps-costs-7x-more-with-lto-off-on-linux`).
  A port that builds an output queue reserves once, or its `--lto=off` cell reads slower than C.
- **A string append reports the destination's growth in the length it returns**; pinned by corpus
  for the one-byte case (`b5cfb104230`).
- **Do not drop a lookahead from both backends on one backend's measurement.** The UTF-8 decoder's
  3-byte ASCII lookahead was 1.46-2.71x slower on C and is gone there; on JS (rtx, node 24, n=11)
  removing it was 0.51x on mixed text but 1.03x on pure ASCII, so JS keeps it (`70f8e6c601a`,
  `488aa8aed11`).

## The A/B method

A port is done when no op measured slower than the pre-port C, in `--danger` and in `--release`,
on a quiet same-layout run. Compare the port to a control that is the pre-port C compiled into
the same program.

1. **Control**: the old C as a `control.cms` beside the port (`@include` of a copy of the old
   header), same layout, same build flags, same input, same contract at the boundary. A control
   that does less than the port is the wrong comparison: a first readFile A/B without `utf8Text`
   on the C side read 1.2-2.8x and meant nothing.
2. **Same host, interleaved**: C and port alternate inside one run on one machine, so load and
   frequency drift hit both. Never compare a number from one host or hour with another's.
3. **Median of at least 5** repetitions; quote the median and the spread. (The cells in
   the earlier measurements below are the minimum of 7 to 21 interleaved runs, which the writers
   reported; a new cell reports the median and may add the minimum.)
4. **Quiet window**: read the load before and after and write it beside the number. A cell
   that reads high is rerun alone before it is believed: an rtx `--lto` outlier of 1.285 reran at
   min 1.009, mean 1.001 at 15 interleaved runs and was load.
5. **Both modes**: `--danger` and `--release`; the checks `--release` keeps (overflow, bounds)
   are the usual cost. Name LTO (`--lto=off` is its own cell; it exposes costs LTO hides, as the
   Vec growth above).
6. **Machine code before timing** when the question is whether an access costs anything: compile
   the C and the `.cms` form under the same flags and diff the normalized assembly. A `.cms`
   read and write of a C thread-local through `extern let` compiled to the same instructions as the
   C at `-O3` (arm64, Apple clang); under `--release` it adds one `adds` and `b.vs` to
   `msRaiseOverflow` per signed add.
7. **Each cell names its tree** (`git rev-parse HEAD^{tree}`) and its host, and notes what it did
   not cover (a platform, a mode, an input size).

Quoted from the arc's findings (taken at the commit named, not re-run now):

| Port | Result vs the pre-port C | Host, mode, n |
|---|---|---|
| process (`603a4051ab3..9278f4a24b7`) | 0.80-1.006 | m1m, danger, n=11, load about 22 |
| utf8 decode vs `msStringFromUtf8Lossy` (`488aa8aed11`) | mixed 0.57-0.63, CJK 0.69-0.76, ASCII 0.16-0.30 | m1m |
| readFile (`a3a97a2492a`) | m1m 0.97-1.00, rtx 1.00-1.005 | 1 KiB, 64 KiB, 4 MiB |
| inflate and deflate (`74abbc2d508`, `aef232e24cf`) | rtx 0.68-1.035; d87 default LTO deflate small 0.482 to text 1.020; the cell above 1.0 is inflate d87 1.05-1.09 | min of 7, danger and release, load 7-20 |
| zip (`7909ef0f1ad`) | every cell at or under 1.0 after the rtx rerun | min of 7 |
| Buffer field ops, tree `21c707deae2` | fill 16 B 1.29, 256 B 1.57; `writeUInt32LE` 1.07-1.13; fixed-width reads at 256 B and up 0.74-0.96 | m1m, median of 5, `--release` not run |
| Buffer field ops in `--release`, tree `fe470835e6b` | readUInt8 1.43-1.44, readUInt32LE 1.12-1.30, writeUInt32LE 1.35-1.50, readDoubleLE 0.94-1.25; the loop differs from `--danger` by the `offset < 2^63` compare of `offset as int64` | m1m, default LTO, median of 7, load 9-14 |
| Buffer field ops, offset converted once under constant bounds (`fieldStart`, `std/core/buffer/index.cms`) | m1m `--release` and `--danger` alike: readUInt8 1.01-1.06, readUInt32LE 1.03-1.06, writeUInt32LE 0.87-1.00, readDoubleLE 0.94-1.01; rtx 0.75-1.07 | m1m default LTO, median of 9, load 4-5; rtx load 19-35, so its cells are noisy |
| timers of the threaded dispatcher (`f24e5e2d2ae`; `dispatchFull.c` 1546 to 1224 lines, `dispatch.cms` 441 to 814) | 300k timers on the main thread: danger 1.008 (control 1.017), release 0.904 (control 0.941); 4 workers x 100k timers: danger 1.052 (control 1.115), release 0.969 (control 0.985); the control's spread covers each gap | rtx, `--lto=off`, median of 11 interleaved, load 22-25; no instruction counts (`perf` was unavailable); m1m not measured |

The rows that stay above 1.0 are open work, not accepted loss: the card of the arc names them.

`fill` (2026-11-27, tree `4104f6871068`, `zprobe/fill2/final.sh`, old and new std interleaved in one
run, median of 9). `Uint8Array.fill` used to round its range and its element through `number` and
range-check each conversion; it now holds them as `int64` behind guards the compiler proves
(`relativeWhole`, `wrapUint8` in `std/core/typed/core.ms`, pin `c/typedArrayFillIntegerDomain`), so
`--release` emits no check in it. Against `ctlBufferFill` (integer arguments, no relative index):

| host | 16 B before → after | 256 B before → after | 16 KiB after | `fill` inlined |
|---|---|---|---|---|
| rtx x86, load 3 | 1.28-1.45 → 1.06-1.20 | 1.29-1.43 → 1.05-1.18 | 0.99-1.03 | release-thin, danger-thin |
| m1m arm64, load 12-18 | 1.29-1.63 → 1.27-1.42 | 1.65-1.74 → 1.31-1.48 | 1.03-1.04 | none |

Against a C control with `fill`'s own contract (number arguments, relative index): rtx 0.97-1.04,
m1m 1.00-1.40. Every cell left above 1.10 is one where clang keeps `fill` out of line: the same std
inlines on x86 thin LTO and reads 0.99-1.08 there, and inlines nowhere on arm64. `@inline` cannot
be written on an instance method (`inlineMemberMisuse`, `src/checker/decoratorHelpers.ms`); that
is the open decision, not std's shape. Tried and dropped: an integer fast path in front of a slow
path, 1.33-1.50 on m1m.

The 16 B cells of the 4- and 8-byte field ops in the 34-op bench (1.09-1.23 on m1m) time the
caller, not the op (2026-11-27, m1m, installed msc `2146a812ad9`, median of 9, load 3-16,
`zprobe/cell16/`). A function that calls an op that can raise reads the thread-local error flag
after it, and clang resolves the flag's address and the exception slot's once per call of that
function, each an indirect call on macOS arm64 (0.52-0.62 ns each). The control's call site reads
no flag, so a `sweep` of 2 or 4 ops carries two lookups the C arm lacks; per op the port runs
21-22 instructions against the control's 26-27. With the same two reads in the C arm the cells read
0.88-1.03 (`--lto=off` 0.89-0.91); with the sweep inlined into the timed loop 0.85-1.06. The one-op
loops read 0.94-1.06 because there each arm has its own frame and the C arm saves three more
register pairs. Measure a 16 B cell with the sweep inlined or with a control whose call site reads
the flag. The second lookup is the store of the exception slot at the throw site (`genThrowStmt`,
`src/codegen/c/statements.ms`), which clang hoists into the loop preheader; not changed here.

Buffer byte search (2026-11-27, `zprobe/bufsearch/final.sh`, old and new std interleaved, median of 9,
iterations set for about 40 ms a run: the 2026-11-25 counts timed 60-130 us windows, which made the rtx
`lastIndexOf` 16 KiB cell read 1.17-1.25). `lastIndexOf` and Buffer's own `indexOf` converted value and
offset under a range check; both now sit under bounds the compiler proves, and a value past 2^53, NaN or
an infinity takes a `@noinline` helper reached only as a returned call (called mid-path it made clang save
six registers on every call: 1.78). m1m (load 2-26): `lastIndexOf` `--release --lto=off` 1.07 to 1.00 at
every size; Buffer `indexOf` release-thin 1.17-1.25 to 0.97-1.06. Those inputs now give Node's answer
(low byte of the truncated value, a NaN offset at the start of the direction) instead of a RangeError;
corpus `bufferSearchNumberDomain`, pin `c/bufferSearchChecks`. In the 34-op bench `buf.indexOf(255, i % 3)`
has an int32 offset and resolves to the `Span<uint8>` overload, not Buffer's. Still above 1.05 on m1m:
`swap32` `--release --lto=off` 16 B 1.11-1.12, `bufReverse` 1.04-1.07, the Span `indexOf` at 256 B 1.06.
They read the bytes through `msArrDataAtEither` (`runtime/core/array.h`), which compiles to a branch where
the control's view compiles to `csel`; a `csel` form brings them to 1.00 but moves the inlined `reverse`
from 0.86-0.89 to 1.02-1.05 (m1m) and 0.93 to 1.14 (rtx danger), so it waits for the owner of `array.h`.

base64 in `--release` against the pre-port codec (2026-11-25, `zprobe/b64/run.sh`, 1 B to 1 MiB):
`encodeBase64` 0.97-1.04 on m1m and 0.84-1.06 on rtx, the bare kernel 0.88-1.02 and 0.83-1.06, the
scalar tail at 1 MiB 0.97-1.02 and 0.95. Only `--lto=off` on rtx keeps the scalar tail at 1 MiB above
(1.08 [0.67-1.60], load 22); its digit tables are module `const` arrays emitted as writable globals, and
the port's own A/B read 0.95 with static tables in their place.

## BigInt on the MetaScript kernel

Until 2026-11-28 the `bigint` of the C backend was a cell around mbedtls's `mbedtls_mpi` (a second
allocation for the limbs) and `std/core/bigint/ops.cms` called `mbedtls_mpi_*`. It is now a port of
V8's bigint library and value layer (node `deps/v8/src/bigint` and `deps/v8/src/objects/bigint.cc`,
node commit `05f8772096f`; licence `std/core/bigint/LICENSE.v8`): the kernel
`std/core/bigint/{digits,multiply,divide,bitwise}.ms` over `Span<uint64>`, the value layer
`cell.cms`, `ops.cms`, `bits.cms`, `convert.cms`, `text.cms`, the cell in `runtime/bigint/bigint.h`.
No std module compiles mbedtls any more: `nm` of a hello program, of a bigint program and of a
second- and third-stage `msc` shows 0 `mbedtls_` symbols (rtx, Linux; a bigint program built by the
installed `msc` `2146a812ad9` shows 14 on m1m).

Why V8's library and not another (compared 2026-11-27, one Mac, same operands and checksums):
- a copy of the 20 `mbedtls_mpi_*` primitives would keep two allocations per value, bitwise through
  byte arrays and the slow division;
- Go's `math/big` is a mutable-receiver model: a fresh `Add` is 2 allocations, `And` of two
  negatives 5;
- Zig's `std.math.big` is the same family as V8's library layer, 1.4-1.6x slower on the large
  multiply and divide rows, with a quadratic to-string;
- two's complement cells (QuickJS-ng, Hermes) would turn over every sign-magnitude routine.
The crypto bignum `std/crypto/pure/ff.ms` shares nothing with it: V8's library is not constant time
(early exits, trimming, size-dependent algorithms).

Measured with `src/bench/bigint/rows.ms`, ns per operation, m1m (Apple M1 Pro), `--release`, a busy
host (load 41 before, 16 after, 8 cores): before is the installed `msc` `2146a812ad9` (mbedtls), after
a candidate of tree `991962d7e1eb`, both binaries run three times interleaved in one job, checksums
equal on every row. Two earlier runs at load 4-16 read the same ratios.

| row | before | after |
|---|---|---|
| add, 128-bit | 63.3-64.3 | 20.2 |
| multiply then modulo, 256-bit | 715-719 | 228 |
| multiply, 4096-bit | 2886-2913 | 1866-1902 |
| divide, 8192 by 4096-bit | 77167-77292 | 8592-8623 |
| decimal to-string, 8192-bit | 106738-106900 | 98394-98477 |
| parse decimal, 8192-bit | 20955-21057 | 13460-13493 |

The kernel alone, operands and result preallocated (`src/bench/bigint/kernel.ms`, m1m, load 14-19):
`--release` over `--danger` was 1.15 (multiply-modulo) to 1.8 (multiply) with plain span loops, e.g. add
5.5 against 4.5 ns and 64x64-digit multiply 5629 against 3209 ns, where the mbedtls build took 2864. With
the schoolbook inner loop read through raw pointers and Karatsuba from 34 digits, 64x64 is 2541-2581 ns
in `--release` against 2953-3014 for mbedtls in the same run; 16x16 and 32x32 tie it (204-213 against
211-214, 756-766 against 745-759), mbedtls's multiply loop being assembly.

What cost a run:
- **The compiler's guard facts do not relate two spans.** After `if (result.length < digits.length)
  throw …`, a loop over `digits.length` still emits `msSpanAccess(result, i)`. A test in the loop body
  or a doubled loop condition only moves the compare and stays under `--danger`, so the loops keep
  the reference's shape behind the guard and only the schoolbook inner loop reads raw pointers.
- **Decimal to-string by 10^19 chunks read 106-110 us against 104-106 for mbedtls** (m1m, load 4-6):
  each chunk went through the portable 128-by-64 division. V8's decimal path (`tostring.cc`
  `DivideByMagic`) divides by the constant 10^9 in half-digit steps so the C compiler multiplies
  instead; that is the row above (95.7-97.1 against 103.8 in the run at that load).
- **V8's `ProcessorImpl::Modulo` writes the divisor when the dividend is smaller**
  (`bigint-internal.cc:99-101`); it is unreachable there, `BigInt::Remainder` returns first. The port
  writes the dividend.
- **HCR compiles every entry of `HCR_SHARED_NATIVE_SOURCES`** (`src/compiler/compile.ms`) whether a
  module asks for it or not, so the four mbedtls entries went with the swap; `hcrIndirect` failed at
  link with them.
- **A slice of `Readonly<Ptr<T>>` drops `const` in the emitted C** (compiler inbox
  `2026-11-28-slicing-a-readonly-ptr-drops-const-in-c`), an error under
  `-Werror=incompatible-pointer-types`, which only `src/test/nativeBuildBoundary.ms` builds with;
  `cell.cms` `digitsPtr` returns a plain pointer until it is fixed. The same file built
  `runtime/crypto/mbedtls/wasiPlatform.c`, the WASI clock and entropy hooks of mbedtls, through the old
  bigint module; with no consumer left it and its two cases are gone.
- **A heap class in a prelude module costs HCR users a reload.** HCR counts the live values of a user
  class through every object type whose leading field names match it (`src/compiler/hcrCount.ms`
  `viewsAs`), and a prelude type is outside its registry, so a user class `{ n }` could no longer be
  reloaded once the FFT port added `class FftContainer { n, k, ... }`: the runtime asked for a restart
  with "may also be viewed through 'FftContainer'". The land gate caught it as `hcrRunEvents`, 5 of 5 red
  on the slice and 0 of 5 on main; the ready proof had run `hcrIndirect` only. The container is a struct
  built by `fftContainer(n, k)`. A prelude change that adds a type runs `hcrRunEvents` before submit.
- **A self tail call that passes a view of a local reads the local after it is freed** on C (compiler
  inbox `2026-11-28-self-tail-call-passes-views-of-freed-locals`; JS prints the right value).
  `toStringFast.ms` `processLevel` binds its last recursive call to a local until that is fixed.
- **`msc check` of a file under `std/` with the installed `msc` checks the installed copy of that
  module**, not the tree's: a deliberate type error in a lane's `std/core/bigint` passed. A compiler at
  the tree root reads the tree's std; `cp "$(command -v msc)" msc` there is enough for a std-only change.

The size limit is V8's: 2^30 bits (`kMaxLengthBits`, node `deps/v8/src/objects/bigint.h` at
05f8772096f), 16777216 digits on every target, wasm32 included, so C and JS on node refuse the same
values. The rule is V8's too, a length known before the digits are computed, not whether the value would
fit: a same-sign sum takes one digit more than its longer operand, so `(1n << 1073741823n) + 1n` raises
`Maximum BigInt size exceeded` in node although 2^1073741823 + 1 has 2^30 bits (`objects/bigint.cc`
`BigInt::Add`, `MutableBigInt::New`); the first port of the cap tested the carry instead and returned
the sum. Corpus `bigintPastSizeLimitThrowsRangeError` prints thirteen edge lines (shift, sum, product,
power, `asUintN`, `asIntN` at and past the cap) and the runner compares them across C, `--danger`, JS
and ESM: identical on m1m, a candidate of tree `83b9c1bbb2dc` plus the cap change, 2026-11-28. Until
then the limit was 10000 digits, what mbedtls's `MBEDTLS_MPI_MAX_LIMBS` allowed.

A value at the cap is 128 MB and a copy duplicates it; `1n << 1073741823n` took 21 ms on C and on node
(d87, 2026-11-28).

Past the sizes where schoolbook division, Karatsuba multiplication and chunk-at-a-time text are enough,
the kernel runs V8's algorithms at V8's thresholds (node builds V8 with `v8_advanced_bigint_algorithms`,
`tools/v8_gypfiles/features.gypi`; thresholds in `deps/v8/src/bigint/bigint-internal.h` and `bigint.h`):
Burnikel-Ziegler division from 57 divisor digits and Barrett from 13310 (`divideBurnikel.ms`,
`divideBarrett.ms`), Toom-Cook multiplication from 193 digits and FFT modulo 2^(64k)+1 from 1500
(`multiply.ms`, `multiplyFft.ms`), divide-and-conquer to-string from 43 digits and balanced from-string
from 300 parts (`toStringFast.ms`, `fromStringLarge.ms`). V8's interrupt and work-estimate calls are not
ported. One addition: `start` of an FFT container falls back to the general start when an operand is
shorter than one chunk, where V8's unrolled first step would read past it.

`src/bench/bigint/sizes.ms`, dense operands, `msc run --release` then `msc run --target=js` of the same
file, a candidate of tree `eb6bfe14be38`, 2026-11-28, two rounds a backend in one job a host, the lower
round, ms as "C, node". Every row's checksum is the same on both backends. Neither host was quiet: rtx
(Ryzen 9 9950X, Linux) at load 21-27 of 32 threads, m1m (M1 Pro) at load 13-16 of 8 cores.

| bits | rtx `a * b` | rtx `a / b` | rtx to-string | rtx parse | m1m `a * b` | m1m `a / b` | m1m to-string | m1m parse |
|---|---|---|---|---|---|---|---|---|
| 64 000 | 0.1, 0.2 | 0.1, 0.2 | 0.5, 0.8 | 0.2, 0.3 | 0.2, 0.2 | 0.2, 0.2 | 0.8, 0.8 | 0.3, 0.3 |
| 256 000 | 0.7, 1.0 | 0.9, 1.5 | 3.9, 6.6 | 1.5, 2.3 | 1.1, 1.0 | 1.5, 1.5 | 6.1, 6.0 | 2.4, 2.2 |
| 1 024 000 | 3.5, 5.6 | 6.3, 9.5 | 24.0, 35.1 | 9.5, 13.7 | 5.5, 5.5 | 9.7, 9.6 | 36.3, 35.4 | 14.9, 13.9 |
| 4 096 000 | 15.9, 26.4 | 35.1, 56.0 | 132.4, 196.6 | 54.3, 81.9 | 24.8, 25.4 | 54.3, 54.9 | 198.7, 195.4 | 83.7, 80.1 |
| 16 384 000 | 71.4, 116.5 | 158.8, 251.6 | 706.8, 1085.8 | 297.5, 442.9 | 106.6, 109.2 | 244.3, 248.0 | 1063.6, 1051.6 | 450.4, 434.7 |

The divisor has half the dividend's bits. Before the ports, the same bench on rtx, a candidate of main
`5406de33d80` with only the multiplication port added, took 1403 ms for the 4 096 000-bit division,
19 493 ms for its to-string and 1610 ms for its parse; in the multiplication
port's own runs on d87, Karatsuba alone took 215 ms for a product of two dense 64 000-digit operands,
where the port takes 33. The table the cap slice first put here measured `(1n << n) - c` operands, which
are nearly all ones and zero every Karatsuba middle product: it showed multiplication 4 times behind
node at 65 M bits where dense operands were about 25 times behind. Measure with dense operands.

Checks that judge the port from outside it: `src/test/c/bigintKernelOracle.ms` compares the kernel
with mbedtls, which it compiles itself as a test-only oracle; corpus `bigintOperationSweep` carries
the lines node's BigInt prints and was green on the mbedtls build before the swap. Not measured: a
quiet window, the size rows on Windows, the digit division with `divq` in place of the portable path.

## Runtime C inventory

122 handwritten `.c` and `.h` files, 31292 lines, under `runtime/` excluding `freestanding/`
(`git ls-files runtime | grep -E '\.(c|h)$' | grep -v freestanding`, recounted 2026-11-28 at tree
`991962d7e1eb` for the total, crypto and bigint; the other directories as of 2026-11-27, tree
`4104f6871068`). By directory: crypto 41 files 5354 lines, promise 19 / 7061, core 20 / 5117, io 5 /
2354, actor 4 / 3023, net 2 / 649, solana 3 / 557, fs 3 / 444, compress 2 / 183, arbitrum 2 / 126,
bigint 2 / 111, raiser 1, and 18 files at the top level. A file is **ported** (gone or reduced; the commit), **kept** (a named reason a MetaScript
body cannot say), or **owned** by another arc (ask it first).

### Ported or reduced

Gone (`git log main --diff-filter=D -- <path>` names the commit):

| File | Landed |
|---|---|
| `promise/dispatchWasm.c` | `bc47e8766e7` (loop in `std/core/promise/dispatchWasm.cms`) |
| `core/vmString.h` | `61512d87685` |
| `core/test.h` | `2cc1ea1f0bd` (runner `std/test/runner.cms`) |
| `io/streams.h` | `e03f462de23` |
| `core/datetime.c`, `datetime.h` | `b4e28134771` |
| `promise/combinator.c` | `a09d1a7dd1e` |
| `compress/zip.c`, `zip.h` | `7909ef0f1ad` |
| `compress/deflate.c`, `deflate.h` | `aef232e24cf` |
| `compress/inflate.c`, `inflate.h` | `74abbc2d508` |
| `core/random.h` | `32ca9fd19a0` |
| `process.h`, `processEnv.h` | `4b9d27075bb` |
| `core/stringCase.c`, `stringCaseTables.h` | `c48b0d21497` |
| `core/abort.h` | `b2f2b0196de` |
| `promise/moduleEval.c` | `0e5f1a6a8ac` (an empty file) |
| `promise/selectorPoll.c` | `3bd55bd1c00c` adds `std/core/promise/selectorPoll.cms` (the WSAPoll selector, built for Windows only; the C's POSIX fallback for a target msc does not list is dropped; the C file stays empty because the synced compiler still lists it; pin `src/test/c/selectorPollIsStd.ms`, green on d87 and red on the old files; corpus `selectorRegisterPollUnregister` green on c and danger; the unit is 538 emitted lines against the C's 155; on d87 `.text` is 902 bytes new against 872 old at the -O3 object and 970 against 872 at the -O2 object, the extra being the unreferenced `Selector` copy and destroy hooks and two init functions, because `pollFind` and `eventsToPoll` are `@inline` and emitted `static inline` as the C's own `static` helpers; the eight `msSelector*` routines match the C in instructions except Poll 71 against 77 at -O3 and 78 against 77 at -O2, and Register 89 against 89 at -O3 and 95 against 91 at -O2, with no extra work in the emitted C) |
| `drc.h` accessor shims (820-899, the std-only subset) | `72e1151543d7` moves the thresholds into `collect.cms`, `msType{Trace,Custody,Reach}Visit`, `msTypeHasFinalize` and `msTypeFinalize` into `types.cms` over four new `TypeInfo` fields read by name, and the drop slots into `drop.cms` as `Ptr<void>` words; every function-pointer call is `NoThrow`, so the drop, collect and immortal units hold no `msErr` test (old 1, 0, 2). `drc.h` loses 17 shims and gains `_Static_assert(sizeof(msDropSlot) == sizeof(void*))`; `msCellSeqPushCell`, the `msStat*`, `msRootGuard*` and `msLedger*` wrappers and the dispatch macros stay with the rc ops (pin `src/test/c/drcLedgerIsStd.ms`, 6 of 6 on the port, 2 red on the same compiler with std and runtime reverted; guards, 24 corpus cells, `hcrCoreGroup`, and a self-host g2 equal to g3 over 680 emitted files, rtx and d87, 2026-12-10). Static instruction counts on rtx, old / new: `--danger --lto=off` `msDropDefer` 83 / 68, `msOrcCollect` 80 / 70, drop `run` 233 / 234, `msDropEdgeSlow` 126 / 126; thin `msDropDefer` 70 / 63, `msDropEdgeSlow` 388 / 389, `msOrcCollect` 61 / 65; `--release` `msDropEdgeSlow` 318 / 319, `msOrcCollect` 61 / 65. The `msOrcCollect` +4 is the threshold shrink: the C's `t = t / 3 * 2; return t < 16 ? 16 : t` compiles to a compare and `cmovge`, while `thresholdShrunk` is emitted as `if (!(shrunk < 16)) goto L; return 16; L: return shrunk;` and clang keeps a `jl` branch and reloads the constant; the same compare, multiply and select, a branch where the C had a select, and the emitted C of the call sites is identical but for the callee name. Interleaved timing of the bench (rtx, load 10 before and 9.6 after, so not quiet, old / new / new copy / old copy, 13 rounds, median of ms with min to max): `--danger --lto=off` 39.0 (33.5-43.5) / 37.4 (33.7-45.1) / 35.2 (34.2-44.4) / 37.3 (33.9-46.2), `--danger` thin 41.8 (35.0-48.3) / 39.1 (33.1-50.1) / 37.4 (31.8-45.1) / 36.9 (34.2-42.7), `--release` 39.9 (33.7-54.2) / 41.8 (33.0-51.1) / 40.0 (32.2-51.2) / 37.0 (32.6-65.0); the same binary read 2 to 5 ms apart from its copy, so no difference between old and new is resolved at this load. Not measured: a quiet-host run time, Windows or macOS machine code, wasm32 beyond the static assert |
| `promise/awaitGroup.h` (five inlines) | the group's result, timed-out, set-done-future and cancel-check reads and the fused slot's result are `@compilerFunc @inline` bodies in `std/core/promise/awaitGroup.cms` (`msAwaitGroupResult`, `msAwaitGroupTimedOut`, `msAwaitGroupSetDoneFut`, `msSpawnCheckCancel`, `msAwaitSlotResult`), each calling module gets its own static inline copy; 60 header lines and the five `extern` declarations in `std/core/system/index.ms` are gone, no kept C names them. Pin `src/test/c/awaitGroupReadsAreStd.ms` 3 of 3 on the candidate and 0 of 3 on the arc tip (rtx, 2026-12-10). An await/spawn fan-in program (sync `Promise.all`, fused slot, timed slot with a loop, async `Promise.all`) compiled by the old and the new compiler reads the same machine code: the whole-binary instruction count and every named function equal in `--danger --lto=off` 25951, `--danger` thin 23335, `--release` thin 22718, `--release --lto=off` 25084 (rtx x86_64, `objdump`). Corpus await, spawn and waitGroup programs, c and danger: 298 pass, 1 fail (`409-awaitStructActorSpawn` danger, atomics 185 over 183, the same on the arc tip), 2 xfail; TSan build of a 2000-round fan-in: 0 warnings; self-host `g2 == g3` byte-identical; `hcrCoreGroup` ok. A value-returning timed closure with a loop does not compile on the arc tip either (`return;` injected by `cancelSafePoints.ms` into an `int32` closure); the pin and the count program use a void closure. On d87 (Windows, plain `--danger` candidate, 2026-12-10) the pin is 3 of 3, `awaitGroupIsStd` 2 of 2, and the fan-in program built with the `msEnsureLoopChannel` branch and printed `5 2 3`. The guard `publishCountsBeforeVisible` matches the std-mangled names: red on the arc tip (0 actor sends found, a pattern broken by the actor port), green on the candidate, red again when the transform's `msAwaitGroupSetDoneFut` statement is removed (rtx). Not measured: arm64, run time, Windows instruction counts |
| `actor/selector.h` bridge | the int64-handle selector API (`msSelectorOpen`, `Close`, `Add`, `Modify`, `Remove`, `Wait`, `EventFd`, `EventFlags`) and its `_msEvtBuf` thread-local move into `std/runtime/selector.cms`, which calls the std backends' `msSelectorCreate`, `Register`, `Update`, `Unregister`, `Poll` directly and owns the 64-event buffer as `@threadLocal let`; `selector.h` 115 to 62 lines, declarations only; `actor.c` and `hcrTls.h` drop the buffer; `std/http/server.cms` drops eight externs nothing called (pin `src/test/c/selectorBridgeIsStd.ms`, red 2 of 2 on the arc-tip files, green on rtx and on m1m; corpus `selectorRegisterPollUnregister`, `waitRunsOnlyTheAwaitedSpawn`, `httpServeListenSignal` green on c and danger on both; instructions old equal new at `--danger --lto=off` (`selectorPoll` 29, `eventFd` 10, `eventFlags` 9, `selectorRegister` 3, `msSelectorPoll` 112), thin (`msSelectorPoll` 102) and release (104); hcr four cases ok; gen2 equals gen3; not run: Windows, a quiet host) |

Reduced, the rest kept below: `os.h` 31 lines (`444fbd2db0f`; only the Windows release call);
`promise/locked.h` 169 to 77 lines (the ticket lock, `msLockedSelf` and the three `Locked<T>` entry points are
`std/core/promise/locked.cms`; the atomic-load macro, cpu-relax and the futex calls stay because `awaitGroup.h` and
`core/system.c` call them by name, and the futex calls take `void*` so a std `Atomic<int32>` cell passes without a cast);
`net/socket.h` 687 to 230 lines (`10201ecea3a..fcbad015f9d`); `bigint/bigint.c` 34 lines
(`e2318c1a1be`, `281287342dd`, `c12a8ed478a`, then the kernel swap below); `fs` readFile (`a3a97a2492a`);
`core/system.c` exception clearing, `msExit`, `msNumLitConv` (`3ff4e63eccc`); the string append
path (`b5cfb104230`); `allocatorPages.c` 261 to 44 lines: the page source and discard calls for Windows, POSIX
(Apple `MADV_FREE_REUSABLE` branch included) and bare wasm32 are `std/core/system/heap/pages.cms`; the static
arena stays C because the earlier form with the arena in std put it into the bss of the
`-DMS_HEAP_USE_MALLOC=1` bare debug build, which never uses it (344 to 266296 bytes, rtx); with the arena in C that
build's bss is 344 again (`size`, rtx).
The rounding guard observes the real `madvise`/`mprotect` through `--passC=-Dmadvise=...` interposition,
built `--lto=off` because the Apple linker drops the interposed `mprotect` definition under LTO (symptom
measured on m1m; cause not traced).

Pool and dispatcher counters as `Atomic<T>` cells (2026-12-08, rtx x86_64, `--lto=off`, old = arc tip, new = the move; pins `c/poolIsStd` 11 of 11 green and 1 of 11 red on the old std, `c/dispatchLoopIsStd` 8 of 8 and 1 of 8 red): `pool.cms` `busyCount`, `threadCount`, `workerCount`, `stealWanted`, `starvedReported` and `dispatch.cms` `timerSeq` (and, under `when (windows)`, `futureInit`, emitted but not run) are `Atomic<int32>`, `Atomic<boolean>` or `Atomic<int64>` module lets at the orders the C builtins had. Stay as they were: `pendingCount` (`runtime/promise/pool.c` reads it as a bare `_Atomic(int32_t)` symbol, and a struct cell has another C type), `sparesActive`, `sparesWanted`, `sparesEnRoute` (each access between `poolLock` and `poolUnlock`), `workersWanted` (set and read before any pool thread exists), the five `AtomicPtr` cells (a pointer `T` is not supported yet), `actorWake` and `schedWakeEngine` (arrays of cells). `--danger` and `--release`: `workerMain` 406 and 402 instructions, `msPoolBusyInc`, `runEdgeQueued`, `msPoolRunEdge`, `starved`, `msDispatcherCallSoon` identical to the old listing and the same atomic instructions; `msPoolBusyDec` 22 to 24 and `msPoolSubmit`, `compensateStart` one more (`cmp (%rcx),%eax` became `mov` and `cmp`: the relaxed load of `workerCount` is a separate instruction), each with its one `lock cmpxchg` or the unchanged pair. Spawn/await of 200k tasks, 4-wide fan-out of 60k rounds and 100k `Promise.all` steps, old / new / same-tree control medians of 13 (fan-out 21) at load 11: spawn danger 39.8 / 40.0 / 39.8 ms, release 13.5 / 13.4 / 13.5; fan-out danger 71.7 / 71.2 / 71.2, release 80.9 / 76.0 / 75.9; Promise.all danger 29.1 / 29.4 / 29.1, release 13.4 / 13.6 / 13.5; the control's spread covers each gap. Corpus 24 spawn, actor, timer and promise programs: 97 pass on every cell, 114 on the Raiser, 22 of 23 under ASan (`759-spawnMoveList` fails identically on the old tree), five corpus programs and the fan-out clean under TSan. Not measured: arm64 machine code, Windows run, a quiet host.

Ticket lock as `Atomic<T>` cells (2026-12-10, base = arc tip `35f27aa4fddb`; pin `c/lockIsStd`, 0 of 3 on the old tree on d87 and 3 of 3 on rtx and d87): `std/core/promise/locked.cms` holds `TicketLock` (`Atomic<int32>` tickets, `Atomic<int64>` holder), `ticketAcquire`, `ticketRelease`, `lockedSelf` and the `Locked<T>` entry points; `pool.cms`, `dispatch.cms`, `moduleEval.cms`, `loop.cms`, `process/locks.cms` and the Windows console gate import them. Orders are the header's: seq_cst on the ticket `fetchAdd` and on every `nowServing` or `nextTicket` access, relaxed on the holder; the pin reads each from the emitted C. The compiler's `Locked` cell keeps its three plain leading fields and the std struct views them by cast, as the C did; a module `let` of `TicketLock` is built by `newTicketLock()` because `Atomic` fields are private. Instruction counts of the two routines in a `@noinline` wrapper, old header C and new std in one binary: x86_64 (rtx, `objdump`) acquire 78, 69, 69 and release 31, 31, 31 for `--danger --lto=off`, `--danger` thin and `--release`, equal to the old; arm64 (macOS, `llvm-objdump`) acquire 63, 61, 61 and release 13, 13, 13, equal to the old. Contended A/B, 4 threads x 200k lock/unlock around a shared counter, 41 rounds, arms rotated each round, old header C and the same old C again as the same-binary control, rtx x86_64 at load 18-25 on 8 CPUs (not quiet), median ms [p25-p75], new / old / old again: `--danger --lto=off` 232.7 [187-244] / 233.2 [210-242] / 239.0 [194-243]; `--danger` 169.0 [163-181] / 167.1 [157-180] / 170.4 [156-184]; `--release` 168.8 [162-181] / 174.9 [165-187] / 166.6 [162-191]. The old arm against itself differs by 2.5, 2.0 and 4.7 percent, so the new arm's gaps of 0.2, 1.1 and 3.5 percent under are inside the control. Corpus 14 programs that hold a `Locked` cell (`405`, `411`, the re-entry stops, the spawn, actor and http programs): 50 of 50 cells on rtx, 48 of 49 on d87 (`405` danger has no `@maxatomics(windows)`), TSan clean on `405` and `411`. On macOS arm64 `405` danger counts 291 atomic instructions against its budget of 284: the arc tip already counts 287, the step adds one function to the list, `lockedRelease` of the `Counter` payload with 4 atomic instructions, and the other entries are the tip's. `hcrCoreGroup` lists `locked.cms` beside `future.cms`, because the core pool and dispatcher modules call `newTicketLock`. `std/atomic`'s unreachable `onCopy` body is `unreachable(...)` instead of `throw new Error(...)`: an `--os=windows` build of a one-line program stopped with `Undefined variable 'Error'` in `onCopy<int32>` once the console module's gate reached `Atomic<int32>` through `locked.cms`, and built after the change; the body never runs, and why `Error` is not visible at that instantiation is not traced. Not measured: a quiet host, Windows contention timing, an arm64 contended A/B.

`promise/dispatchFull.c` POSIX loop core (the actor poll, idle and park-ready hooks, `msSetActorIdleCap`, the loop-thread claim, the worker io count and engine poll, `msGetDispatcher`, `msHasDispatcher`, `msGetDispatcherSelectorFd`, `msLoopHasReadyWork`, `msAdjustTimeout`, `msRunOnce` and its turn, `msMainLoopIdle`, the thread destroy, `msDestroyDispatcher` apart from the platform close): `std/core/promise/loop.cms`, `dispatchFull.c` 1080 to 808 lines, `dispatchMs.h` 87 to 112 (pin `src/test/c/dispatchLoopIsStd.ms`, 11 of 11 on the port, 3 red on the old tree). State: `msLoopDispatcher`, `msLoopOwnWoken`, `msLoopWorkerChannel` (exported, read by the kept channel C and the Windows half), `msWorkerIoStarted`, `msWorkerIoDone` (moved here from `dispatch.cms`, whose workers read them through an import) and the io engine's poll and fd are `@threadLocal let`; the engine fd is held plus one because a thread-local takes no initializer. `msLoopThread`, `gWorkerIoOps` and `msActorIdleCapMs` are `Atomic<int64>`, `Atomic<int32>`, `Atomic<int32>` at the orders the C had; the idle cap was a plain `int` set from actor threads and read by the loop, a race in the C, and is now a relaxed cell. `msMainIoOps` stays plain (only the claimed loop thread writes or reads it), the three hook cells stay `AtomicPtr` views, and their calls and the io engine poll are `NoThrow<CFunction<...>>`. Stays C: the Windows `msGetDispatcher` and the IOCP half of the turn (`msIocpTurn`, called from the `.cms` under `when (windows)`; the kept C compiles under `--os=windows -fsyntax-only` with 0 errors and the `.cms` emits for windows, neither run), `msDispatcherCloseIo`, `msDispatcherWatchIoEngine` (it reports through `msLoopNoteIoEngine`), the channel group and `msPostEnvRelease`; `msHeapReturnUnused` and `msHeapIdleWaitMs` stay calls behind two `dispatchMs.h` inlines because `MS_HEAP_THREADS` is a C macro. Measured 2026-12-08 on rtx (x86_64 Linux, `--lto=off`, old = the arc tip, new = the move): `msRunOnce` with the turn inlined 345 instructions (`--danger`) and 313 (`--release`) before; after, `msRunOnce` 45 plus `runOnceIn` 286 plus `msLoopHasReadyWork` 47 as its own function (`msAdjustTimeout` is inlined in both). Interleaved medians of 13 to 15, old / new / same-tree control, load 4 to 9: spawn/await of 200k tasks danger 38.8 / 38.9 / 39.3 ms and 36.1 / 37.9 / 36.4 ms in the second run (min 29.8, max 39.5 on the old build), release 13.2 / 13.3 / 13.5 and 12.8 / 13.0 / 13.1; 100k `sleepAsync(0)` danger 25.1 / 25.2 / 25.2 and 24.1 / 24.1 / 24.0, release 24.8 / 25.4 / 25.2 and 25.2 / 25.0 / 25.1; 20k loopback echo round trips through the io engine danger 91.0 / 90.8 / 90.7, release 90.9 / 90.1 / 89.8. Guards `helloLinksNoAsyncRuntime`, `asyncTimerLinksNoPool`, `timerClearedLetsLoopIdle` green; hcr cases `hcrIndirect`, `hcrAsyncLoop`, `hcrCoreGroup`, `hcrKeptCExport`, `hcrKeptHeaderExport` green (`hcrCoreGroup` lists `asyncStep.cms` and `loop.cms` among the modules the kept C calls by name; it is red on the arc tip for `asyncStep.cms` alone). 27 timer, async, actor, io and http corpus programs: 106 pass on c, danger, js and esm, 122 on the Raiser, 26 under ASan with the DRC ledger, 4, 9 and 1 xfail (all recorded `@xfail` cases); five corpus programs and the loopback echo clean under TSan; self-host `gen2` equals `gen3` as a binary and as emitted C. Not measured: Windows run, arm64 or macOS machine code, a quiet host.

Small bodies (2026-12-06, tree of this commit, rtx, candidate `--danger --lto=off`, pins `c/futureFailureIsStd`,
`c/poolRunsGrowIsStd`, `c/actorAnchorIsStd` red 0/2 on the pre-port std and runtime under the same compiler, green 2/2
after): `core/system.c` lost `msFutureRaiseFrom`, `msFutureDropError`, `msFutureReturnLent` (now `std/core/promise/future.cms`;
instructions 26, 31, 104 before and after); `promise/pool.c` lost `msPoolRunsGrow` (`pool.cms`) and
`msPoolConfiguredWorkers` (`pool.cms` reads `MS_POOL_WORKERS`, defaulted to 0 in `poolLayout.h`; `-DMS_POOL_WORKERS=3`
gives 4 threads with 6 spinning tasks on the old and the new tree, 9 without it on both); `actor/actor.c` lost
`msActorCurrentNoHoist` and `msActorVisitRunJobs` (`std/core/actor/jobs.cms`; 6 and 390 instructions before and after in
a program with an actor). Stays C, each probed: `msPoolRunQueued` (storing its stack frame's address in a thread-local
is refused as an escape; the same store through a callee's parameter is accepted, an enforcement hole, so not a way to
port it), `msPoolEdgeRuns`, `msPoolEdgeRan` and `msPoolLedgerCollect` (selected by `-D` flags, which a `when` cannot
test: `when (MS_DRC_LEDGER)` is false under `--passC=-DMS_DRC_LEDGER`), `__ubsan_default_options` (an `@exportName`
function can return the `const char*`, the `MS_UBSAN_LEAVES_SIGNALS` condition is a `-D` the compiler adds), the actor
globals and published thread-locals (every reader is kept C). The Android log pump left `hcr.c` for `std/hcr/engine.cms`
(2026-12-11, row below).

`promise/dispatchFull.c` POSIX channel group (the loop channel with its embedded timer heap, `msCompletionQueuePushOwned`, `PushReleaseBatch`, `PushOrphanNote`, `PushEnvRelease`, `msPostEnvRelease`, the wake write, `msEnsureWakePipe`, `msGetWakePipeFd`, `msActorWakeEventLoop`, `msCompletionQueueDrain` and `DrainAll`, `msWorkerLoopPending`, `msWorkerLoopPump`, `msWorkerTimerDelayMs`, `msWorkerTimers`, `msWorkerTimerHeapAfter`, `msLoopCompletionQueue`, `msDispatcherWatchIoEngine`, the POSIX `msDispatcherCloseIo`): `std/core/promise/loopChannel.cms`, `dispatchFull.c` 808 to 479 lines, `loopChannel.cms` 478, `dispatchMs.h` 112 to 126 (pin `src/test/c/dispatchLoopIsStd.ms`, 15 of 15 on the port, 4 red on the old tree). `msLoopChannel` is the module's own struct with the timer heap as its first field (`msWorkerTimerHeapAfter` casts a heap to its channel, checked once when a worker channel is made); the main channel is a module `let` whose pipe fds are held plus one, so zero is the C's `-1`; `msLoopWorkerChannel` moved here from `loop.cms` because this module assigns it. The worker channel list head `gWorkerChannels` stays an `AtomicPtr` view (`void* _Atomic`, release CAS, acquire read at the shutdown drain: a pointer `Atomic<T>` is a later step); the once is `pthread_once` called from `ensureWakePipe` on a module `let` of an `extern type` from `pthread_once_t` with `@codegenDecl("$# $# = PTHREAD_ONCE_INIT")` because `PTHREAD_ONCE_INIT` is not zero on macOS, so the `msLoopOnce` inline of `dispatchMs.h` is deleted; a callback handed to C (`msOnThreadDestruction`, `msLoopNoteIoEngine`, `msPoolQuiescentWith`, the once's init) is a `NoThrow<CFunction<...>>` parameter of the real signature with no `Ptr<void>` cast, and its call tests no `msErr` (pin: the `a callback handed to C` test of `dispatchLoopIsStd`, 16 of 16, 2 red on the old files; instruction counts of `msOnThreadDestruction`, `msGetDispatcher`, `threadDestroy` unchanged at `--lto=off` and thin on rtx); `pool.cms` keeps five calls (`atexit`, `pthread_create`, `pthread_once` twice, `pthread_key_create`) because the checker refuses their function values as `NoThrow`. `msChannelIsOwn` reads the loop thread through `isLoopThreadHere`, an `@inline export` of `loop.cms`, so `msActorWakeEventLoop` went 27 to 37 instructions (`--danger`) and 27 to 39 (`--release`) and calls no `msIsLoopThread`. A failed `pipe()` now stops with a message where the C read an uninitialised pair. The Windows half and `msReleaseEnvOnLoop` moved afterwards (the `loopIocp.cms` row). Measured 2026-12-08 on rtx (x86_64 Linux, `--lto=off`, old = the arc tip, new = the move), danger / release instructions old to new: `msCompletionQueuePushOwned` 100 to 100 / 100 to 101, `PushReleaseBatch` 139 to 156 / 139 to 152, the one-message post 72 to 89, `msCompletionQueueDrain` 29 to 29, the drain loop 213 / 206 to 132 (`msReleaseEnvOnLoop` and the future-release macro are calls now, inlined into the C's unit), `msWorkerLoopPump` 105 to 108 / 102 to 104, `msGetWakePipeFd` 57 to 59 / 10 to 9. Interleaved medians of 31, old / new / same-tree control, load 13 to 15: 200k spawn and await danger 40.8 / 39.9 / 40.7 ms, release 14.2 / 14.2 / 13.9; fan-out of cross-thread completions danger 155.7 / 165.9 / 152.1 (new against its own control 1.09, the control against old 0.98), release 156.7 / 161.2 / 155.3; 100k `sleepAsync(0)` danger 26.1 / 26.0 / 26.7, release 26.5 / 25.8 / 26.2; 20k loopback echo danger 95.8 / 94.7 / 96.9, release 94.9 / 95.3 / 95.5. Guards `helloLinksNoAsyncRuntime`, `asyncTimerLinksNoPool`, `timerClearedLetsLoopIdle` green; hcr `hcrIndirect`, `hcrAsyncLoop`, `hcrCoreGroup` (lists `loopChannel.cms`), `hcrKeptCExport`, `hcrKeptHeaderExport` green; corpus 27 programs 106 pass 0 fail 4 xfail on the c cells, Raiser 122 pass 9 xfail, SAN 26 pass 1 xfail; TSan on 6 corpus programs, the echo and the fan-out 0 reports; self-host gen2 equals gen3 (binary and emit). Cross-thread fan-out in `--danger` read 165.9 ms against a same-tree control of 152.1 at load 13 to 15, to be re-measured on a quiet host. Not verified: macOS, arm64, Windows, a quiet-host timing.

`promise/dispatchFull.c` async step (`msAsyncCb`, `msAsyncStart`, `msEnsureOwnerDispatcher`, `msAsyncCurrentChain`, the env drop and trace, the step and its actor routine): `std/core/promise/asyncStep.cms`, 144 lines of C gone (`304dcbdb301`; pin `src/test/c/asyncStepIsStd.ms`). Measured on m1m (arm64 macOS, load 12-16), the port as committed in `304dcbdb301`, four micro benches (b1 await of a finished async call, b2 `sleepAsync(0)`, b3 the same as b1 in four spawned tasks, b4 an actor method awaiting), 13 interleaved rounds, old / new / control (a second build of the new tree, the noise floor), ns per op medians: b1 46/47/47, b2 86/87/87, b3 600/576/626, b4 38306/38390/38056 (danger; release and release without LTO within the same spread). New over old 0.96 to 1.04 against a control over old of 0.99 to 1.06, so no cell is slower than the noise. Instructions per function (danger, LTO off): `msAsyncCb` with the step inlined 191 before, 13 plus `asyncStep` 154 after; actor routine 239 before, 113 after, with the callback registration in `msAsyncWatch` 93 (a standalone copy; the call sites inline it). Release with LTO is not equal: before `msAsyncCb` 178 and actor routine 229, after `asyncStep` 284 and actor routine 309, because LTO inlines the future calls into the step. On rtx (Linux x86_64) the pin is red on the old tree (3 failed) and green on the port, 16 async and actor corpus programs pass under ASan on m1m and 7 threaded ones under TSan on rtx. Not verified: Linux x86_64 instruction counts.

`promise/future.h` 646-664 (2026-12-10, rtx x86_64, candidate `--danger --lto=off`, old = arc tip `35f27aa4fddb` under the same compiler binary): `msFutureCheckErr`, `msFutureFinished` and the eight `msBox`/`msUnbox` names are `@compilerFunc @inline @checks(false)` bodies in `std/core/promise/future.cms` (the double through the `Float64Bits` builtin, the integers through `int64`, the bool through a 0/1 conditional); no kept C names any of them (grep over `runtime`, `std`, `src`, `tools`: only `future.h`, the externs in `std/core/system/index.ms` and the lowerings that emit them, deleted or kept), so no C copy stays. `msFutureReadT`, `msFutureCreateUntyped`, `msFutureFailed`, `msFutureCancelled`, `msFutureDestroy` had no reader and are gone; `future.h` 42 lines shorter. Pin `src/test/c/futureCallsAreStd.ms` 4 of 4, 0 of 4 on the old std and runtime (it checks each box body: a first draft that gave the int32 box the bool's conditional printed `v=2` for `await spawn(() => 41) + 1` in corpus `423-awaitInExpression`, c and danger against js and esm). Instructions of `zprobe/futurex/w.ms` (await, spawn of double, int32, bool and int64, a settled promise): `--danger --lto=off` 25093 old, 25093 new; `--danger --lto=thin` 22514, 22514; `--release` 21834, 21834; no function longer than before; emitted C of the program module 1184 to 1310 lines (each module now holds its ten copies). Corpus on rtx, 7 programs of `await`, `spawn` and settled promises (`423`, `410`, `744`, `745`, `awaitPromiseTwice`, `400`, `409`): all green in every cell, parity included, but `400-actorHeapStr [danger]` (atomics 181 > 179) and `409-awaitStructActorSpawn [danger]` (185 > 183), the same numbers on the old tree. Self-host g2 == g3 (682 C files identical, d87; std-only change after that run). `hcrCoreGroup` is red on `core/promise/selectorPoll.cms` (not touched here, not in `calledByKeptC`); `future.cms` is already allowed there.

`manual.h` as a second runtime header (857 lines: it took `core/system.h`'s include guard and defined the guards of `drc.h` and the async headers so their includes became empty): `core/system.h` is the master header of every memory mode, with `MSGC_MANUAL` branches; `mm.h` is the one place that picks the memory manager, `manualMm.h` (allocation, the count ops as no-ops, the target's libc; 403 lines) or `drc.h`, each refusing the other's build by name; the cell header, `msHeader`, the immortal count and `msException` are written once in `types.h`; `manual.h` is the three-line entry a manual build includes. The reference has one runtime and picks its manager at one include point. The copy had drifted: `msClosureSame` was never in it, so `f == g` on two closures did not compile under `--mm=manual`. Measured on rtx (x86-64 Linux, 2026-12-08), baseline = `dbd8e5d5014a` plus the `future.cms` guard below, both compilers built with the tree's std: desktop `--mm=manual --release` `.text` equal on 8 programs (312 to 23,431 bytes), `--os=bare --cpu=wasm32 --mm=manual` wasm and four `--os=solana` `.so` the same sha256, `--mm=drc --release` `.text` equal on 2 programs, the C emitted under `--mm=manual` equal (62 files), every `bare*`, `arbitrum*`, `freestanding*` and `solana*` guard the same verdict (105 ok, 4 red on both and on main's compiler), self-host gen2 == gen3. At `-O0` the `.text` differs at equal size and an equal symbol table (names, sizes, order); the differing instructions read are `lea` of `.rodata` addresses, and the source's path alone also changes the `-O0` `.text` (control: one compiler, the source at two paths); `.rodata` itself was not compared. Pins `src/test/c/manualRuntimeHeader.ms` (0 of 2 on the old headers) and the closure case of `nativeBuildBoundary` group `manual-cross-module-throw`. Not changed by this step: a hosted `--mm=manual` build still stops with a trap and no text where `--mm=drc` prints the error (`MSGC_MANUAL` carries the memory mode and the trap-only error model together, which the reference keys on the target having no OS), and `msStrLitConv`, `msNumLitConv`, `msObjDownConv` and `msEprintln` are still undeclared there.

`std/core/promise/future.cms` `msFutureRaiseFrom`, `msFutureDropError`, `msFutureReturnLent`: guarded `when (!manual && !solana)` like the modules beside it. The first port carried the C's `#if !defined(MSOS_BARE) || !defined(MSGC_MANUAL)`, but that C file was compiled as a counting unit in a hosted manual build and the std module is not, so on `dbd8e5d5014a` no hosted `--mm=manual` program built (19 of 19 probes stopped at `atomic_store_explicit` undeclared).

`hcr.c` POSIX crash guard (`sigaction` and `sigaltstack` setup, the signal handler, `msHcrGuarded` with its `sigsetjmp`, `msHcrGuardRun`, `Init`, `Probe`, `Text`, `msHcrGuardModule`, `msHcrDefer`): `std/hcr/guard.cms` under `when (!windows)`, `hcr.c` now wholly under `_WIN32` (pin `src/test/c/hcrGuardIsStd.ms`, 2 of 2 on the port, 1 of 2 red on the old tree; hcr cases `hcrEngine`, `hcrStepCrash` green on the port and the old tree, `hcrIndirect`, `hcrAsyncLoop`, `hcrCoreGroup`, `hcrStdFirstUse` green on rtx). The setjmp rule needs no `volatile`: every local read after the jump (`frame`, `running`, `spares`, `outer`, `outerOwner`, `drop`, the guard pointer) is assigned before `sigsetjmp` and never after, the fields the handler writes live in a calloc'd record whose address reaches `sigsetjmp` and module state so they are reloaded, `guarded` is `@noinline` and clang marks `sigsetjmp` `returns_twice`. The record is on the heap, one `calloc` and `free` per guarded call, because the checker refuses a stack address stored in module state. Under `--hcr` every MetaScript call gets an error-flag test, so the body between the jump and the flag read calls only externs and `NoThrow` values and a helper called there (a `release` function was tried) would skip the `THREW` return: no call between `sigsetjmp` and `if (!msErr)`, and none on the exit paths. `sigjmp_buf` is a `uint8[512]` with a `_Static_assert(sizeof(sigjmp_buf) <= 512)`. The Windows half moved too (2026-12-10, d87, bundle clang 23.1.4): `guarded` under `when (windows)` calls `RtlCaptureContext(guard)` on the same calloc'd record and tests `guard.kind == OK`, the vectored handler copies the 19 registers and returns `EXCEPTION_CONTINUE_EXECUTION`, `fatalTrap` calls `RtlRestoreContext`, and the tail (`settle`, `guardRun`, `Init`, `Probe`, `Text`, `guardModule`, `msHcrDefer`) is shared with the POSIX half. Clang has no returns-twice name for `RtlCaptureContext`, so the proof is the flag read: `zprobe`-style C of the emitted shape prints `FAULT` after the resume at -O1, -O2 and -O3 and the -O2 asm reloads `kind` from the record after the call (`call [__imp_RtlCaptureContext]; mov ebx, [rbx+1232]; test ebx, ebx`); a stack record with a plain `int` does the same, because its address reaches the call. Pin `hcrGuardIsStd` 2 of 2 on the port and 0 of 2 on the old files (d87), 2 of 2 and 1 of 2 on macOS; `hcrStepCrash` and `hcrStepSpareCrash` ok on d87 on both trees (fatal, fault and exception rollbacks); static instructions, old C to new std, `-O2`/`-O3`: `msHcrGuarded` 254/254 to `guarded` 170/170 plus `settle` 274/281, `msHcrGuardModule` 51 to `guardModule` 185, `msHcrGuardInit` 14 to 80, `msHcrGuardException` 74 to `onException` 83 plus `resumeAt` 26 (the reason text is MetaScript strings where the C used `snprintf`). `SetThreadStackGuarantee` takes `ref ULong` and the handler returns `Long`, because clang refuses `uint32_t*` for `PULONG` and `int` for `LONG` in `-Wincompatible-pointer-types`; the pin does not see that, only a Windows compile of the emitted unit does. The Android log pump moved too (2026-12-11): `std/hcr/engine.cms` under `when (android)`, `runtime/hcr.c` keeps only `msHcrTlsIndex`. The interior pointer is `((p as uint64) + n) as Ptr<uint8>`; the pump thread runs no runtime code, because its emitted body calls only `read`, `strchr`, `strlen`, `memmove` and the `__android_log_write` pointer, the tag is a static literal (`msStringToCString` of a literal returns its bytes, no allocation), and the error-flag tests are 0 in `logPumpRun`, `logLine` and `logDrain` (2 in `logToLogcat`, after `pthread_create` and `atexit`, once per launch). The read end is stored before `pthread_create`, where the C stored it after, so the pump can no longer read fd -1 when it starts first. Pin `src/test/c/hcrLogcatIsStd.ms` 2 of 2 on the port (rtx); with the port reverted its `hcr.c` test is red (`runtime/hcr.c still names __ANDROID__`), and its engine test's red was taken before the pin passed `--cc=clang`, so it failed on the missing android bundle instead; the emitted `--hcr --os=android` engine unit compiles with the Mac's NDK 28 clang at `--target=aarch64-linux-android26` and `x86_64-linux-android26`, 0 errors and no warning in the pump. Not run: `hcrAndroidImages` (no NDK on rtx), an emulator or device run of logcat output. Stays C: `msHcrTlsIndex` (its only reader is a Windows hcr image, which does not link on d87, so a std `let` there could not be observed). `hcrEngine` fails on d87 (`build --hcr` link, the inbox card above), `hcrStepJoinCrash` fails on d87 and macOS with the one message, and `hcrCoreGroup` on d87 reports `core/promise/loopIocp.cms` in `hcr-core` (not a guard module); the three were not run on the old Windows tree. Measured 2026-12-09 on rtx (x86_64 Linux, load 10 to 13), `step()` x 100000, old / new / new / old interleaved, medians in ms: `--release` 25 rounds, n=50 each, min 31.6 / 32.4, p25 33.6 / 33.5, median 35.9 / 37.2, max 67 / 83; default `-O0` 20 rounds, n=40 each, min 130.6 / 130.0, p25 135.9 / 135.2, median 138.6 / 139.3, max 210 / 208. The one run that read 182.5 against 135.2 (control 136.2) was the host's noise: that job's runs were bimodal on every binary, the same-binary control included (135 to 223 ms), and 40 interleaved rounds later the two builds agree to within 1%. The port's only structural cost is the heap guard record, one `calloc` and `free` per guarded call (the release median gap is 1.4 ms over 100000 steps, 14 ns a step, inside the spread). A reusable thread-local guard record was written and measured equal, and deleted. `hcrStepJoinCrash` fails identically on the arc tip and on the port (m1m: "a task that crashed under step() and that the program awaits again did not reject with the crash"), and `--danger` hcr step fixture times out in both ("STEP timed out"): neither is the port's. Self-host gen2 and gen3 emit the same C (678 files on rtx, 680 on Windows d87); the pin is red on the old tree (2 of 2 on rtx, 1 of 2 on Windows where the POSIX test returns) and green on the port (805 of 805 on rtx, 810 of 810 on Windows). Not measured: arm64. The Windows `build --hcr` link of the `std.core.typed.core` image fails on d87 with `ViewStorage__SstdZcoreZtypedZcoreOmsDestroy` and `...OmsReach` undefined, identically on the arc tip and the port (compiler inbox card `2026-12-09-hcr-image-link-fails-on-windows-undefined-viewstorage-destroy-reach`); `msc run --hcr` prints the program output on rtx and d87 in both trees.

`promise/thread.h` held-spawn list and await-slot settle (step T1 of lane spawn, 2026-12-10, rtx x86_64, candidate `--danger --lto=off`; the file went from 396 to 313 lines): `msSpawnHeld*`, `msSpawnIntoHeldSubmit` and `msAwaitSlotSettle` are `std/core/promise/spawn.cms`, on every target the std promise module is built for (not bare, manual or solana; the actor-lend call is `when (!wasm && !emcc)`, as `MS_ACTOR_JOBS` is). Pin `c/spawnHeldIsStd` 2 of 2 red on the arc-tip tree and 2 of 2 green on the candidate; `hcrCoreGroup` names the module as core. Instructions, objdump with padding excluded, old header C against the std routine in one binary: `--danger --lto=off` Create 2 / 2, Keep 77 / 77, Submit 87 / 87, Settle 62 / 62, slot settle 112 / 112; `--danger` and `--release` (thin LTO) Create 52 / 52, Keep 77 / 77, Settle 52 / 52, slot settle 137 / 137, Submit 116 / 116 (danger) and 127 / 127 (release); the Settle bodies are identical instruction by instruction. A fan-out of 20000 rounds with four held spawns, wall median of 11 interleaved, load average 21: old / new 36 / 34 ms (`--lto=off`), 39 / 37 (`--danger`), 40 / 41 (`--release`), spreads 28-47, 23-44, 29-49, 27-44, 37-41, 38-46, so inside the noise; no hardware counters on rtx (`perf stat` finds none) and no valgrind, so there is no dynamic instruction count. Corpus: 241 pass 2 xfail on the std port and on the arc tip under one compiler (every `spawn*` program, 421, 422, 425); TSan 3 of 3 programs in 3 runs. The cancel flag stays a raw `_Atomic bool`, not `Atomic<boolean>`: `&cell` is a pointer to the cell's wrapper struct and the header C that takes `_Atomic(bool)*` (`msSpawnCancellable`, T2) refuses it. T2 (the spawn context, `msSpawnWorkerSettle` and `msSpawnWorkerRun`, the Submit family) waits for the pool: `pool.cms` and the kept `pool.c` name `msSpawnCtx` by layout.
`promise/thread.h` task run and settle (step T2a, 2026-12-14): `msSpawnWorkerRun` and `msSpawnWorkerSettle` are `@inline export` in `std/core/promise/worker.cms`, which also owns the `SpawnCtx`, `AwaitGroup`, `TaskFrame` and `AtomicPtr` declarations `pool.cms` and `poolSingle.cms` import, so each pool's unit holds its own copy; `thread.h` keeps the `msSpawnCtx` layout because `pool.c` `msPoolRunQueued` reads its fields and copies it. The old settle's Windows `msPostEnvRelease` branch was unreachable (`MS_FUTURE_SUBMIT_REF` is 1 on Windows) and is not carried. Pin `src/test/c/spawnWorkerIsStd.ms` (2 tests, 1 of 2 on main's std); on rtx the pins spawnHeldIsStd, poolIsStd, poolSingleIsStd, guards spawnCancelledDropsMovedCycle, spawnMoveDropsAtJoin, spawnSettlesBeforeJoin and 13 spawn and atomics corpus programs (51 cells, budgets included) green. Instructions on rtx x86_64, `spawnFanout`, old = main's files under the same candidate: settle 174 and 174 at `--lto=off`, 180 and 176 at `--danger`; `msPoolRunTask` 74 and 72. Timed 9 interleaved rounds: medians and minima disagree in sign within 11% (thread scheduling), so the counts are the evidence.
`promise/thread.h` spawn submits (step T2b, 2026-12-16): `msSpawn`, `msSpawnInto`, `msSpawnTaskSubmit` and `msSpawnSlotSubmit` are `@exportName` routines of `std/core/promise/spawn.cms`, as T1 made the held submits, so the `@compilerFunc` externs in `std/core/system/index.ms` that the checker, the analyzer (`startsAnotherThread`, the sink on `msSpawnInto`) and `@builtin("SpawnInto")` read are unchanged; the env hold and the two cancellable bodies are `@inline` there, and `thread.h` declares the four names beside the layout. The cancel flag is `CancelFlag`, an extern struct from `_Atomic bool` exported by `worker.cms`, because the address of a scalar field cannot be taken (`s.f as Ptr<F>` takes a struct, array or tuple field) and `Atomic<boolean>` wraps the cell. The Windows loop-channel setup is called through an import of `loopIocp.cms` `ensureLoopChannel`, so its declaration is emitted; a bare extern of a std export emits none (`awaitGroup.cms` still calls it so, and its program built and ran on d87). Cost: a spawn makes one call into the std unit where the header body was inlined, beside the pool submit call it already made; not measured, judged below the timing noise of `spawnFanout` (11% on rtx). Pin `src/test/c/spawnHeldIsStd.ms` now names the four (1 of 2 on main's std, 2 of 2 on the candidate); rtx: spawnWorkerIsStd, poolIsStd, poolSingleIsStd, handoff callMagic and runtimeProcDeclared, `hcrCoreGroup`, 8 guard cells and 13 spawn and atomics corpus programs (51 cells) green; d87 Windows: a future, an inline-copied string, an async `Promise.all`, a fused slot and a sync group built and ran with the Mac's output.

`promise/pool.c` wasm and emcc block (lane poolwasm, 2026-12-10; the file lost 31 lines): the 18 single-thread pool stubs and the thread-locals `msIsPoolWorker` and `msPoolWorkerSchedId` are `std/core/promise/poolSingle.cms` under `when (wasm || emcc)`, exported under the C's names and signatures; `pool.c` now begins at the POSIX block. `--hcr` is refused for both targets (`msc build --os=wasm --hcr`: `wasm32-wasi.cfg does not supply HCR startup`; `--os=emcc --hcr`: `--hcr has no per-module image adapter for target 'emcc'`), so no unit copies a name kept C calls and `MS_TLS_PUBLISH`, which expands to nothing off Windows hcr, went with the block. Pin `c/poolSingleIsStd` 3 of 3 green and 3 of 3 red with the port reversed (rtx, the installed `msc` as the builder, 2026-12-10). A spawn program built `--os=wasm` prints `6` under wasmtime (macOS arm64) and links on rtx both before and after; `--os=emcc` links on the Mac only (rtx has no emcc). Not verified: the old tree's wasm run, emcc run, a size comparison of the wasm.
`promise/dispatchFull.c` Windows half (the IOCP wake registry and worker loop ports, the four pushes, `msIocpDispatchMsg`, `msDispatcherShareIocp`, `msDispatcherCompleteEntry`, the drains, the worker pump, `msIocpTurn`, `msDispatcherCloseIo`, the Windows `msGetDispatcher`, `msEnsureLoopChannel`, `msPostEnvRelease`) and `msReleaseEnvOnLoop`: `std/core/promise/loopIocp.cms` under `when (windows)`, and `msReleaseEnvOnLoop` in `loop.cms` for every hosted target (`MS_DESTROY_DISPATCH` is an extern call there as in `std/core/actor/stamp.cms`). The file is one comment line: the installed `msc` still lists it in its `@compile` set (a tree without it fails `@compile cannot find`), so it and the entry in `src/compiler/compile.ms` go after the next sync. `msIocpEntryFn` and `msDispatcherCompleteEntry` lost `const` (dispatch.h, one function of `engineIOCP.c`): a read-only entry cannot hand its posted message to the code that frees it (PARALOCK E24). The worker port is the module's own struct with the timer heap first, as `msLoopChannel`; the registry slots are `AtomicPtr` cells. Measured 2026-12-10 on d87 (Windows x86_64, plain `--danger` compiler, probe built `--danger --lto=off`, old = arc tip `1b80a8c97d29`): pin `src/test/c/dispatchIocpIsStd.ms` 4 of 4 on the port, 4 of 4 red on the old tree; instructions old to new `msGetDispatcher` 90 to 72, `PushOwned` 208 to 211, `PushReleaseBatch` 156 to 96, `PushEnvRelease` 108 to 111, `Drain` 113 to 109, `DrainAll` 85 to 88, `msIocpTurn` 90 to 90, `msWorkerLoopPump` 84 to 82, `msActorWakeEventLoop` 44 to 42, `msReleaseEnvOnLoop` 46 to 107 (a call now into the type's destroy); corpus 10 await, spawn, timer and http programs c and danger 27 pass 0 fail 2 xfail (`actorPingPongLetsATimerFire`) old and new; guards `windowsHelloLinksNoPthread`, `continuationRunsOnItsOwnerLoop`, `timerClearedLetsLoopIdle`, `spawnFirstLoopWaitWakeOpen` green old and new (two skip: no `nm` for a `.pdb`). Linux (rtx): `dispatchLoopIsStd` 814 of 814, gen2 == gen3; the POSIX loop, channel, dispatch and step units emit the same C as the arc tip apart from temporary numbering and the added `msReleaseEnvOnLoop`. Not verified: an A/B timing against the C, `--hcr` on Windows with `engineIOCP.c` (still kept C) calling the exports, aarch64-windows, the other `--windows` corpus programs.
`io/engineIOCP.c` 564 and `io/engineSelect.c` 34 (the Windows engine: the request and OVERLAPPED pools, the socket re-association, accept, receive and send, the directory watch, the poll, and the unity file that selected it): `std/io/engineIocp.cms` under `when (windows && !manual)`, the Windows twin of `engineReadiness.cms` and `engineUring.cms`; `engineSelect.c` stays as an empty file until the installed msc stops listing it; both files, their `@compile` lines in `std/net` and `std/fs/watch` and their entries in `compile.ms` are deleted. `engine.h` keeps the bridges `std/net`, `std/fs/watch` and `std/http/server` name with `extern ... from "msIo*_ms"`, and `request.h` its helpers; no kept C file reads either. Pin `c/ioEngineIocpIsStd`. Pin `c/ioEngineIocpIsStd` 3 of 3 red on the arc-tip tree and 3 of 3 green on the candidate (rtx cross-emit and d87). d87 Windows x86_64, candidate `--danger --lto=off`, corpus `danger` lane on 6 net and watch programs (mainAwaitPollsIoEngine, ioEngineFutureAwaitedTwice, asyncSendAndRecvShareOneFd, httpServeCallsAnActorOnAnotherLoop, wsCloseLeavesTheFdToAPendingRecv, httpServeQueuedConnections): 6 of 6 on the old C and 6 of 6 on the port (a first port build read the AcceptEx pointer through the value of a null local, not its address, and 3 of the 6 failed: accept returned -1 or hung). Instructions, Windows cross-build objdump on rtx, `--danger` / `--release` with `--lto=off`, old C against the std routine: poll 53 / 64 in both, accept 330 / 334, receive submit 207 / 158, send-string submit 245 (243 release) / 218, watch arm 176 / 124, watch open 81 / 85, create 45 / 50, get-engine 43 / 58 (43 release), completion routine 937 (831 release) + entry 18 against 364 + 13 + the watch batch routine 509 (401 release). The watch batch carries one extra `msErr` test the C never had: a string local in that function makes the compiler emit a finally block (`zprobe/iocp2/finallyRepro.ms`, compiler card). Not measured: timings, arm64 machine code, a quiet host.

`solana/solana.h` frame shims (lane solana, step (c), 2026-12-10, rtx x86_64, candidate `--danger --lto=off`): the `MS_SOL_FLAT` and `always_inline` shims that held the uninitialised frames of the seed walks and `msSolInvokeMetas` are `std/solana/simulatorSeeds.ms` and `kernel.cms`, the frames `@noInit` locals, and `kernel.cms` re-exports the seed functions under the `msSol*` names. `--os=solana --release` `.so`: escrow 24488 to 24344 bytes, multisig 12320 to 11656; the escrow C holds 6 error-flag checks old and new. A first spelling that passed the invoker to `invokeMetasAt` as a function value grew escrow by 328 bytes, because a call through a raising function value makes every caller of the std routine test the error flag where the extern it replaced raised nothing; `fillInvokeFrames` returns a boolean and `kernel.cms` calls `msSolInvokeSigned` directly. Pin `c/solanaFramesAreStd` 0 of 3 on the old header and 3 of 3 on the candidate. Host tests C 811, 811, 848 and JS 141, 132, 109 pass; `solanaGenericSize`, `solanaMemBuiltins` and `solanaSeedsFolded` are red on main and on the candidate with the same text. `.text` instruction counts were not taken (the bundle has no sbf disassembler); sizes are the `.so` bytes.

`solana/solana.h` syscall wrappers (lane solana, step (b), 2026-12-10, rtx x86_64, candidate `--danger --lto=off`): the 18 `msSol*` syscall inlines are `std/solana/syscalls.cms`, each a `NoThrow<CFunction<...>>` read from its murmur hash (`0x717cc4a3 as uint64 as Ptr<void> as ...`), re-exported by `kernel.cms` and `memory.cms`; the header keeps no hash. `--os=solana --release` `.so`: escrow 24344 / 24344 bytes and multisig 11656 / 11656 old / new, the same size, so clang folds the closure the std call is emitted through (literal NULL env); the escrow C holds 6 error-flag checks both ways. Pin `c/solanaSyscallsAreStd` 3 of 3 on the candidate, red on the old header (the program's C had no hash address). Host tests C 811, 811, 848, 1085, JS 141, 132 and the LiteSVM replays (escrow, multisig, heap, resize, fidelity, token, log, accountLimit) pass; the five `solana*` guards red on main (`solanaConstUserOperatorRefused`, `solanaGenericSize`, `solanaMemBuiltins`, `solanaSeedsFolded`, `solanaStripDeployArtifact`) are red here with the same text. Sizes only: no per-instruction diff (the bundle has no sbf disassembler); equal bytes are not proof of identical code.
`actor/mailbox.h` (22 routines: message allocation, the twelve slot accessors, the multi-producer queue init, destroy, push, push chain, pop, is-empty, mark-empty): `std/core/actor/mailbox.cms` (247 lines), `mailbox.h` 241 to 38 lines (the `msMessage` and `msMpscQueue` layouts, which `actor.h` embeds by value, the string two-slot assert and prototypes). The accessors and `msMsgAllocSized` are `@compilerFunc @inline` for the lowering; every routine kept C calls has an `@exportName` wrapper, and `--hcr` lists `core/actor/mailbox.cms` in the core group (pin `src/test/c/actorMailboxIsStd.ms`, 5 tests: green on the port, red on the merge-base compiler (2 of 5 pass) and on the arc-tip std and runtime under the same binary (0 of 5); its program takes a class argument so the pointer slot copies exist, one test builds a release variant and one asserts the 13 names kept C calls are non-static definitions of the std unit). Measured on m1m (Apple M1 Pro, quiet window, 9 rounds interleaved, medians, `actorBench3`: round trips, 1M sends, 1M queued messages drained, actor to actor, string replies) against `old` (the installed compiler's C), `old2` (the same with a layout-perturbed bench) and `tip` (the arc without this port): at default `--danger` and `--release` no cell of the port is above the tip by more than 0.6% (drain 7.233 against tip 7.233 and old2 7.215, release 7.219 against 7.206); at `--danger --lto=off` the drain of 1M queued messages is 7.088 ms against tip 6.568, old 6.553 and old2 6.555 (+7.9%, minima 7.078 against 6.544), because kept `msActorProcess` pops each message through the export and a build without LTO cannot inline it, which instruction counts of the send and receive family (1447 to 1630, danger, LTO off, bench3) showed on rtx; the loss stays until `msActorProcess` and the job queue are std. The port exposed two compiler faults, fixed in the same slice: the ordering pass bound the operand of an address-of as a value-typed temporary holding an address (`conditionalExprLower.ms` `captureSibling`; corpus `actorCallSmallValueArgBeforeMovedArg` red on the port, green after), and the actor dispatch typed a string slot's getter result as the bits struct instead of the parameter's `string`, so no one owned the string and every string argument of a message leaked (`actorLower.ms` `messageArgs`; corpus `actorDropReleasesUndeliveredArcAndString` 35 MB against its 20 MB bound, 3.5 MB after). Linux x86_64 (rtx), nine actor programs c/danger/js/esm: 30 pass, 2 fail on the port and on the arc tip under one binary, 33 pass on the merge-base compiler; the two fails are `foreignThreadActorCreateFailsLoud` [c] and [danger], not this port's: the module initializer of `loopThread` (`std/core/promise/loop.cms`, `Atomic.create<int64>(0)`) runs after `MsMain` claimed the loop thread and erases the claim, so a foreign thread's actor create succeeds (emitted `loopOcms.c` `msLoopThread = create...(0LL)` in `Init000`, `_dispatch.c` `msClaimLoopThread();` before `MsMainInner();`). SAN cell of five of them passes. Not verified on this base: Windows, TSan, the 155-program sweep, self-host gen2 against gen3, and actor programs built for bare, wasm and emcc (an actor program built for `--os=bare --cpu=wasm32 --app=lib` stops at `std/core/system/heap/pages.cms:243` `Unresolved type 'CSize'` on the arc tip as well as on this port, before any actor code; the header no longer holds the queue bodies those targets would call).
`actor/actor.h` message access and send (`msMsgSetPtrShared`, `msMsgKind`, `msMsgReplyFuture`, the `msMsgComplete*` family with the bigint completer, `msActorPush`, `msActorSendOrDrop`): `std/core/actor/message.cms`, per-module `@compilerFunc @inline` copies, with `@exportName` wrappers `msActorSendOrDropOut` and `msActorPush` for kept C and the corpus fixture `latePush.c`; the C copies stay under `#if !MS_ACTOR_MESSAGE_STD` for bare, wasm and emcc. Pin `src/test/c/actorMessageIsStd.ms` (5 tests): green on the candidate, 1 of 5 on the merge-base compiler, red when `drop` is widened to `Ptr<void> | null` (the send is passed a closure object) and red when the `msActorPush` export is removed. The first attempt (2026-12-03, not kept) had four red corpus programs; one axis at a time on this base (message.cms edited, `MSCORPUS_LANES=c,danger`, rtx): `drop: Ptr<void> | null` alone gives exit 139 in actorLinkAndMonitorAgreeOnEveryBackend, actorDropReleasesUndeliveredArcAndString and actorDropReleasesUndeliveredArgs (the lowering-built send passes a function value, and codegen boxes it as `(&_clit1_)` instead of the function's address: `src/codegen/c/expressions.ms` call-argument shim; compiler card 2026-10-16-function-into-c-function-pointer-emits-msclosure, sighting 2026-12-04), `err` and `sink val` widened pass, and removing the `msActorPush` export alone fails the build of actorSendPastItsAliveCheck (its `latePush.c` calls `msActorPush` and `msMsgAllocSized` by their C names). On m1m (the window above) the arc tip, which holds this path, is within the spread of the C path in every cell: danger round trips 2358.1 against 2333.9 and 2335.2, sends 15.346 against 15.192 and 15.143, drain 7.233 against 6.927 and 7.215 (old and old2 differ by 4.2% from layout alone), and level at `--lto=off` and `--release`. Not verified: Windows and macOS corpus runs of this path on this base.
`actor/actor.h` job queue, visit end and `msActorProcess` (373 lines: the job record, lend, hold and drain, `msActorVisitEnd`, `msActorProcess`): `std/core/actor/jobs.cms`, the helpers `@inline` as the C was `static inline`, exports `msActorProcess`, `msActorJobsEnsure`, `msActorJobsTeardown` and `msActorJobsFree` for the kept C, which keeps the layouts and their prototypes. The visit pops the mailbox and the job queue through its own inline copy, so the call per message that the mailbox step left at `--lto=off` is gone (arm64 objdump of `msActorProcess`: no call to `msMpscPop`; pin `src/test/c/actorAnchorIsStd.ms`, 4 tests, 0 of 4 on main's std). Proof on rtx: actor guards 16 cells green, 31 actor corpus programs 129 cells with their atomics budgets. bench3 on m1m (arm64, 15 interleaved rounds, medians, old = main's actor files under the same candidate, load 18 to 21, not quiet): `--danger --lto=off` drain new/old 0.987 (the mailbox step alone was 1.079), rt 0.997, fill 0.998, pp 1.003, str 1.004; `--danger` every cell 0.997 to 1.000; `--release` rt 0.984, pp 0.991, str 0.999, fill 1.010, drain 1.012 (min 1.032), within the 4% this bench moves on layout alone. Not measured: a quiet host, x86_64.

### Kept, with the reason

| File (lines) | Reason |
|---|---|
| `fs/posix.c` 183, `fs/windows.c` 208, `fs/header.h` 53 (their prototypes, also included by `std/fs/index.cms` and `tools/managedToolchain`) | `msFsCloneFile`: `FICLONE` needs `__has_include(<linux/fs.h>)`, which a `when` cannot test. `msFsReadDirEntries` and `msFsReadDirNames`: parked on card `2026-10-22-nullable-ptr-to-extern-tag-struct-emits-a-field-copy-hook` |
| `core/dragonbox.h` 673 | vendored table (Boost licence) plus four accessors; the algorithm is `std/core/number/digits.ms` |
| `core/system.c` 533 | the codegen's raise ABI: the `msRaise*` family (cold, `_Noreturn`, variadic `msErrorf`), `msThrow`, `msMakeError`, `msErrorDestroy`, `msTestErrorFlag`, `msStringCopy`, `msStrLitConv`, futexes (Windows `GetProcAddress` pointers), the thread-local slots and `msErrorTypeInfo`. 24 `noreturn` uses, which `@exportName` cannot carry |
| `core/string.c` 200 | allocation and append primitives of the string representation (`msStringNew`, `msStringPrepareAdd`, `msStringAppendSlow`, `msStringClear`, `msStringEquals`), whose C body only `core/array.c`, actor and header callers still use; `msStringParseFloat` is the one name C, JS and the Raiser bridge bind (strtod, `#ifndef MSOS_SOLANA`) |
| `core/string.h` 238, `stringRep.h` 319, `system.h` 711 | static inlines and layouts the emitted C includes by name |
| `core/errorf.h` 13 | variadic `msErrorf`, called by 14 runtime files including owned ones (2026-11-22 audit) |
| `core/export.h`, `hostCpu.h`, `mulWide.h`, `hashBits.h`, `checks.h`, `cpus.h`, `buffer.h`, `bytesAlloc.h` | a macro, cpuid and xgetbv asm, `__SIZEOF_INT128__`, raw bits of a hash input, double-to-integer range macros, affinity masks (`pool.c:47` includes `cpus.h`), and the payload start and uninitialized allocation of a byte array. The last two could move if an uninitialized array primitive exists (not traced) |
| `core/base64.h` 248 | the SIMD kernels (NEON, AVX2) only; the scalar codec is `std/core/encoding/base64.ms` (`6b928a5177d`) |
| `core/testRunner.h` 31 | the C table `ms_test_main` takes and `msTestRaised` and `msTestRaise`; test builds only |
| `compress/crc32.h` 177, `miniz_export.h` 6 | carry-less-multiply and CRC intrinsics, included by `std/compress/inflate.cms` and `deflate.cms`; the stub that empties the vendored miniz's export macros |
| `raiser/bridge.h` 51 | a raw C function pointer in a struct, `dllexport` |
| `promise/combinator.h` 415 | macros the codegen emits by name (`MS_PROMISE_ALL_FOR_TI`, `MS_PROMISE_FIRST_FOR`, `MS_DEFINE_FUTURE_THEN_BOXED` in `src/codegen/c/types.ms`); the MetaScript combinators sit on it through `combinatorMs.h` |
| `promise/moduleEval.h` 45, `dispatch.h` 170 | layout pinned for the owned `dispatchFull.c`; raw function pointer `msModuleGuard`; asm macros |
| `promise/dispatchMs.h` 81, `moduleEvalMs.h` 143 | the field reads, macros and atomics under the MetaScript dispatcher and module evaluator (headers state it). `msAsyncWatch` is gone (126 to 110 lines): the async step's callback-ops table is `ASYNC_CB_OPS` in `std/core/promise/asyncStep.cms`, a module const passed by address to `msFutureAddCallbackOwned`; this compiler emits it as a braced static C definition with no init store (rtx, 2026-12-09: `msFutureCbOps ASYNC_CB_OPS__... = { .drop = msAsyncCbEnvDrop, .trace = msAsyncCbEnvTrace };`, call site `held_1_ = (&(ASYNC_CB_OPS__...))`; pin `src/test/c/asyncWatchIsStd.ms`, 3 of 3, red on the old files). `msActorStamp` and `msActorStampIf` take `drop` as `NoThrow<CFunction<...>>`, because a plain function-typed argument made every caller up to `msAsyncCb` test the error flag the C never made (7 `msErr` tests in the asyncStep unit before, 0 after) |
| `promise/combinatorMs.h` 131 | under the MetaScript combinators: closure values built for a callback, type-info allocations and the cast function-pointer calls of the then handler's value read. The element table's `make` and `collect`, the first-settled table's `deliver` and a catch's per-type `ok` are called from `.cms` through `NoThrow<CFunction<...>>` fields (`msPromiseVtMake`, `msPromiseVtCollect`, `msPromiseFirstDeliver`, `msPromiseInvokeOk` deleted; the five pool.cms calls through a worker, wake, poll and wait pointer use the same type). Before, a `.cms` call through a plain `CFunction` followed the call with a test of the error flag the C never made (`msPromiseAllTyped` read 264 instructions against 246, rtx, `--danger --lto=off`, 2026-12-05). Measured 2026-12-07, rtx x86_64, `--lto=off`, old tree (C shims) against new: `msPromiseAllTyped` 247 against 247 and `allTypedInputDone` 250 against 250 in `--danger` (249 against 249 `--release`), `msPoolRunEdge` 34 against 21, `msPoolCompensate` 21 against 24, `msPoolCompensateEnd` 131 against 117 (121 against 107 `--release`); Promise.all over typed elements and an async-step loop, old / new / same-tree control medians of 13 at load 13.8: 85.6 / 85.0 / 79.2 ms and 83.1 / 82.9 / 85.6 ms in `--danger` (the control beat old by 7%, so no cell is outside the noise). Pin `src/test/c/poolIsStd.ms`: 10 of 10 on the new tree, 3 of 10 red on the old. Not measured: arm64 machine code, a quiet host. The then, catch and finally callback-ops tables (`THEN_CB_OPS`, `CATCH_CB_OPS`, `FINALLY_CB_OPS`), `envJobDrop` and `envWatch` moved to `combinator.cms` as static consts passed by address (158 to 131 lines; `msPromiseThenWatch`, `msPromiseCatchWatch`, `msPromiseFinallyWatch` deleted; the `_Static_assert` that the output field is first stays in the header). Not measured: arm64 machine code, a quiet host. The calls of a then, catch or finally handler left it for a `try` in `combinator.cms` (2026-12-05, rtx x86, `--lto=off`, `zprobe/handlers.sh`): `msFutureFinallyCb` compiles to the same instructions (184 `--danger`, 181 `--release`); `msFutureThenCb` and `msFutureCatchCb` still read the flag once after the handler and now hold the completion that the shared `settleFromHandler` (130) held (150 to 216 and 66 to 163 `--danger`, 141 to 216 and 56 to 156 `--release`); old and new std interleaved, median of 21 runs at load 12-18: then 0.96-1.00, catch 1.00-1.03, the unchanged finally 1.00-1.01, minimums 0.993-1.007. Not measured: arm64 machine code, a quiet host |
| `promise/dispatchEmcc.c` 47 | `emscripten_sleep` (JSPI suspends the wasm stack in it), the host import `msb_wake`, exported `msb_pump`, the `_Noreturn` refusal |
| `promise/awaitGroup.c` 23 | the `MS_TLS_PUBLISH` block that gives kept C the future-release buffer's thread-local address: a load-time constructor has no spelling in std; the group on every target and the slot pool are `std/core/promise/awaitGroup.cms` |
| `promise/drain.c` 219 | every body kept (inventory 2026-11-23, nothing built): the orphan-failure ledger holds a process-wide mutex; `msDrainUntilIdle` is stored by kept `msArmExitDrain` in an `_Atomic` raw function-pointer hook, and a MetaScript function value is a closure pair; moving it needs the hooks registered as closures at init, a design change not traced |
| `net/socket.h` 230 | the Sun path layout, in-place edits of an `msString`'s length and payload, the header-line string that aliases thread-local storage, the static response cache (counted memory a thread-local cannot free at thread exit) |
| `bigint/bigint.c` 34, `bigint.h` 77 | the cell (sign, length, digits inline, no destroy), its type info, `msBigIntAlloc` and `msBigIntClone`, two fatal stops (a MetaScript export called from kept C is the first rule above) |
| `os.h` 31 | the Windows release call |
| `processHost.h` 26, `spawnLock.h` 17, `windowsEnvSort.h` 24, `envLock.h` 32 | CPU spelling from the C compiler on iOS and Android; the spawn lock and the environment read-write lock defined once in `system.c`; the Windows environment sort over `qsort` |

### Owned by another arc

Ask the owner before porting.

- `runtime-allocator`: `allocator.c` 1521 with `allocator.h` 90, `drc.c` 43 (`wc -l` 2026-12-07: only the slab and root thread-locals; the ledger and the flow counters are
  `std/core/system/drc/ledger.cms` and `stat.cms`, defined only under `-d:drcLedger` and `-d:drcStat`, which the
  harnesses pass beside `--passC=-DMS_DRC_LEDGER` and `-DMS_DRC_STAT` until `drc.h`'s macros move), `drc.h` 902,
  `promise/pool.c` 1105 with `promise/pool.h` 125, `promise/dispatchFull.c` 1836, `promise/awaitGroup.c` and `.h`,
  `promise/future.h`, `actor/*` (3023 lines), and the engines' core: `io/engine.h`,
  `engineReadiness.c`, `engineIOCP.c`, `engineUring.c`, `net/eventLoopUring.h` (their fs-watch
  halves are free). Each needs module-level thread-locals, now available, and moves with its C callers.
  The allocator's types and constants are in `runtime/allocatorLayout.h` (object code of `allocator.c` unchanged at -O3,
  four configs, rtx). Its guards reach a std module's calls by `--passC=-D` on libc names and macro constants only: a name
  the module exports cannot be renamed that way (duplicate symbol), so the guards select the `-d:allocProbePages` page layer
  and the `-d:allocProbeClock` clock through the runner's `// GUARD-FLAGS` directive. Core, Zero, Idle and Thread run on the
  real heap; the receive side, the batches and the remote send's slow path (`msHeapReceive`, `msHeapPostBatches`,
  `msHeapDropBatches`, `msHeapSendFreeSlow`) and a small chunk's relist and its note in the emptied list (`msHeapRelistSmall`,
  `msHeapNoteEmptied`) are in `std/core/system/heap/regionIndex.cms` beside the region index and the
  big-chunk path, and so are the thread's region (thread-local storage by value, its handle in `regionHandle`, moved to and
  from a pooled handle at acquire and release), the take paths (`msHeapRegionAlloc`, `msHeapRegionCalloc`,
  `msHeapRegionAlloc0`, `msHeapRegionTakeTracked`), the free path (`msHeapRegionFree`, spelled `msHeapAlloc` and so on by
  the macros in `allocator.h` unless the build is over malloc) and the remote send. Kept in C: the pool of retired handles
  with its lock (`msHeapPoolPop`, `msHeapPoolPush`), the thread-exit entries (`msHeapThreadRelease`, `msHeapThreadFlush`), the
  idle return and its clock turns, resize and the kept huge pages. Measured 2026-12-08 on rtx (gdb stepi, alloc then free of
  one block, new against the C): 16 bytes 87 against 87 instructions (`--lto=off`) and 76 against 72 (thin); 4080 and 65536
  bytes 493 against 502 and 481 against 485, two calls both (`msHeapAlloc`, `msHeapSplit`); the ten allocator guards, 21 cells,
  are identical to the C's. The timed A/B of 31 rounds is not run for this tree.
- `iter-fusion`: `core/array.c`, `array.h`, `checkedArith.h`.
- `std-crypto-ms`: `runtime/crypto/*` (4 files, 308 lines: `cpuFeatures.h` 173, `pureHw.h` 18, `ctValidation.h` 18,
  `randomFill.h` 99, `wc -l` 2026-12-08): `std/crypto/pure/hw.cms` compiles `pureHw.h` with the `cpuFeatures.h` it
  pulls, and `ctValidation.h` and `randomFill.h` stay. The vector ChaCha20 kernel is MetaScript
  (`std/crypto/pure/kernels/chacha20Simd.ms`); the C kernels the `.ms` kernels replaced and the glue only the test
  oracle compiles live in `src/test/crypto/oracle/`.

### Not verified here

The 2026-11-22 audit's "20 files with no reason anywhere" were settled one by one in that audit,
and this table follows it; the verdict for each was not re-read file by file today beyond the
headers and counts above. Not audited by this arc and given no verdict: `hcr.c`, `hcr.h`,
`hcrEngine.h`, `hcrHost.c`, `hcrTls.h` (`docs/HCR.md`), `manualMm.h` and `bareHeap.h` (the
`--mm=manual` manager and the `--os=bare` heap redirect),
`types.h`, `solana/*`, `arbitrum/*`, `promise/thread.h` and
`types.h`, `solana/*`, `arbitrum/*`, `locked.h` and
`actor/*` internals.
