# MetaScript Language Reference

This is the language reference: syntax and meaning, typing and conversion rules,
ownership and lifetime contracts, accepted and refused programs, and target-specific behavior.
For preferred data/API choices, module organization, formatting and complete authoring recipes,
read the [MetaScript Authoring Standard](LANG-PREFERENCE.md). The handbook applies these contracts;
it is not a second language specification. Before combining ownership, native bindings or parallel
work, read [Advanced contracts](CONTRACTS.md): foreign trust and internal proof gaps are different
boundaries, and acceptance is not a safety certificate.

Language-design rationale and dated measurements live in the
[historical design appendix](#appendix-historical-design-records). That appendix records earlier
stages and their evidence, not current feature status or additional language rules.

## Primitive Types

| Type | Description | C Mapping |
|------|-------------|-----------|
| `number` | IEEE 754 f64 (default numeric) | `double` |
| `string` | Immutable text; UTF-8 storage, UTF-16 default indexing | `msString` |
| `boolean` | true/false | `bool` |
| `char` | 8-bit character (numeric) | `char` / `int8_t` |
| `cstring` | C-compatible string pointer | `const char*` |
| `void` | No value | `void` |
| `never` | Unreachable (bottom type) | N/A |
| `null` | Null value | `NULL` |
| `undefined` | Alias of `null` (warns — prefer `null`) | `NULL` |
| `unknown` | Top type — a class or interface instance, counted; opaque until cast | `void*` |

**There is no `any`.** `unknown` is the sole top type: opaque, readable only
through an explicit cast. A native target has no dynamic member lookup, so an
annotation promising one would be a promise the backend cannot keep — the
checker rejects it and names the alternative.

#### `unknown`, `Ptr<void>`, `Handle<T>` — one construct per job

| job | construct |
|---|---|
| an object whose type is not known yet, e.g. Neon's `HostNode`, a node its render host owns | `unknown` |
| a raw address at a C boundary | `Ptr<void>` |
| keep an object alive while C holds its address | `Handle<T>` from `std/ffi` |

`unknown` is the managed top, the reference's `RootRef` and Swift's `AnyObject`:

- It holds class and interface instances only. A value (number, string, struct, closure),
  an array, a `Map`/`HashMap`, an `Arc`/`Locked` cell, an actor and a raw address (`Ptr`,
  `Borrow`, `cstring`) are refused on every way in — slot, argument, return and
  `x as unknown` alike (`src/checker/types.ms` `unknownRefusal`). An array or a map goes in
  a field of a class. Arrays and maps are out because only an object header names the
  destroy a type-erased release must run.
- It owns what it holds: a store counts, a release goes through the header's type, and a
  cycle through an `unknown` field is collected by the cycle collector.
- Reads need a cast. `u as C` for a class `C` is tested at run time on C and JS, and so is
  `base as Derived`: a wrong class stops the program with
  `Error: invalid object conversion: <runtime class> is not C`, exit 1, naming a value without a
  class (an object literal) `Object` on C, JS and the Raiser; `null` passes.
  `--danger` drops this test, as it drops bound checks, and `--mm=manual` has no type
  header to test. `u as C` has no unchecked spelling and `--danger` is its only switch; a
  `Ptr<void>` read (`(u as Ptr<void>) as C`) is the one untested path, as below.
  `instanceof` narrows an `unknown` on every backend and is never dropped.
- A class is a cast target out of `unknown`, and so is a generic class instance: each
  instantiation has its own identity, its own type info on C and its own class on JS, so
  `u as Box<number>` holding a `Box<string>` stops with `invalid object conversion`
  (corpus `687`, `688`). An interface has no run-time identity to test, so `u as I` is
  refused: make `I` a class, or keep the values in a discriminated union. `u instanceof Box`
  without type arguments is refused for the same reason: no instance is built from the
  generic itself. An instance carries its parent: with `class Pair<U> extends Base<U>` and
  `class Sub extends Base<int32>`, `u as Base<int32>` passes for a `Pair<int32>` and a `Sub`,
  and `u as Base<string>` on a `Sub` stops with `invalid object conversion`, exit 1, on C and
  JS (measured 2026-10-05).
- Conversion diagnostics name the source class, not its generated module-qualified
  identifier. The spelling includes generic arguments (`Box<int32>`) and preserves
  underscores in author names (`Source__MMarker`). A user-defined static `name`
  remains the user's value; it does not rename the type in an error.
  Measured on Windows x64, tree `490fa7bd9fc6`, with the native corpus harness over
  seven programs: `35 pass · 0 fail · 14 xfail · 0 xpass`; all C/ORC/JS/ESM
  diagnostic outputs are byte-identical. The xfails are the existing unchecked
  `danger` policy and measured Raiser static-member/static-init/stderr-capture
  limits, not waived C/JS failures. A separate unused-type-parameter probe
  reports `Phantom<string> is not Target` on C and JS.
  This measurement does not cover foreign JS constructors or an isolated
  performance run. Regression consumers: `classConversionDiagnosticNames`,
  `genericConversionDiagnosticNames`, `classConversionInStaticInitializationStops`.
- `x as unknown as T` is two conversions, up then a tested down, never a reinterpret:
  `i as unknown as K` for an `int32` is refused — write `i as K`. `null as unknown as T`
  compiles only where the slot is a pointer that may be nil: a class or interface instance, a
  function, `Ref<T>`, `Ptr<T>`, `Arc<T>`. A value struct, a fixed array, a span, a dynamic array,
  `Map`/`HashMap`/`Set`/`HashSet`, a string and a number refuse it with an error that names
  `T | null`, because a type without `| null` never holds null (measured on C and JS, 0bf22f324).
- An `unknown` reaches an actor only by `move`, and a spawn thunk sees a captured one as
  `Readonly<unknown>`, like every captured reference.

`Ptr<void>` is an address the DRC never counts. A C `extern` may not name `unknown` in a
parameter or a return — declare `Ptr<void>`. An object's address is `x as Ptr<void>`
(uncounted) and back is `p as C` (untested, like every `Ptr` read). The rest parameter of an
`extern` is the reference's untyped `{.varargs.}`: each argument reaches C as itself, so
`printf(fmt, s, n)` passes `s` and `n`, not an array.

`Handle<T>` (`std/ffi`) is a plain struct over the reference's `GC_ref`/`GC_unref`. The
reference has only those two procs, so the retain/borrow/take surface is Swift's `Unmanaged`,
the API already proven for C holding an object's address:

| MetaScript | count | use |
|---|---|---|
| `Handle.retain(x)` | +1 | `x` stays alive while C holds `h.ptr` |
| `Handle.borrow(x)` | none | C borrows while the owner outlives it, e.g. an object passing itself as a callback context |
| `h.ptr` / `Handle.at<T>(p)` | none | to C as `Ptr<void>` and back |
| `h.value()` | the caller's own reference | read the object |
| `h.take()` | the +1 comes back as the caller's reference | end the hand-off |
| `h.retain()` / `h.release()` | +1 / −1 | pair them with `defer` |

`T` is bound to `object`, as the reference's `GC_ref` takes only a `ref`: a class, an interface, an
array or a `Map` is counted, while a number, a boolean, an enum, a `string`, `Ptr<void>` or `B | null`
is refused at the call, at `Handle.at<int32>` and at a `Handle<boolean>` annotation, on C and JS alike
(measured 2026-11-07, wasmmix `refusedHandleNonObject`; before, C compiled `Handle.retain(1)` and
panicked in `msFfiRetain`). A struct, a closure or a `Vec<T>` passes the bound and is refused by the
std body with its own wording. Across the wasm boundary only a class crosses (`refusedHandleTarget`).

A `Handle` is copied freely; a second `release` is a use-after-free and a missing one is a
leak, both caught by the ledger and SAN lanes. On JS `h.ptr` is the object and the counts do
nothing. The retained form is `Handle.retain(x)` and the read is `h.value()`, not
`new Handle(x)`: a struct has no constructor, and a class
would make every handle a heap object. `using h = …` was dropped because `defer h.release()`
already does the same job.

Measured on tree `09e272c1`: corpus `643`–`648` on C drc/orc/danger, JS and ESM (SAN clean),
`bug599`–`bug601`, guards `unknownFieldCycleCollects` and `handleKeepsObjectForC` (a real C
file keeps the address; red with the retain or the release removed). Not measured: a
`--mm=manual` build of a conversion. Not covered yet: C `extern class` values are not refused
into `unknown` (the checker cannot tell a C extern class from a JS one declared in a shared
`.ms`), and the Raiser VM neither tests a conversion nor loads `std/ffi`.

Measured 2026-09-29 on tree `80d320e9`, C and JS: `(u as Ptr<void>) as B` passes an `A` untested
while `u as B` stops with `A is not B`. A conversion or an `instanceof` whose target class the
program never constructs runs on C too (`u as B` stops with `A is not B`, `base instanceof
Derived` is `false`; corpus `655` on C drc/orc/danger, JS and ESM); before it both were an
internal error on C.

**`unknown` is not a universal top type in the TypeScript sense**:
TS `unknown` accepts every value because every JS value is already boxed, while MS keeps
values unboxed. If you need "one of several concrete types," that is a discriminated union
or a generic, not `unknown`.

**`undefined` is accepted as an alias of `null`** for TypeScript
backward-compatibility, and warns so the code can be migrated to `null`. MS has
one absent value, not two.

```ms
function f(x: any): void {}          // ✗ 'any' is not a MetaScript type - use 'unknown' with an explicit cast
let a: undefined = null;             // ⚠ 'undefined' is an alias of 'null' - prefer 'null'  (compiles)
function g(s: string | undefined) {} // ⚠ same warning; behaves exactly as `string | null`
function h(x: unknown): void {}      // ✓
let t: Token | null = null;          // ✓ a slot that may be empty says so
```

### Sized Integer Types

Fixed-width integers for systems programming. These are true integer types in the C backend — not boxed floats.

| Type | Size | Signed | C Mapping | Range |
|------|------|--------|-----------|-------|
| `int8` | 8-bit | yes | `int8_t` | -128 to 127 |
| `int16` | 16-bit | yes | `int16_t` | -32,768 to 32,767 |
| `int32` | 32-bit | yes | `int32_t` | -2³¹ to 2³¹-1 |
| `int64` | 64-bit | yes | `int64_t` | -2⁶³ to 2⁶³-1 |
| `uint8` | 8-bit | no | `uint8_t` | 0 to 255 |
| `uint16` | 16-bit | no | `uint16_t` | 0 to 65,535 |
| `uint32` | 32-bit | no | `uint32_t` | 0 to 2³²-1 |
| `uint64` | 64-bit | no | `uint64_t` | 0 to 2⁶⁴-1 |

```typescript
const port: uint16 = 8080;
const flags: uint32 = 0xFF00FF00;
const fileSize: int64 = 4_294_967_296;  // > 32-bit range
const byte: uint8 = 255;

// Sized integers support all arithmetic and bitwise operators
const masked = flags & 0x00FF00FF;
const shifted = byte << 4;
```

**Type Promotion Rules**: A numeric conversion is implicit only when no value of the source can lose information. Sized integers widen into any integer type whose range contains them (`uint8` → `int16`/`int32`/`int64`, `uint16` → `int32`/`int64`, `uint32` → `int64`, and every same-signedness widening), `int8`..`uint16` widen into `float32`, `int8`..`uint32` into `float64`/`number`, `float32` into `float64`/`number`, and `number` ↔ `float64` alias. Every other numeric conversion — narrowing, a sign change that can alter a value, a wider integer into a float, `float64`/`number` → `float32`, and any float → integer at run time — is the programmer's word: `as`. The rule holds at every slot: declarations, assignments, returns, arguments (functions, methods, extensions, generic methods such as `Map.set`), union members, `sink` parameters, and the operands of arithmetic, comparison and compound-assignment operators. A comparison between a signed and an unsigned integer compiles only when one of the two types holds every value of the other (`uint8` with `int32`, `uint32` with `int64`) and then compares the values on every backend; `int32` with `uint32`, `int8` with `uint8` and any signed type with `uint64` need `as` on one side (corpus `mixedSignednessComparison`, handoff `relationalCheck`). The arithmetic operators `+ - * / %` follow the same rule between a signed and an unsigned integer (corpus `mixedSignednessArithmetic`, handoff `relationalCheck`); a literal operand adopts the other side's type. Into a union, a number goes into the member that holds it best, ranked as an overload is (`int16` into `int32 | string`, `int32` into `number | string`; `int32` into `int64 | number` takes `int64`, an integer widening over an integer → float conversion); when two members rank the same (`int16` into `float32 | number`) the conversion is refused and `as` names the member.

Constants follow Nim's literal rule, with one safety addition:

- An untyped constant — a literal, or a `const` declared without a type — is a literal: it flows into any slot that holds its value exactly. An integer literal is `int32` when it fits and `int64` past that; an expression of untyped integer constants folds exactly in 64 bits, so `const x = 100000 * 100000` is the `int64` 10000000000.
- A type parameter whose only evidence is an untyped integer literal takes the literal's type, as Nim's does, not TypeScript's `number`: with `function box<T>(v: T): T[]`, `box(0)` is `int32[]` and `box(3000000000)` `int64[]` on C, JS and the Raiser, and `const f: number[] = box(0)` is refused; `box<number>(0)` or `box(0.0)` gives `number[]`.
- Object literals joined by an array literal, a conditional, a `match` or an inferred return are joined field by field, as two numbers join: `[{ low: 11 }, { low: 4294967295 }]` is `{ low: int64 }[]` and prints 4294967295 on every backend. A field constant the joined field cannot hold is refused (`[{ low: u }, { low: -1 }]` with `u: uint32`, as `[u, -1]` is), and so is an element that is not a literal and has another field width (`[a, { low: 4294967295 }]` with `const a = { low: 11 }`). A spread joins with its element type (`[...int64s, 1]` is `int64[]`); a spread whose elements the array cannot hold as they are is refused, and so is one whose elements would each be converted into a union element (`[...strings, 3]`, which TypeScript types `(string | number)[]`).
- Array literals joined the same way widen their element type: `[[1, 2], [3, 4294967295]]` is `int64[][]` and prints 4294967295 on every backend, one level deeper too, `[[], [1, 2]]` is `int32[][]`, and `c ? [1] : [4294967295]` is `int64[]`; a constant the joined element cannot hold (`[[-1], [u]]` with `u: uint64`) and an element that is not a literal (`[a, [4294967295]]` with `a: int32[]`) are refused (corpus `nestedArrayLiteralWidths`).
- A typed constant keeps its declared type: `const MAX: int64 = 100` narrows into `int32` only through `as`.
- A float — literal or constant — never becomes an integer implicitly: `const i: int32 = 3.0` is refused; write `3`.
- An integer a float cannot hold exactly is refused even as a literal (`const f: float32 = 16777217`), and so is a `uint64`/`int64` past what the slot holds. `16777217 as float32` rounds on the programmer's word.
- A float literal or an untyped float constant goes into a `float32` slot rounded once, as Nim does: `const K = 0.1; const f: float32 = K` and `step(1.0 / 60.0)` with a `float32` parameter compile, and every backend holds the same `0.10000000149011612`. A float that would round to infinity is refused, literal or constant (`const f: float32 = 1e39`); Nim yields `inf`.
- A literal or an untyped constant beside a `float32` operand is `float32`, so `x / 1000.0`, `x * 2` and `x * K` with `const K = 0.1` stay `float32`. Nim keeps such an expression `float64` and narrows it at the slot, which the rule above refuses; the literal is rounded instead, once, where the source shows it.
- A compound assignment `x op= y` converts `y` to the type of `x` as an assignment would (Nim's `+=`(x: var T, y: T)): `int32 += int64` and `float32 *= number` need `as`, `uint8 -= 1` and `number += int32` do not. The bitwise forms (`&=` `|=` `^=` `<<=` `>>=` `>>>=`) keep their binary operator's rule instead: both operands of one integer type, so `int64 |= int32` and `uint64 <<= int32` need `as` while `uint8 |= 0x80` does not. A `number` target takes what the binary takes (`n |= 2` on 5 stores 7), and `int32 >>>= k` is refused because `>>>` gives a `uint32` the target cannot hold.

An `out` argument is written in place, so its variable must have exactly the parameter's type. Measured refusals name the rule, the value when it is a constant, and the fix:

```text
error: cannot convert 10000000000 to int32
error: implicit int64 → int32 conversion narrows — 'MAX' is declared int64, so its type decides, not its value 100; write an explicit 'as int32', or declare 'MAX' without a type
error: implicit float64 → int32 conversion takes the float 3.0, and a float never becomes an integer implicitly — write 3, or an explicit 'as int32'
error: implicit int32 → float32 conversion cannot hold 16777217 exactly (float32 has a 24-bit mantissa) — write an explicit 'as float32'
error: implicit int64 → number conversion in 'save' arg 0 may lose integer precision above 2^53 — write an explicit 'as number'
error: operator '+' would convert the int64 operand to number implicitly, which may lose integer precision above 2^53 — write an explicit 'as number' on it
error: 'f' arg 0: an out parameter of type number is written in place, so the variable must be number, not int64 — declare it as number and convert after the call
error: number out of range: '18446744073709551615' — an integer literal without a declared type is at most int64; declare the type that holds it (e.g. 'const x: uint64 = 18446744073709551615')
error: number out of range: '1e+39' is outside the float32 range (±3.4028235e38) — float32 would hold Infinity; keep the value in a 'number'
error: implicit int16 conversion into 'float32 | number' fits both float32 and number — write an explicit 'as float32' or 'as number'
error: implicit int64 → int32 conversion in '+=' narrows — write an explicit 'as int32'
```

Pins: `src/test/handoff/numericLattice.ms`, `numericConstants.ms`, `literalCoercion.ms`, `src/test/js/float32.ms`; corpus `1022`, `1031`, `1032`, `1034`, `anonymousLiteralFieldWidths`.

**`as` from one integer type to another** (measured 2026-10-15 on C, JS and the Raiser): into a signed type, a value in the target's range is kept and a value past it stops the program, a `uint64` past 2^63 into `int64` included (`value 9223372036854775808 not in range -9223372036854775808 .. 9223372036854775807`, exit 1). A constant outside is a compile error: `(9223372036854775808 as uint64) as int64` is `cannot convert 9223372036854775808 to int64`. Into an unsigned type the value wraps (`uint64` 2^63+5 `as uint32` is 5). `int64Bits(u)` reads a `uint64`'s bits as an `int64` (`int64Bits(18446744073709551615)` is -1). `--danger` drops the run-time check on C; JS keeps it. The signed overflow check of `+ - *`, unary `-`, `++`, `--` and `**` is separate: `--danger` drops it on JS too and the value wraps as on C (measured 2026-10-30, C and JS print the same: `int32` 2147483647 + 1 is -2147483648, `int64` 9223372036854775807 + 1 is -9223372036854775808, `int32` 123456789 * 987654321 is -67153019); the default and `--release` builds stop with `over- or underflow`. For a `uint64` past 2^63 into `int32`, C prints the value as a float (`value 9.2233720368547758e+18 not in range …`); JS and the Raiser print the integer. Pins: corpus `669`, `uint64ToInt64Checked`, `1033`; handoff `intLiteralBoundary`; the Raiser conversion tests in `src/raiser/vm.ms`.

**`--danger` on C and on JS.** On C, `--danger` emits the raw operation without its check, as Nim's `-d:danger` does. JS drops a check only where the unchecked result is C's defined result: signed `+ - *`, unary `-`, `++`, `--`, `<<` and `**` wrap in two's complement on both (C builds with the wrap flag). Where the unchecked C operation has no defined result (an index past the end, `as` out of range, `/` and `%` by 0, the minimum `/ -1`), there is no value for JS to equal, so JS keeps its stop. Measured 2026-11-13, msc `c62ba752f7de`, m1m (macOS arm64) and node: `xs[3]` of a 3-element `int32[]` prints `0` on C and stops on JS with `index 3 out of bounds (length 3)`; `int32` `7 / 0` prints `8290721580` on C and stops on JS with `division by zero`; `int32` minimum `/ -1` prints `8290721580` on C (the minimum on 2026-11-12, same host) and stops on JS with `over- or underflow`; `int8` minimum `/ -1` is -128 and `% -1` is 0 on both. Open, by the same rule: the minimum `/ -1` and `% -1` are signed overflows, so `--danger` should give the minimum and 0 on every backend and width (compiler inbox `2026-10-28-danger-drops-the-bounds-check-on-c-only`).

**Integer sweep** (2026-11-13, msc `c62ba752f7de`, corpus run on m1m): corpus `integerSweep` runs `+ - * / % & | ^ ~ ++ -- << >> **` and the compound forms on every unsigned width, `& | ^ ~ >>` on every signed width, and `as` from every integer type into every unsigned one, over edge operands (0, 1, 2, each type's extremes and halfway points), 1389 lines. C, `--danger` C, JS, ESM, the Raiser and SAN print the same, and the result equals values computed modulo 2^n outside MetaScript. Corpus `dangerSignedSweep` runs signed `+ - *`, the compound forms, unary `-`, `++`, `--`, `<<` and `**` under `--danger`, 504 lines, equal to the two's-complement wrap on C and, run by hand, on JS `--danger`. Not covered: shift counts at or past the width, `>>>`, signed `/` and `%`, floats and `number`, operands of two widths. C on Linux x86_64 runs in the land gate; Windows not run.

**`uint32` on JS** keeps C's value by trimming each result with `>>> 0`, as the reference trims every unsigned operation (`compiler/jsgen.nim` `unsignedTrimmer`, `binaryUintExpr`, Nim 15dd34468). One shape is emitted differently with the same output (`src/transform/coercion/uint32BitsJS.ms`): a function whose `uint32` locals are read only by `& | ^ << >> >>> ~`, `Math.imul`, a `uint32` `+`/`-` under one of those, or a copy into another of them, and which stores one of them inside a loop, holds all of them as int32 bits, storing `| 0` where the trim was. One read anywhere else (a comparison, a division, an argument, a return, a template, a closure) leaves the whole function trimmed. Measured 2026-11-21 on oci-u, node 24.1, best of 3 rounds, a candidate of `wt/std-crypto-ms` (c01a6da898f plus the pass) against the same tree without it: JS ChaCha20-Poly1305 seal 1 MB 129 → 207 MB/s, open 130 → 209 (noble 2.4.0 244 / 270); Argon2id, SHA-256, SHA-512 and SHA-1 unchanged, since no kernel of theirs qualifies. Rejected on rtx, node 24.1: holding each qualifying local alone, which made Argon2id t3/4 MiB 32 → 52 ms (its straight-line `mulHigh` held, `mixG` half held) and SHA-512 64 B 1.30 → 1.46 µs (`| 0` on every register copy of a half-held kernel). Pins: `src/test/js/uint32BitsRun.ms`, whose 13 run cases print the values computed modulo 2^32 outside MetaScript and equal C's.

### Float Types

| Type | Size | C Mapping |
|------|------|-----------|
| `float32` | 32-bit | `float` |
| `float64` | 64-bit | `double` |

`number` is `float64`. The `float32` type is available for interop with C APIs or GPU buffers that require single-precision. A `float32` has the same bits on every backend: JS rounds each float32 the program produces with `Math.fround` (a literal at compile time, every arithmetic result, every `as float32`, a 64-bit integer through a single-rounding helper), and C compiles with `-ffp-contract=off`, so `a * b + c` rounds the product the way JS does — measured `0.1 * 10 - 1` is `0` on both. The Raiser (macros, `--target=raiser`) rounds after every float32 operation and converts a `uint64` as unsigned, so corpus `1031`–`1033` print the same on C, JS and the Raiser. Not covered and not measured here: `sin`, `exp` and the other math library calls, which each backend takes from its own platform library.

> **Reserved keywords**: `int`, `float`, and `double` are reserved by the lexer (they cannot be used as identifiers) but are **not currently usable as type names** — use the sized forms (`int32`, `float32`, `float64`). The unsized aliases are reserved for a future revision.

### Byte Arrays (`uint8[]`)

`uint8[]` is a dynamic array of unsigned bytes. It is the standard type for binary data — file I/O, network buffers, cryptographic operations, and binary protocols.

The [string ↔ byte bridge](#9-string--byte-bridge) distinguishes an owning array from a
read-only view: `asBytes()` borrows a string's bytes; `asString()` decodes bytes into a new string.
Neither is permission to reinterpret their ownership or mutate a string through a byte view.

```typescript
const buf: uint8[] = [0x48, 0x65, 0x6C, 0x6C, 0x6F];
const text = buf.asString();
const view = text.asBytes();
const firstByte: uint8 = buf[0];
```

## Keywords (99 total)

### JavaScript/TypeScript Keywords
```
break    case     catch    class    const    continue
debugger default  delete   do       else     enum
export   extends  false    finally  for      function
if       import   in       instanceof        interface
let      new      null     return   super    switch
this     throw    true     try      typeof   var
void     while    with
```

### TypeScript-Specific Keywords
```
abstract  as        asserts   async     await     yield
constructor          declare   from      get       implements
infer     is        keyof     namespace never     of
private   protected public    readonly  require   satisfies
set       static    type      unknown
```

### MetaScript-Specific Keywords
```
match     when      unreachable
defer     distinct  move      out
struct    borrow    ref
macro     quote     extern    sizeof
test      assert
int8      int16     int32     int64
uint8     uint16    uint32    uint64
float32   float64
int       float     double                       (reserved, not yet usable as type names)
```

## Operators

### Arithmetic
| Operator | Token | Description |
|----------|-------|-------------|
| `+` | PLUS | Addition / string concat |
| `-` | MINUS | Subtraction / negation |
| `*` | STAR | Multiplication |
| `/` | SLASH | Division |
| `%` | PERCENT | Modulo |
| `**` | STAR_STAR | Exponentiation |

### Assignment
| Operator | Token | Description |
|----------|-------|-------------|
| `=` | EQUALS | Assignment |
| `+=` | PLUS_EQUALS | Add-assign |
| `-=` | MINUS_EQUALS | Sub-assign |
| `*=` | STAR_EQUALS | Mul-assign |
| `/=` | SLASH_EQUALS | Div-assign |
| `%=` | PERCENT_EQUALS | Mod-assign |
| `&=` | AMP_EQUALS | Bitwise-AND-assign |
| `\|=` | PIPE_EQUALS | Bitwise-OR-assign |
| `^=` | CARET_EQUALS | Bitwise-XOR-assign |
| `<<=` | LT_LT_EQUALS | Left-shift-assign |
| `>>=` | GT_GT_EQUALS | Right-shift-assign |
| `>>>=` | GT_GT_GT_EQUALS | Unsigned-right-shift-assign |
| `&&=` | AMP_AMP_EQUALS | Assign when truthy |
| `\|\|=` | PIPE_PIPE_EQUALS | Assign when falsy |
| `??=` | QUESTION_QUESTION_EQUALS | Assign when null |

`x op= y` stores `x op y` into `x` and evaluates `x` once: `a[next()] |= 1` calls `next()` once
(corpus `bitwiseCompoundAssignment` and, for `>>>=`, `940-unsignedShift`, on C, JS and Raiser).

`p ??= v`, `p ||= v` and `p &&= v` test `p` and store `v` only when the test passes, so `v` is not
evaluated otherwise; the object and index of `p` are evaluated once (`get().x ??= f()` calls `get()`
once, and `f()` only when `x` is null), and a struct is stored as a copy, as with `=`. Like every
assignment they are statements. A truthiness test of a struct place does not compile on C yet
(inbox `2026-10-16-union-value-in-a-condition-is-not-tested-by-truthiness-on-c`). Corpus
`logicalAssignment` on C, JS and Raiser.

### Comparison
| Operator | Token | Description |
|----------|-------|-------------|
| `==` | EQ_EQ | Equality — same as `===` (no `undefined`, so no loose form); the JS backend emits `===` |
| `===` | EQ_EQ_EQ | Equality |
| `!=` | BANG_EQ | Inequality — same as `!==`; the JS backend emits `!==` |
| `!==` | BANG_EQ_EQ | Inequality |
| `<` | LT | Less than |
| `<=` | LT_EQ | Less or equal |
| `>` | GT | Greater than |
| `>=` | GT_EQ | Greater or equal |

### Logical
| Operator | Token | Description |
|----------|-------|-------------|
| `&&` | AMP_AMP | Logical AND |
| `\|\|` | PIPE_PIPE | Logical OR |
| `!` | BANG | Logical NOT |

### Bitwise
| Operator | Token | Description |
|----------|-------|-------------|
| `&` | AMP | Bitwise AND |
| `\|` | PIPE | Bitwise OR |
| `^` | CARET | Bitwise XOR |
| `~` | TILDE | Bitwise NOT |
| `<<` | LT_LT | Left shift |
| `>>` | GT_GT | Right shift |
| `>>>` | GT_GT_GT | Unsigned right shift |

A `number` operand of a bitwise operator converts by ECMAScript ToInt32: `3000000000.7 | 0` is
`-1294967296` and `~2147483648` is `2147483647`, with a warning (corpus `958-numberBitwiseToInt32`,
`numberBitwiseOutsideInt32`). `>>>` on an `int32` or a `number` is the `uint32` TypeScript computes:
`-1 >>> 0` is `4294967295`, the count is masked to 31 so `>>> 32` shifts by 0, and
`const x: int32 = i >>> 1` needs `as int32` (corpus `unsignedShiftToUint32`). The same rule holds at
every width: `>>>` reads a signed operand's bits as the unsigned type of its own width, masks the count to
that width and has that type, so an `int8` -1 `>>> 0` is the `uint8` 255, an `int16` -1 `>>> 1` the
`uint16` 32767 and an `int64` -1 `>>> 0` the `uint64` 18446744073709551615; a signed target of `>>>=` is
refused, and an unsigned operand keeps its type (corpus `unsignedShiftOfEveryWidth`, `940-unsignedShift`,
`954-intArithWidths`). Each holds on C, JS and Raiser, measured 2026-10-05.

### Update
| Operator | Token | Description |
|----------|-------|-------------|
| `++` | PLUS_PLUS | Increment |
| `--` | MINUS_MINUS | Decrement |

### Special Operators
| Operator | Token | Description |
|----------|-------|-------------|
| `?` | QUESTION | Ternary / optional |
| `??` | QUESTION_QUESTION | Nullish coalescing |
| `?.` | QUESTION_DOT | Optional chaining |
| `.` | DOT | Member access |
| `..` | DOT_DOT | Exclusive Range (exclusive end) |
| `...` | DOT_DOT_DOT | Inclusive Range / Spread / Rest |
| `=>` | ARROW | Arrow function |
| `\|>` | PIPE_GT | Pipeline operator |
| `sizeof` | SIZEOF | Size of Type in bytes |

### Overloading an operator

A function named by the operator in backticks, with the left operand as its `this`
receiver, overloads that operator for its operand types:

```ms
export function `/`(this a: int32, b: int32): int32 { return a * 100 + b; }
export function `/=`(this ref a: int32, b: int32): void { a = -a - b; }
export function `%`(this a: int64, b: int64): int64 { return 77; }
```

On a built-in type a compound assignment is its own operator: `c /= b` calls a declared
`/=`, and declaring `%` alone leaves `n %= v` on the built-in `%`. With the declarations
above and `a = 10`, `b = 3` (`int32`), `w = 10`, `v = 3` (`int64`), `a / b`, `c /= b`,
`w % v` and `n %= v` print `div=1003 divAssign=-13 modOnly=77 modAssign=1` on C and JS
(corpus `compoundOperatorOverload`). The bitwise forms follow the same rule: a declared
`|=` on `int32` runs for `o |= b` (`orAssign=1003`), and a declared `^` on `uint32` alone
leaves `y ^= one` built-in (`xorOnly=7 xorAssign=13`). Raiser does not apply a user overload on a built-in
type yet and prints the built-in results.

### Punctuation
| Token | Description |
|-------|-------------|
| `(` `)` | Parentheses |
| `{` `}` | Braces |
| `[` `]` | Brackets |
| `;` | Semicolon |
| `:` | Colon |
| `,` | Comma |
| `@` | At sign (decorators) |

## Literals

### Numbers
```typescript
42              // Integer
3.14            // Float
1_000_000       // Underscore separator
0xFF            // Hex (0x prefix)
0b1010          // Binary (0b prefix)
0o777           // Octal (0o prefix)
  1e10            // Exponent
  1.5e-3          // Float with exponent
  123n            // BigInt (n suffix, integers only)
  0xFFn           // Hex/binary/octal BigInt (0x/0b/0o + n)
  ```

  ### Callable namespaces — `BigInt()` *and* `BigInt.asUintN(...)`

  A small closed set of global names is BOTH a callable function AND a
  namespace carrying static methods, like the JS primitive-wrapper globals:

  | Name | Call form | Static members |
  |---|---|---|
  | `BigInt` | `BigInt("123")` (string → bigint) | `asIntN(bits, v)`, `asUintN(bits, v)` |
  | `String` | `String(42)` | `fromCharCode(n)` |
  | `Number` | `Number(x)` | `isInteger(x)` |
  | `Boolean` | `Boolean(x)` | — |
  | `Symbol`, `Object`, `Array` | — | namespace surface |
  | `Buffer`, `JSON`, `Promise`, `Map`, `Set` | — | namespace only (not callable) |

  Verified surface (C == JS, `msc_n5` 2026-09-01):

  ```typescript
  const a = BigInt("123") + 0xFFn;          // 378
  a.toString(16);                            // "17a"
  BigInt.asUintN(8, 255n + 1n);              // 0n  (wraps mod 2^8)
  BigInt.asIntN(8, 255n);                    // -1n
  Number.isInteger(5);                       // true
  String.fromCharCode(72);                   // "H"  (one code unit per call)
  ```

  Rules:
  - `bits` is an int; the value must be bigint. Mixed `bigint`/`number`
    arithmetic is a type error — convert explicitly (`BigInt(n)`, `Number(b)`).
  - A local shadowing the name wins for the CALL form; the namespace arm only
    binds for function-kind symbols (`const BigInt = 5; BigInt.asUintN(1, 0n)`
    is "Property does not exist on int32", not a namespace hit).
  - Mechanism: `isTypeLevelAccess` in the checker (allowlist + `staticReceivers` cache).
    Pinned by corpus `744-namespaceCallSurface`, `743-bigintOps`.

  ### BigInt carriers & JSON

  - `Buffer.readBigUInt64LE/BE` / `readBigInt64LE/BE` return **bigint** — exact
    beyond 2^53 on both backends; `writeBig*` take bigint. Node parity.
    Pinned by corpus `746-bufferSurface`.
  - `JSON.stringify` **refuses bigint at compile time** (Node throws at
    runtime): `bigint is not JSON-serializable — convert with .toString()
    first`. `JSON.parse` never produces bigint.


### Strings & Characters
```typescript
"hello"         // Double-quoted string
'world'         // Single-quoted string
'a'             // a one-character string, as in TypeScript (not a char)
"line\nnext"    // Escape sequences: \n \t \r \\ \" \'

// Character code (compile-time fold, single-char literal only)
"a".code        // → 97 (zero runtime cost)
"\n".code       // → 10 (works with escapes)
```

### Template Literals
```typescript
`hello`                      // No substitution
`hello ${name}`              // With expression substitution
`${a} + ${b} = ${a + b}`    // Multiple substitutions
```

Physical LF, CRLF and CR line endings have the same LF value inside a template;
an escaped carriage return still has its escape value. The same rule applies to
interpolation heads, middles and tails, while source positions count CRLF once.

Measured 2026-10-06 on Windows x64, source tree `2220eaeb47c5`: lexer tests
376/376, including newline/escape/location variants. The unchanged
`headerImportSpelledInAString` oracle prints `34 32 32 kept` on C/ORC/danger/JS/ESM/Raiser;
before, CRLF made it print `35 32 32 kept` on all six. Tagged-template/raw APIs
were not added or revalidated.


### Backtick-Escaped Identifiers
```typescript
`if`            // Use reserved word as identifier
`my-var`        // Use invalid identifier chars
```

### Boolean / Null
```typescript
true  false
null  undefined
```

## Declarations

Declarations below are **module-level**: `class`, `interface`, `struct`, `enum`, `type`, `extern`,
`actor` and `macro` must appear at the top level of a file. Writing one inside a function body,
arrow body, bare block or `test` block is a compile error (`local <kind> 'X' is not supported yet -
move the declaration to module level`). A nested `function` is the one exception — it is a closure
and is fully supported. A declaration inside a module-level `when` block is module-level and works.

### Variables
```typescript
const x = 42;                    // Immutable binding
const x: number = 42;            // With type annotation
let y = "hello";                 // Mutable binding
let y: string = "hello";         // With type annotation
var z = true;                    // Function-scoped (legacy)
```

### Void

`void` is the return type of a function that produces no value. The type
rules follow TypeScript strict mode; the value follows the machine: a void
call returns nothing at the C ABI, so the few value positions TypeScript
forgives observe a materialized carrier instead — and with no `undefined`
in the language, that carrier is `null`.

Refused (measured against `tsc --strict`):

```typescript
function f(): void {}
const a: number = f();      // 'void' is not assignable to type 'number'
if (f()) {}                 // cannot be tested for truthiness (also while/for/ternary/!/&&/||)
const n = f();
const s = n + 1;            // operator '+' cannot be applied to 'void'
const b = n === 1;          // 'void' and 'number' have no overlap
const t = "n=" + n;         // a 'void' value has no text (also `${f()}`, String(f()), a never value)
function g(): int32 | void  // 'int32 | void' puts void in a union, and void is no value — write 'int32 | null'
```

The last two are refused where TypeScript accepts them (TS prints `undefined`; C printed
`<object>` without calling, JS `undefined`, the Raiser `null`), on C, JS and the Raiser alike
(measured 2026-10-16, candidate of `wt/type-refusals`; pins `checker3pass/scenarios/textOfVoid.ms`,
`checker3pass/scenarios/voidInUnion.ms`).

Forgiven, observing the null carrier — identical output on C and JS:

```typescript
const n = f();              // bind: n is void, carrier null
const eq = n === null;      // true
const m = n;                // chained bind carries null too
let x: void = f(); x = f(); // void slot, re-assignment stays legal
const aw = await h();       // h(): Promise<void> → aw is null
```

The bind lowers to `f(); const n = null;` and the binding is retyped to
null (C representation `void*`), so no `void` local, array element, or
async env field ever reaches the C emitter. TypeScript's
`undefined`-flavoured rules translate by one rename: `undefined` is
assignable to `void` there, `null` is assignable to `void` here.

### Functions
```typescript
function add(a: number, b: number): number {
    return a + b;
}

// Arrow functions
const add = (a: number, b: number): number => a + b;
const greet = (name: string): void => { console.log("hi " + name); };

// Async functions
async function fetch(url: string): Promise<string> { ... }

// Generator functions: the return type is Iterator<T> (Generator<T> does not resolve)
function* range(n: number): Iterator<number> { ... }

// Parameter destructuring — sugar for `const { label, count } = props;` at the top of
// the body. The pattern needs a type: an annotation, or the slot's contextual type.
interface Props { label: string; count: number; }
function Counter({ label, count }: Props): string { return label + count.toString(); }
const twice = ({ count }: Props): number => count * 2;
items.forEach(({ label }) => console.log(label));   // typed from the callback slot
function bad({ label }) { ... }                        // error: a destructured parameter needs a type annotation
```

A function whose return type needs a value, whether that type is written, contextual or inferred,
must return on every path; reaching the end of its body is an error. A `never` function must not
reach its end either.

```typescript
function sign(n: int32): int32 {
    if (n > 0) return 1;
    if (n < 0) return -1;
}   // error: 'sign' lacks an ending return statement: its return type 'int32' needs a value on every path

function fail(msg: string): never {
    if (msg == "") throw new Error("empty");
}   // error: 'fail' returns 'never' but can reach the end of its body
```

A bare `return;` beside `return <value>;` in a function without a return annotation makes the
return type nullable, and the bare return gives `null`: `function f(c: boolean) { if (c) return; return 3; }`
is `int32 | null` (TypeScript: `number | undefined`, and `undefined` is `null` here), and an async one is
`Promise<int32 | null>`. A function whose only returns are bare stays `void`. Where the return type is
written, a bare `return;` is accepted when that type holds `null` (it gives `null`) and refused when it
needs a value (`'f' returns 'int32', and a bare 'return;' gives no value: return a value, or write the
return type as 'int32 | null'`). Measured 2026-10-18 on C drc, orc, danger, JS and ESM (corpus
`bareReturnBesideValueReturn`: int32, string, a class, either order, nested in a loop, an arrow,
async through `await` and `.then`; checker3pass `bareReturnInValueFunction`). Not measured: the Raiser, and a bare return in a
function typed `unknown`.

A call to a function or method declared `never` ends the flow as `throw` does, so a guard
`if (!r.ok) { stop("no"); }` narrows the code after it, in a loop of any depth and in a macro body
(`error(...)` returns `never`); verified 2026-10-06, corpus `neverCallEndsFlow` and
`neverCallEndsFlowInMacro`, C and JS. Not verified: a `never` function reached through a function
value whose type is only a union or a generic parameter.

A function or method without a return annotation returns what its body returns, wherever it is
called from: a call checked before the callee's body (a later function, a later method through
`this` or a parameter, a module that imports this one back) checks that body first. A return type
that would depend on itself through another unannotated routine is refused; a call back that is a
statement discarding the result still infers. Measured on C, JS and the Raiser (corpus
`callBeforeTheCalleeBody`, `callBeforeTheCalleeBodyAcrossModules`):

```typescript
function a(n: number) { if (n > 0) return b(n - 1); return 3; }
function b(n: number) { return a(n); }
// error: cannot infer the return type of 'a': 'b' reads it while 'a' is still being checked (a -> b -> a); annotate the return type of 'a'
```

A routine that calls itself reads the type its returns before the call have given; it infers when
every later return keeps that type (`if (n < 2) return n; return fib(n - 1) + fib(n - 2);` is a
`number`). A self call before any return, or one that read a type a later return widens, is refused,
because the call would compute with the narrower type. Measured 2026-10-06 on C, JS and the Raiser
(corpus `selfRecursionKeepsItsInferredReturn`); before, `if (n <= 0) return 0; return f(n - 1) + 0.5;`
printed `0` on C and the Raiser and `1.5` on JS:

```typescript
function f(n: number) { return n <= 0 ? 0 : f(n - 1) + 1; }
// error: cannot infer the return type of 'f': it calls itself before any return gives it a type; annotate the return type of 'f'
function g(n: number) { if (n <= 0) return 0; return g(n - 1) + 0.5; }
// error: cannot infer the return type of 'g': this call reads it as 'int32', but a later return makes it 'float64'; annotate the return type of 'g'
```

A generator without a return annotation is an `Iterator<T>` of what it yields, joined as returns
are (`yield 1` and `yield 2.5` make `Iterator<float64>`); one with no `yield` of a value is refused,
and so is a `return` with a value in it. Measured on C and JS (corpus `generatorInfersItsYieldType`);
the Raiser does not run generators.

Local function declarations that sit next to each other see each other, so they may call each
other in any order; a local function is not visible before that run of declarations, and a `const`
or `let` is not visible before its own declaration. A local function called before its declaration
is checked needs its return type written. Measured on C, JS and the Raiser (corpus
`localFunctionsCallEachOther`):

```typescript
function counter(): () => number {
    let n = 0;
    function a(): number { n += 1; return n < 3 ? b() : n; }
    function b(): number { return a(); }
    return a;          // counter()() is 3
}
const a = (): number => b();
const b = (): number => 1;
// error: Undefined variable 'b': 'b' is declared later in this block, and a const or let is not visible before its declaration; ...
```

A branch join of a class and its subclass is the class: `flag ? new B() : new A()` with
`B extends A`, an `if`/`return` pair, an array literal and a `match` all give `A`, and the value
keeps its run-time class. Measured on C, JS and the Raiser (corpus `joinOfAClassAndItsSubclass`).

### Extension Methods

```typescript
// Instance extension — adds method to existing type via `this` receiver
function trim(this s: string): string { ... }
"hello ".trim();  // → trim("hello ")

// Generic instance extension
function push<T>(this arr: T[], elem: T): void { ... }
names.push("alice");  // T inferred as string from receiver

// Static extension — namespace method via `this typeof`
function floor(this typeof Math, x: number): number { ... }
Math.floor(3.7);  // → floor(3.7), receiver not passed
```

Instance: receiver prepended as first arg at call site. Static: receiver stripped, just a namespaced call.

A macro can take a `this` receiver too (`macro whereM(this src: Node, fn: Node)`), and `x.whereM(f)` is `whereM(x, f)`; `docs/LANG-METAPROGRAMMING.md` §Macro Invocation Forms owns its rules and measurements.

An extension on an actor is a free function on the caller's side, not a message: `a.describe()` for `function describe(this a: A): string` is a `string` with no `await`, its body reaches the actor only through its messages (a field read there is refused), and an `async` one is `Promise<T>` as declared. Measured 2026-10-31 on C, `--danger`, JS and ESM (corpus `actorExtensionIsCallerSide`, handoff `actorFieldIsolation`): `a.describe()` prints `A ext` and `b.describe()` on a second actor prints `B ext`; the Raiser has no actors.

An array receiver says what the method does with the array, and a value `Vec<T>` (no RC header) never
reaches a body that could keep it:

| receiver written in MetaScript | takes | body may |
|---|---|---|
| `this arr: Vec<T>` | `Vec<T>`, `T[]`, `Readonly<T[]>` | read |
| `this arr: Span<T>` | `Vec<T>`, `T[]` (a `const` Vec is refused: `cannot view 'v' as a writable Span`) | write elements; cannot store or capture the view |
| `this ref arr: Vec<T>` | `Vec<T>` local or struct field, `T[]` local or class field (a `const` is refused: `cannot pass 'v' to a 'ref' parameter`) | resize (`push`, `pop`, `splice`); cannot store or capture it |
| `this arr: T[]` | `T[]` only | keep (store, capture, return) |

A `Vec<T>` called on a `this arr: T[]` function is a checker error naming the three forms above. An
`extern function … this arr: T[] … from "&…"` (std's `push`, `pop`, native `sort`) borrows the array for
the call and never keeps it, so it takes a `Vec<T>` too. The std array readers (`indexOf`, `includes`,
`join`, `slice`, `at`, `concat`, `map`, …) are `Vec<T>`, the element-wise mutators (`sort`, `reverse`,
`fill`) are `Span<T>` with no result, except on a `Vec` of numbers or strings, where they are
`this ref arr: Vec<T>` and return the receiver as TS does (`const s = v.sort(); s.length`), and on a
`T[]`, where they return the array; the resizers (`shift`, `splice`, `shrink`, `setLength`) are
`this ref arr: Vec<T>`. Measured 2026-12-02 on C, danger, JS, ESM and the Raiser on a candidate of arc
iter-fusion (corpus `sortReverseOnInlineVec`, `arrayMutatorReceiverShapes`,
`arrayMutatorsReturnTheirReceiver`: 47 cells pass).
Measured 2026-10-25 on C and JS (corpus `arrayMutatorReceiverShapes`, `refVecReceiverOnHeapArray`,
`arrayReaderReceivers`, handoff `storageMutability`); not measured on Raiser.

### Classes
```typescript
class Point {
    x: number;
    y: number;

    constructor(x: number, y: number) {
        this.x = x;
        this.y = y;
    }

    distance(): number {
        return Math.sqrt(this.x * this.x + this.y * this.y);
    }
}

// Inheritance
class Point3D extends Point {
    z: number;
    constructor(x: number, y: number, z: number) {
        super(x, y);
        this.z = z;
    }
}

// Access modifiers
class Service {
    private key: string;
    protected data: number;
    public name: string;
    readonly id: number;
    static count: number;
}
```

A subclass that declares no constructor runs its parent's with the arguments of its `new`, as
TypeScript's implicit `constructor(...args) { super(...args); }`: the parent's body runs first, then
the subclass's field initializers. A missing argument takes the parent's default, evaluated in the
parent's module, also in an explicit `super(...)`; a parent below a generic instance takes the
instance's parameter types.

In a class that declares a constructor, a field without an initializer whose type has no default
value (an array, a class instance, a `Map`, a function) must be assigned on every path of the
constructor body, as `tsc --strict` requires (TS2564). An assignment in only one branch, in a method
the constructor calls, in a nested function, or after an early `return` does not count: `Field
'items' has no initializer and is not assigned on every path of the constructor`, reported at the
field (C, JS and Raiser alike). A path that throws needs nothing. Numbers, booleans, strings and
structs keep their zero value on C and the Raiser; `items?: T[]` and `items: T[] | null` start
null; `items!: T[]` is refused, since nothing would assign it. A class without a constructor is not
checked yet (checker3pass `constructorFieldAssignment`).

```typescript
class Base { u: int32; constructor(u: int32, w: string = "p") { this.u = u * 2; } }
class Sub extends Base { n: int32 = 5; }
const s = new Sub(7);                               // s.u == 14, s.n == 5
```

Measured 2026-10-05 on C, `--target=js` and `--target=raiser` with corpus `inheritedConstructor`
(two levels, a default read from another module, `extends Box<int32>`, a generic subclass) and
`superForwardsRestParameter` (a rest parameter; on the Raiser since 2026-10-06, with corpus
`restParameterAcrossModules` for an imported class's constructor).
Before, C and the Raiser filled the fields positionally and skipped the parent's body, and JS threw
"Must call super constructor". A call through the parent runs the subclass's override on all three
backends (corpus `overrideDispatchThroughBase`); `instanceof` and a checked `as` answer the same on the
Raiser since 2026-10-06 (corpus `classIdentityEveryLane`, `732-dynamicDispatch`).

`super.m(args)` runs the parent's `m` on `this` and never the override that is running: from an
override or any other method, through levels where the parent only inherits `m`, and from a subclass
of a generic instance. A parent's field read through `super` is refused (`Class field 'n' defined by
the parent class is not accessible in the child class via super`), as TS refuses it. Measured
2026-10-31 on a candidate of this tree: corpus `1266-superMethodCall` prints `5`, `11 21
base+mid+top`, `A.m via grand`, `7 got` on C, JS and the Raiser, and runs clean under SAN. Before, the
checker refused `super.m()` with `Property 'm' does not exist on type 'P'`.

**Abstract classes.** An `abstract` method declares its signature without a body and is answered by
each concrete subclass, so a call through the base always reaches a body:

```typescript
abstract class Shape { abstract area(): number; describe(): string { return "shape"; } }
class Square extends Shape { area(): number { return 4; } }
const s: Shape = new Square();                      // s.area() == 4
```

`new Shape()` is refused (`Cannot create an instance of the abstract class 'Shape'`), and so is a
concrete class that leaves an inherited abstract method unanswered (`Non-abstract class 'Sq' does
not implement inherited abstract member 'name' from class 'Shape'`), an abstract method in a class
that is not abstract, a `static` or bodied abstract method, and `super.area()` on an abstract
method. Measured 2026-10-31 on a candidate of this tree: corpus `1265-abstractMethodReturnsValue`
(directly and through an abstract class extending another) prints the same on C, JS and the
Raiser; the refusals are pinned by checker3pass `abstractMembers`. Before, `abstract area(): number;`
was refused as a body that falls off its end, and an unanswered `abstract name(): void` ran an empty
body. Not covered: an `abstract` property, since a subclass cannot redeclare an inherited field
(`field 'x' redefines inherited field`).

### Interfaces

Interfaces are **reference types** — heap-allocated, reference-counted via DRC. They work identically across JS and C backends. A method signature is the function-typed property of the same name (see below).

```typescript
// Data shape (fields only)
interface Point {
    x: number;
    y: number;
    label?: string;        // Optional property
}

// Behavioral contract (with methods)
interface Shape {
    area(): number;
    perimeter(): number;
}

// Both (fields + methods)
interface ISerializable {
    id: string;
    serialize(): string;
}

// Extends
interface Circle extends Shape {
    radius: number;
}

// Construction — object literals (heap-allocated, reference-counted)
const p: Point = { x: 1.0, y: 2.0 };
```

**Method signatures**: `onPress(): void` means exactly `onPress: () => void`, and `label?(n: int32): string` means `label?: (n: int32) => string`: one member with a function type, so layout, calls, assignability and optional narrowing are the property's. A handler is a function value in the literal, `{ onPress: () => { ... } }`; parameters compare strictly, as for the property, so `f(e: Ev): void` refuses `(e: MouseEv) => ...` (`parameter 'e' takes MouseEv, but the expected function passes it Ev`). Refused at the declaration: a generic signature (`m<T>(x: T): T`), two signatures of one name, a signature and a property of one name, a signature without a return type, `function m(): T`, and any signature in a `struct`. A class method does not satisfy such a member, because the member is a field of the instance; write the class's member as the property `onPress = () => ...`. Object-literal method shorthand is described below. Measured 2026-10-25 on C and `--target=js` (corpus `interfaceMethodSignature`, handoff `interfaceMethodSignature`): `interface Props { onPress(): void; label?(n: int32): string; }` with `const p: Props = { onPress: () => { console.log("x"); } }; p.onPress();` prints `x`; a `Shape { area(): number; perimeter(): number; }` extended by `Circle` is built by the literal `{ radius: 2, area: () => 12.5, perimeter: () => 6.25 }`; `class Sq implements Shape { area(): number { return 4; } }` is `Class 'Sq' incorrectly implements interface 'Shape': property 'area' is missing in 'Sq'`. Not measured on the Raiser.

**Object-literal method shorthand**: `{ f(n: int32): int32 { ... } }` and `{ async f() { ... } }` mean exactly `{ f: function (n: int32): int32 { ... } }` and `{ f: async function () { ... } }`: the same node, so the return type is declared, contextual or inferred as for the function expression, and `this` follows the function expression's rule. `this` and `super` in either form are refused with `'this' in a function inside an object literal is not supported: write an arrow function or a class` (and the `'super'` twin); write an arrow or a class. Refused with a named parse error: `*g() {}` and `async *g() {}` (a generator function expression in a literal does not compile on C: `YieldExpr reached C codegen unlowered`) and a computed name `["f"]() {}`; `get x() {}` and `set x(v) {}` stay parse errors. The formatter prints the shorthand as written. Measured 2026-10-25 on C and `--target=js` (corpus `objectLiteralMethodShorthand`, handoff `objectLiteralMethodShorthand`): `const typed = { f(): int32 { return 7; } }; const inferred = { g() { return 4; } };` prints `typed=7 inferred=4`, and `const props: Props = { onPress(): void { ... }, label(n: int32): string { return `#${n}`; } }` through an interface with method signatures prints `press=1/#7`. Not measured on the Raiser.

**Optional fields**: `label?: string` desugars to `label: (string) | null` — omitting the field at construction stores `null`, and a null check narrows back to the base type (verified 2026-08-13, corpus `015-optionalFieldNull`, C+JS):

```typescript
interface Handler { tag: int32; cb?: (x: int32) => int32; }
const h: Handler = { tag: 1 };            // cb omitted → null
if (h.cb !== null) { h.cb(7); }           // narrow, then call
```

`JSON.stringify` leaves out an optional field that holds `null`, as TypeScript leaves out an absent property: `interface P { name: string; nick?: string; nul: string | null }` writes `{ name: "a", nul: null }` as `{"name":"a","nul":null}`. A field typed `T | null` without `?` still writes `null`, and `nick?: string | null` holding `null` is left out, because MS cannot tell it from absent. The mark reaches nested, array, class, inherited, generic, intersection, anonymous, union-variant and imported shapes; `JSON.parse` reads a missing optional key as `null` (measured 2026-10-21 on C, JS and the Raiser; corpus `jsonOptionalFieldOmitted`). Not measured: the CBOR encoder, which does not read the mark.

**Fields without a default value** (measured 2026-10-06 on C, JS and the Raiser; checker3pass `constructionFieldInit`, corpus `constructionGivesEveryField`, `classFieldZeroValue`): a field whose type has no default — an array, a class instance, a `Map`, a function, or a struct holding one — must be given wherever the object is built. An object literal that omits one is an error (`field 'items' must be initialized: type 'int32[]' has no default value`) unless the class declares an initializer for it. `new C()` of a class without a constructor is an error when such a field, its own or a parent's, has no initializer (`'new Rec()' leaves 'items' without a value`). Value fields (numbers, `boolean`, `string`, a struct of those) keep their zero value; `?` and `| null` opt out, and a nullable function defaults to `null`. A literal type or a union of literals has a default only when the zero of its base is a member: `"" | "x"` and `0 | 3` keep theirs, while `"a" | "b"`, `3 | 4`, `7`, `true` and a union mixing strings and numbers (`"Z" | 1`, `"" | 1`) have none, so leaving such a field out of a literal, a struct holding one, `new Array<F>(n)`, growing an array of it and an unfilled `F[2]` slot are refused like an array field (`field 'f' must be initialized: type '"a" | "b"' has no default value`); before, C read `""` or `0`, no member of the type, and JS read `undefined` (measured 2026-11-21 with `msc check` and `msc build --target=js` on a candidate of arc fix-omitted-literal-union; checker3pass `constructionFieldInit`). A literal type that holds its zero reads that zero when omitted on every backend: `"" | "x"` reads `""`, `0 | 3` reads `0`, `false` reads `false` (measured 2026-11-21 on C, danger, JS, ESM and the Raiser on a candidate of arc fix-omitted-literal-union; corpus `omittedLiteralFieldTakesItsZero`; before, JS read `undefined`). Before this rule the omitted field read as nil: `b.items.length` crashed on C, JS and the Raiser. `tsc` refuses every omitted non-optional property (TS2739/TS2741), value fields included; MS keeps the zero value for those. Under `satisfies` the omission is refused as in TypeScript (§`satisfies`). A class field without initializer, a struct-valued one included, reads its zero value after `new` on JS as on C (it read `undefined` before). `new S(a, b)` on a struct is the object literal `{ f0: a, f1: b }` of its first fields and is checked as that literal, so `new Holds("t")` of `struct Holds { tag: string; xs: int32[]; }` is `field 'xs' must be initialized`, and `new Proof()` of another module's struct with a private field is refused as `{}` is; `new S()` of a struct of value fields gives the zero value (measured 2026-10-22 on C, JS and the Raiser; corpus `positionalNewStruct`, `positionalNewNestedStruct`, checker3pass `constructionFieldInit`, handoff `fieldVisibility`; before, JS threw `S is not defined`, the Raiser had no constructor, and C built the omitted array as nil).

**Field initializers in an object literal** (measured 2026-10-07 on C, JS and the Raiser, ASan clean; corpus `literalFieldInitializer`, checker3pass `constructionFieldInit`): an object literal of a class type runs the initializer of every field it omits, own or inherited, the same initializer `new C()` runs. `class C { k: int32 = 5; xs: int32[] = [1, 2]; }` gives `{}` → `k` 5, `xs` `[1, 2]` (before: `k` read 0, an omitted `xs` crashed). Each literal runs its own copy, once, after the fields it names, so a call in an initializer runs per literal and not at all when the literal gives the field; names in the initializer resolve in the class's module (a private constant of another module works, a local of the same name at the literal does not capture it). Generic classes (`G<string>`, and `G<T>` inside a generic function) and nested literals (`inner: Inner = {}`) take them too. An initializer that reads `this` is refused at the literal (`field 'b' of 'T' has an initializer that reads 'this', which an object literal cannot run`); today such an initializer is already refused at its declaration. A class that declares a constructor takes them too, without running the constructor. A literal with a spread takes no initializers. Not measured: a spread whose source lacks an initialized field. A `struct` field takes no initializer, so a struct literal is unchanged.

**Locals read before they are assigned** (measured 2026-10-12 on C, JS and the Raiser with a candidate built from tree `d98cdaec6f8d03752dd344dda894df6e3d05a478`; handoff `useBeforeAssign`, corpus `outArgumentUnassigned`): a function-local variable declared without a value must be assigned on every path before it is read, for every type, the TypeScript rule (TS2454). `let n: int32; return n;` and `let n: int32; if (c) { n = 1; } return n;` are `'n' may be read before it is assigned` on all three backends; an assignment in a loop body does not count for a read after the loop. Writing a field or an element is a read of the variable: `let p: P; p.x = 1;` is the same error, so a struct is built with a literal and a sized array is declared `let buf: uint8[4] = [];` (zero filled). An `out` argument is the assignment: `let a: int32; let s: string; fill(out a, out s);` then reading both prints `5 five` on all three. A variable whose type admits `null` (`T | null`) reads as `null` without an assignment. Module-level variables are not checked. `--strict-defs`, which used to turn this into a warning, is gone (`unknown option '--strict-defs'`). Whether the callee writes its `out` parameter is checked where the callee is declared (see Parameter Modifiers); `out a` passed to a `ref` or plain parameter is an error.

**A struct with a private field has no default value outside its module** (measured 2026-10-12, same candidate, same three backends; guard `solanaPdaForgeRefused`, handoff `fieldVisibility`): for `export struct Proof { private n: int32; }`, another module cannot bring a `Proof` into being except through a function of the declaring module. `const a: Proof = {}` and `{} as Proof` are `type 'Proof' has a private field and can only be built by the module that declares it — obtain one from that module`; `const c: Proof[2] = []` is `2 of 2 slots are left without a value`; `new Array<Proof>(2)` is `would fill the array with default values`; a struct that holds a `Proof` cannot omit that field; and an `out` argument assigns such a variable only because the callee must write its `out` parameter on every path (`function leave(out p: Proof): void {}` is `'p' is not assigned on every path` where it is declared, so `let p: Proof; leave(out p); needs(p)` cannot forge one). A module-level `let g: Proof;` is `'g' is declared without a value`. Inside the declaring module nothing changes. `as` to a struct takes only a struct it is related to (itself, a distinct of it, a struct it extends or that extends it), a union holding one, or an object literal: `(0 as uint64) as Proof` is `cannot convert uint64 to Proof: only a struct, a distinct of it, or a struct it extends converts to a struct`, and so are a string, an enum, an array, a function, a `Map`, a `Promise` and `T[] | null` as the source (measured 2026-10-12 on the three backends, candidate of tree `1af2a5e74d0bcf99ee42267467cdc99e4127a310`; handoff `fieldVisibility`). Growing an array by assignment is the same hole: `d.length = n` (and `+=`, `-=`, and `d.setLength(n)`) on an array whose element has no default value (a class, a `Map`, a function, an array, or a struct holding a `Proof`) is `'length' cannot be assigned on an array whose elements have no default value, because it could grow`, also through a generic `function g<T>(a: T[], n: int32) { a.length = n; }` instantiated with such a `T`; only the literal `d.length = 0` is accepted, because zero cannot grow. `d.shrink(n)` cuts to `n` elements and destroys each dropped one; `n` outside `0 .. d.length` is `value 5 not in range 0 .. 2` and exit 1 on C and JS (the Raiser VM reports its own `raiser runtime error`). Arrays of `int32`, `string`, a scalar struct or `T | null` keep `length = n` (measured 2026-10-14 with the candidate of this arc; handoff `arrayLengthGrowth`, corpus `arrayShrinkValid`, `arrayShrinkOver`, `arrayShrinkNegative`). Not measured: `d.setLength(n)` on the Raiser for such an element, which is not refused there.

`?` is a parse error on `struct` fields (a value type would silently become a union — write the union explicitly) and on class methods (declare a function-typed property instead). `?` applies to interface fields, class properties, and anonymous object types alike.

**C backend**: Interfaces emit as C structs, passed by pointer (`T*`), heap-allocated with DRC refcounting.

### Structs

Structs are **value types**; their fields and lifecycle hooks determine the cleanup owed.
“Value” does not mean “no DRC overhead” when a field owns managed data. A parameter's ABI
optimization is not write-back permission: see [parameter modes](#parameter-modifiers).
Other behavior is written as extension functions; current syntax and authoring choices are
in [LANG-PREFERENCE.md](LANG-PREFERENCE.md#5-values-for-data-references-for-sharing).

```typescript
// Direct declaration (fields only)
struct Vec2 { x: float64; y: float64; }
struct Color { r: uint8; g: uint8; b: uint8; a: uint8; }

const p: Vec2 = { x: 1.0, y: 2.0 };  // stack-allocated

// Intersection with data-only interfaces
interface IUser { name: string; age: number; }
struct SuperUser = IUser & { role: string; };
```

#### Computed keys

An object literal's fields are fixed at compile time, so a computed key must be a string literal: `{ ["lit"]: 3 }` is the field `lit`, as in TypeScript. Any other key expression is the error `a computed key must be a string literal` at its `[`, including `[k]` for `const k = "kv"`, because MetaScript types `k` as `string` where TypeScript types it `"kv"`; keys known only at run time belong in a `Map<string, T>`. TypeScript gives such a literal an index signature, which a struct cannot carry. Inside a macro argument the key is kept for the macro (`docs/LANG-METAPROGRAMMING.md`, Macro Invocation Forms).

Measured 2026-10-15 on a candidate built from `wt/fix-computed-key`: `{ ["lit"]: 3, plain: 4 }` prints `{"lit":3,"plain":4}` on C, JS and the Raiser (corpus `computedKeyStringLiteral`); `[screen.wide]` and `[k]` are refused on C and JS, and two computed keys give two errors (`src/test/handoff/computedObjectKey.ms`). Before, every computed key was stored as the field `__computed__`: one printed `{"__computed__":1}`, two collapsed into one field on JS and failed in clang on C. A numeric literal key `[1]` is refused the same way, while TypeScript names the field `1`. Not measured: a computed key in a literal whose expected type is a class or an interface.

#### Field Decorators

A `struct` or `interface` field takes `@name` or `@name(args)` decorators before its name. A field decorator is metadata: it has no initializer contract and no run-time effect, and no code is emitted for it, so a decorated declaration has the same layout and the same emitted C and JS as the plain one.

```typescript
struct Accounts {
    @signer @writable maker: Pubkey;
    @seeds("config", mint) @bump(config.bump) config: Pubkey;
    @address(SYSTEM_PROGRAM_ID) vault: Pubkey;
}
```

- The name must resolve, in the scope of the declaration, to a function or a macro (`@ns.name` through a namespace import works). An unresolved name is the error `Cannot find name 'x'`, and a name that resolves to anything else is `'x' is not callable as a decorator`; the decorator is never called.
- Arguments are kept as unevaluated syntax: `mint` and `config.bump` above need not name anything in scope.
- A macro reads the decorators of field `i` through the declaration (`getImpl(bindSym(name))`, `interfaceFieldDecorators[i]`) or through the type view (`getTypeArg()` / `getTypeImpl`, `typExprFieldDecorators[i]`): a list of `MacroInvocation` nodes, each with `macroName` and `macroArgs`. The row exists for every field, empty when the field has none. See `docs/LANG-METAPROGRAMMING.md` "Reading types from a macro body".
- Decorators on a class field keep the TC39 meaning (a function applied at compile time); only `struct` and `interface` fields are metadata.
- An `extends` child lists only its own fields in `interfaceFields`, so a parent's decorators are on the parent's declaration; in the type view (`typExprFieldDecorators`) an inherited field's row is empty.

Measured 2026-10-03 on a candidate built from tree `3c0765fc6b98bb83a2aedf4dae041b2e26252709`, shared machine: `msc run` of `src/test/corpus/programs/structFieldDecorators/main.ms` printed its `@stdout` line on C and with `--target=js`; a decorated and a plain `struct` or `interface` emit byte-identical C (`src/test/c/structFieldDecorators.ms`) and JS (`src/test/js/structFieldDecorators.ms`); the class decorator guards `src/test/guard/decorator*.ms` and `decorated*.ms` passed on C, except `decoratorReplace.ms`, which fails identically on the parent commit. Not measured: the type view of a generic struct instance (`getTypeArg()` cannot resolve `Pair<int32>` at the call site), LSP hover or go-to-definition on a decorator name, and the editor grammar.

#### Struct Parameter Passing

A struct parameter is a **read-only view** of the caller's value (see Value Bindings Are Read-Only Views): the callee reads it at no copy cost, and a write through it is a compile error. To change the caller's value, declare the parameter `ref`; for a scratch copy, copy it into a local. The compiler picks the C ABI from the size:

```typescript
struct Vec2 { x: float64; y: float64; }

// Read only → value (small) or const T* (big) — zero copy
function length(v: Vec2): float64 {
    return Math.sqrt(v.x * v.x + v.y * v.y);
}

// ref → T* — the write reaches the caller
function reset(ref v: Vec2): void {
    v.x = 0;
    v.y = 0;
}

// A local copy is the caller-safe way to work on a changed value
function shifted(v: Vec2): float64 {
    let local = v;
    local.x = 10;
    return local.x;
}
```

The parameter keeps the value it had at the call: when the callee writes the caller's struct through another path (a module variable, an object field, an array element), the caller copies the argument first, so `v` reads as a copy would on every backend (corpus `structParameterKeepsItsValueWhenTheCallWritesItsSource`, C, danger, JS, ESM, Raiser and SAN, 2026-11-22). Not covered: a later argument of the same call that writes the source (`f(g, setsG())`) is seen by the callee on every backend.

Writing `v.x = 0` in a plain parameter is `cannot mutate value-type parameter 'v': value parameters are read-only views; copy it locally first`. Measured 2026-10-30 with installed msc 73e18a165a: the example above prints `5`, `10 3`, `0 0` on C and with `--target=js`.

| Parameter | C output (measured on the same build) |
|------|----------|
| `v: Vec2` (16 B) | `double f(Vec2 v)`: value, registers |
| `v: BigData` (32 B) | `double f(const BigData* v)`: zero copy |
| `ref v: Vec2` | `void f(Vec2* v)`: the write reaches the caller |

#### Parameter Modifiers

| Modifier | Syntax | Purpose |
|---|---|---|
| *(default)* | `f(v: Struct)` | Read-only view; the compiler picks the ABI |
| `ref` | `f(ref v: Struct)` | In-out — the callee reads and writes the caller's value |
| `out` | `f(out v: Struct)` | Output parameter — callee fills the value |

There is no `readonly` parameter modifier: `function f(readonly v: Vec2)` is the parse error ``the `readonly` parameter modifier was removed: a scalar or struct parameter never writes back to the caller; write `Readonly<T>` for a read-only array, Vec or class handle``. A constructor parameter keeps it: `constructor(readonly x: int32)` declares a read-only field, and `p.x = 5` is `cannot assign to 'x' because it is a read-only property`. Measured 2026-11-01 on a candidate of this tree with `msc run` on C and `--target=js` for a function, a method and an arrow; the handoff pin `src/test/handoff/paramProperty.ms` adds a function expression and a static extension.

An `out` parameter must be written on every path before the routine returns (measured 2026-10-14 on a candidate of this tree, handoff `outParameterWrites`): the end of the body, every `return`, and a `try` that returns its error each give `'x' is not assigned on every path: it is an out parameter and must be written before …`, so `function f(out x: int32, c: boolean): void { if (c) { x = 1; } }` and an early `return` before the write are errors. A branch that leaves, a `throw` and a call `g(out x)` to another out parameter count as writes or exits; writing `x[i]` or `x.f` does not count. A `throw` leaves the parameter unwritten, and the caller's variable is not assigned across a `catch`. A local that reuses an out parameter's name in the same function is an error, because the check goes by name. An `out` argument assigns the caller's variable and is written only for an out parameter (`out a` to a plain or `ref` parameter is an error); passing the variable without `out` to an out parameter assigns it too. A body-less `extern` declaration is the trust boundary and is not checked. A class method takes `out` and `ref` parameters the same way (measured on C and JS, corpus `methodOutParameter`, a generic class instance included); a constructor parameter cannot be `out` or `ref` and says so. Not covered: an out parameter on an actor method or a function expression (the parameter name keeps its `out:` prefix and the body reads `Undefined variable 'x'`), and a read of an out parameter before its first write, which the checker's identifier read path does not yet treat as a read of an unassigned local.

A closure cannot capture a `ref` or `out` parameter (`'n' is a ref/out parameter and cannot be
captured by a closure`), as the reference refuses capturing a `var` parameter (lambdalifting.nim:208
`illegalCapture`): the closure could outlive the caller's variable. Before 2026-10-03 the capture
compiled on JS and failed in clang on C; copy the value into a local, or pass it as an argument.

A `ref` argument may not share its place with another argument of the same call in the two ways whose result
would depend on the backend (handoff `refExclusive`, C and JS, on tree `f025aa483e0`; the outputs quoted
below were measured 2026-11-30 on rtx on a candidate of main `11ec9fe2007`):

- an element of an array the call can reach another way and may resize: `g(xs, xs[0])` with
  `g(xs: int32[], ref e: int32)` pushing to `xs` is `cannot pass 'xs[…]' by 'ref' to 'g': it is an element of
  an array 'g' can reach another way and may resize or replace, which moves or frees the element — copy it into
  a local, call, then write it back`. A later argument that resizes the array is refused the same way. The
  callee counts as resizing when it sets `length` of the array, and as replacing when it assigns, by name, a
  module-level or captured value array (`Vec`, or a struct holding one): `v = [7, 8]` freed the payload under
  the `ref` on C (ASan heap-use-after-free, installed e3c1f01c8c6e) while JS wrote the live array. A shared
  `int32[]` replaced by name stays accepted and prints `7 8` on C, JS and ASan (corpus
  `refElementOfASharedArrayTheCalleeReplaces`). A `Borrow<T>` argument is refused the same way, including one a call
  returns (`g(pick(xs), xs)`): `cannot pass 'a[…]' as a Borrow to 'byBorrow': it is an element of an array 'byBorrow'
  can reach another way and may resize or replace, which moves or frees the element — pass a copy, or read it before
  the call`. Before the rule, measured 2026-12-14 on msc e39968c61fc8, C read the freed element
  (`-7046029258708816875` for `7`) while the Raiser and JS printed `7`; refused on all three since (handoff `refExclusive`);
- a `Vec` passed by value beside a `ref` into it: `vv(v, v)` with `vv(v: Vec<int32>, ref w: Vec<int32>)` is
  `cannot pass 'v' by value beside 'v', which 'vv' takes by 'ref': the array is read in place, … — copy it
  into a local before the call`. Before the rule C and the Raiser printed `301` and JS `409`.

Two `ref` arguments naming one place, and a struct by value beside a `ref` into it, compile and print one
result on C, JS and the Raiser (corpus `refParamAliasedByAnotherRef`, `refArgumentBesideItsStruct`); a later
argument that calls a function leaves the `ref` on the place itself (corpus `refArgumentBesideALaterCall`).
Not covered: a `Span` argument cut from an array the same call grows shows the live array on JS and the array
as it was at the call on C and the Raiser (`g(xs[0..1], xs)` reading the view after `xs[0] = 9` prints `9` on
JS and `1` on C), and a rule by call site refused six corpus programs that are one result today.

`move` is not a parameter modifier: it is written at the call site, `f(move v)` (see Move
Semantics). A `sink` parameter (`function f(sink v: T)`) takes ownership of the argument; see
Sink Parameters.

#### When to use what

| Construct | Value/Ref | Methods | Allocation | Use Case |
|-----------|-----------|---------|------------|----------|
| `interface` | Reference | Yes | Heap (DRC) | General data + behavior, TS compatibility |
| `struct` | Value | No | Stack | Hot paths, math types, small data, C interop |
| `class` | Reference | Yes | Heap (DRC) | OOP, inheritance, polymorphism |

**Choosing a representation**: the [authoring standard, §5](LANG-PREFERENCE.md#5-values-for-data-references-for-sharing)
explains when value semantics or shared identity fits an API. Struct behavior can be expressed
with extension methods (`this self: T`); the method syntax does not change its value semantics.

### Enums
```typescript
enum Color {
    Red,
    Green,
    Blue,
}

// With explicit values
enum Status {
    Active = 1,
    Inactive = 0,
}
```

An enum is stored in the narrowest integer that holds its member values: `uint8` when every value
is between 0 and 255, `uint16` up to 65535, `int32` when a value is negative or larger. The rule
reads the smallest and the largest value, not the declaration order. An `extern enum` (declared
`extern` or imported from a C header) keeps the C enum's type. Measured 2026-10-03 on C, JS and
the Raiser with corpus `enumStorageWidth`: for `enum Kind { Empty, Pet }`,
`enum Wide { Low = 0, High = 300 }`, `enum Signed { Below = -1, Zero = 0 }`,
`enum Big { Small = 1, Large = 70000 }` and the structs `{ kind: Kind; version: uint8 }`,
`{ a: uint8; w: Wide; b: uint8; k: Kind }` and `{ s: Signed; k: Kind; w: Wide; v: uint8 }`,
`sizeof` prints `1 2 4 4 2 6 12`. A struct field keeps that width in the account bytes a Solana
program reads (`Pet { species: Species; level: uint8; hearts: uint16 }` is 4 bytes).

An integer converted into an enum with `as` must lie between the enum's smallest and largest member
value; a value in a gap between members passes. A constant outside is a compile error
(`300 as Kind` → `cannot convert 300 to Kind`); a run-time value outside stops the program
(`value 300 not in range 0 .. 2`, exit 1). `--danger` drops the run-time check. Measured 2026-10-04
on C and JS with corpus `enumConversionRangeCheck` (a three-member enum, a value in a gap) and
`enumConversionRangeCheckWide` (an `int64` into a two-byte enum); the Raiser converts without the
check and prints the value past the enum.

### BitSet&lt;E&gt;

A set of enum members whose bit position is the member's **ordinal**. The representation
follows the member count: `uint8` up to 8 members, `uint16` up to 16, `uint32` up to 32, `uint64`
up to 64, and a byte array `uint8[⌈n/8⌉]` above that, up to 65536 members (`sizeof` is 1, 2, 8 and
13 for 6, 15, 40 and 100 members). `Flag.A | Flag.B` infers `BitSet<Flag>` instead of widening to
`int32`, so the enum identity survives and two different enums can never be mixed.

```typescript
enum Flag { Mutable, Used, Consumed, Cursor }   // ordinal values

const base: BitSet<Flag> = Flag.Used | Flag.Cursor;
const g = base.incl(Flag.Mutable).excl(Flag.Used);
if (g.has(Flag.Cursor)) { /* ... */ }

const none = 0 as BitSet<Flag>;                  // the empty set; there is no literal
const one = none.incl(Flag.Used);                // a one-member set
const rest = base.difference(g);                 // no operator for the difference
if (rest.isSubsetOf(base) && !rest.isEmpty()) { /* ... */ }

for (const m of base) { console.log(m.toString()); }   // Used, Cursor: ordinal order
console.log(base.toString());                          // {Used, Cursor}

flags & TypeFlag.HasAsgn        // now a type error when `flags` is BitSet<NodeFlag>
```

`BitSet<E>` is a value type, so it has **no mutating methods**: every operation returns a new set,
and adding in place is `s |= Flag.Used`, the same as `s = s | Flag.Used`. Only enums with
ordinal values participate — an enum with hand-assigned values (`A = 1, B = 2`) is already a flag
encoding and keeps its numeric meaning.

| Member | Result | Notes |
| :--- | :--- | :--- |
| `has(m)` | `boolean` | |
| `incl(m)`, `excl(m)` | `BitSet<E>` | |
| `isEmpty()` | `boolean` | |
| `union(o)`, `intersection(o)`, `symmetricDifference(o)` | `BitSet<E>` | also `\|`, `&`, `^`; a bare member joins from either side (`Flag.Used \| s`) |
| `difference(o)` | `BitSet<E>` | no operator: `s & ~o` and `~s` are type errors |
| `isSubsetOf(o)`, `isSupersetOf(o)`, `isDisjointFrom(o)` | `boolean` | `<=` and `<` are rejected |
| `size()` | `int32` | |
| `==`, `!=` | `boolean` | two sets over the same enum; `s == Flag.Used` is rejected |
| `toItems()` | `E[]` | members in ordinal order; what `for..of` calls; allocates |
| `toString()` | `string` | `{Used, Cursor}`, `{}` when empty; allocates |
| `hash()` | `int64` | C only; what makes `HashMap<BitSet<E>, V>` work |

Measured 2026-09-15 on the installed `v0.2.54`, identical on C and JS unless a row says otherwise.
Two spellings look right and are not:

- `Flag.Used as BitSet<Flag>` compiles and reads the **ordinal as the mask**: ordinal 1 becomes the
  set `{Mutable}`. A one-member set is `(0 as BitSet<Flag>).incl(Flag.Used)`;
  `const s: BitSet<Flag> = Flag.Used` is a type error.
- An integer mask crosses with one cast each way: `(mask as uint8) as BitSet<Flag>` at the band's
  width, and `s as uint32` back.

Implicit text conversion reads `toString()`: `` `${s}` ``, `"x " + s`, `String(s)` and `console.log(s)` print
`{Used, Cursor}` on C, `--danger`, JS and ESM, `{}` for the empty set and `{A, I}` for a set over nine
members (corpus `bitSetTextsAsItsMembers`, measured 2026-10-30 on a candidate of this slice). Before it
these printed `<BitSet>` on C and the representation word on JS (`3` for bits 0 and 1). The Raiser VM prints
the members as ordinals (`{0, 1}`, card `2026-09-25-raiser-enum-to-string-prints-the-number`). Not measured:
a set over more than 64 members.

Why it is shaped this way — the cross-language survey, the one TypeScript idiom it costs
(`(flags & F.X) != 0` becomes `.has()`), the width rules, and the deliberately deferred
set literal `{A, B}` — is recorded in
[the historical BitSet design record](#bitsete--typed-ordinal-set-design-record-2026-09-07).

### Type Aliases

Simple type aliases and generic type aliases (Tier 3).

```ms
type ID = number;
type StringOrNumber = string | number;
type Callback = (data: string) => void;

// Generic type aliases — type parameters substituted at each use site
type Box<T> = { value: T };
type Pair<A, B> = { first: A, second: B };

const b: Box<number> = { value: 42 };         // Box<number> = { value: number }
const p: Pair<string, number> = { first: "hi", second: 1 };

// Field type mismatch is caught:
// const bad: Box<number> = { value: "wrong" };  // error: string not assignable to number
```

### Import / Export
```typescript
// Named imports
import { Token, formatToken } from "./lexer/token";

// Default import
import Parser from "./parser";

// Namespace import
import * as utils from "./utils";

// Named exports
export function helper(): void { }
export interface Config { debug: boolean; }
export struct Vec2 { x: float64; y: float64; }
export type ID = number;

// Default export
export default class App { }

// Re-exports
export { Token } from "./lexer/token";
export * from "./utils";
```

**JS bundle exports.** `msc build --target=js entry.ms` gives the bundle the entry module's export
list as its ES exports, under the source names: a function, a `const`/`let`, a non-generic class,
`export default`, an enum, and a re-export (`export { x } from`, `export * from`) of one of those, bound
to the same value. An enum is exported as the object TS gives it, each member and its name under its
value: `export enum Mode { On, Off = 5 }` lets a host read `Mode.Off === 5` and `Mode[5] === "Off"`, and
`--split` exports the same object from the declaring module. Inside the program an enum stays a set of
constants. Each other exported name is exactly one runtime value: exporting an overload set or a generic
function or class, directly or through a re-export, is a compile error at the `export`. Extension
functions stay out of the bundle's exports because their export is module visibility. Exports of other
modules stay internal. Measured 2026-10-20 with node 24.1 by `src/test/guard/jsBundleEntryExports.ms`
(an enum declared at the entry with a negative and a repeated value, one re-exported from another
module, and both through `--split`).

**Dynamic `import()`.** `await import("./x")` gives the namespace of `./x`, typed
`Promise<typeof import("./x")>`. A module that only `import()` reaches runs its body at the first
import, in a later task and never inside the call. Imports issued while it evaluates share that one
evaluation. A body that throws, or whose top-level await rejects, rejects that import and every later
one with the same error. With a top-level await, the import settles once the body and every module it
imports have settled. The specifier must be a string literal; `--app=lib` and targets without an event
loop refuse `import()` (`src/test/handoff/dynamicImport.ms`). Pinned by the corpus programs
`dynamicImport*` on c, orc, js, esm and raiser.

When a module body starts another `import()`, the place of that second body relative to the outer
importer's continuation is host-defined under `--split`: native ES modules load it after the
continuation, while C and the bundle evaluate it before the continuation. Measured
2026-10-17 with node 24.1 on `main` → `import("./a")`, where `a`'s body calls `import("./b")`:

| lane | stdout |
|---|---|
| C | `start` `a body` `b body` `main got 1` `a got 2` |
| JS bundle | `start` `a body` `b body` `main got 1` `a got 2` |
| `--split` (5 of 5 runs) | `start` `a body` `main got 1` `b body` `a got 2` |

The Raiser ends this program as an unsettled await, exit 13 after printing `a body` (measured 2026-10-26; inbox card
`2026-10-16-raiser-import-awaited-inside-a-module-body-deadlocks`).

### Converter Declarations

Compile-time source since 2026-07-31 (main `9ce47eb`); runtime source since 2026-09-20 (`wt/inbox-directive`).

Third routine kind besides `function` and `macro`: a routine the COMPILER calls where a value of its
source type meets its target type. It is looked up by the PAIR of types, never by its name.

```typescript
// function  — invoked explicitly by code
// macro     — runs at compile time, invoked explicitly by code (AST -> AST)
// converter — invoked BY THE COMPILER at a type boundary
export converter element(node: Node): VNode { /* macro-engine body: source is Node */ }
export converter jsonToInt32(v: JsonValue): int32 { return v.asInt32(); }   // runtime body
```

The source type picks the body's domain: `Node` makes the body a macro that runs at compile time and
expands in place (JSX, `docs/LANG-JSX.md`); any other source makes it an ordinary function that runs at
run time, and the compiler inserts a call to it. Both are callable by name like any routine.

Rules for a runtime-source converter (each is pinned in `src/test/c/converter.ms`; the quoted text is
the diagnostic):

1. **Shape**: module level, exactly one parameter, no default value, not generic, an explicit return
   type — "converter 'f' is only allowed at module level", "must take exactly one parameter",
   "parameter cannot have a default value", "cannot be generic", "requires an explicit return type".
2. **Ownership**: declared in the module that declares its source type or its target type —
   `converter numToBool(n: float64): boolean` is "converter 'numToBool' must be declared in the module
   that declares 'float64' or 'boolean'", so no import can change how two builtins, or another
   module's type, convert. A `Ref` alias, `T | null` and `Maybe` are looked through to the named type.
3. **Scope**: in scope like any symbol — declared here, imported by name, re-exported through a hub, or
   from the prelude (the JSON converters). A converter that is not in scope never applies.
4. **Lookup by type identity**: the source must be exactly the value's type (an alias is looked through,
   a subtype is not); two types named `Meters` in two modules do not share a converter. Two in-scope
   converters for one pair are an error at the use: "'a' and 'b' both convert 'Box' to 'int32' — the
   compiler never chooses; call one explicitly".
5. **Where it applies**: a typed slot (declaration, assignment, field, return), an argument of a call
   with one signature, `as U` when `as` has no conversion of its own (numeric ↔ numeric and distinct ↔
   its base stay casts), and an operand whose other side has a static type the operand does not have
   (arithmetic, comparison, equality, the right side of `op=`, `+` with a string). Not at: a condition,
   a receiver (`b.length` is still "no member"), an assignment or `++` target, a formal with open
   generic parameters, or overload scoring (an overloaded call needs a candidate that takes the value).
   For `+` with a string a type that declares `valueOf` reads `valueOf` first, as JavaScript does. A template interpolation reads `toString` first.
6. **One step**: the converter's return type must be the target, or the target is `T | null` of it;
   `float64 → Seconds` and `Seconds → Minutes` do not make `float64 → Minutes`.
7. **No self-application**: inside its own body the converter does not apply ("'boxToText' does not
   apply inside its own body — write the conversion explicitly"), and neither does it in any routine its
   body reaches through resolved calls ("'boxToInt' is applied implicitly in 'half', which 'boxToInt'
   reaches through its calls — the conversion would recurse"). The reference compiler builds that
   program and it dies at run time; measured here before the rule: C built and exited silently, JS
   overflowed the stack.

Measured on every corpus lane (C, ORC, danger, JS, ESM, identical output):

| program | shows | stdout |
|---|---|---|
| `784-runtimeConverter` | slot, argument, return, `as U`, nullable slot, generic formal and condition keep the value | `slot 41\|arg 42\|ret 43\|as box#44\|maybe 1.5\|generic 45\|cond yes` |
| `785-runtimeConverterOperand` | operands, `+=`, comparison, equality, concat; a converter to `boolean` does not touch a condition | `add 45\|radd 46\|mul 88\|acc 44\|gt true\|eq true\|text n=box#44\|cond yes` |
| `786-jsonConverter` | parsed JSON through the prelude converters | `slot Ann 41 true 1.5\|arg 41\|as 41\|op 42 hi Ann true 3` |
| `787-cborConverter` | CBOR converters imported by name | `slot Ann 41\|arg 41\|as 41\|op 42 hi Ann true` |

Before these converters `j.age + 1` on a parsed JSON value was "operator '+' cannot be applied",
`"hi " + j.name` printed `hi <object>` on C, and `j.age > 40` compiled without reading the number.

Not verified: a converter whose source or target is a generic instance; `build.ms` `globalImports` as
the scope of a runtime converter; the cost of rule 7 on a program with many converters (on
`src/index.ms`, which declares none, an interleaved A/B was below the noise of a loaded machine).

Known gap: `T | null` of a value type is cached by type name, so a converter to `a.ms`'s `Seconds` does
not reach a `Seconds | null` slot once `b.ms`'s own `Seconds | null` was built first
(`~/metascript/.inbox/compiler/2026-09-20-maybe-cache-keyed-by-type-name-mixes-modules.md`).

Design note (2026-09-20). The reference compiler has the same routine kind and the same insertion
points; three places are deliberately narrower here. It lets any module declare any pair (`if 5:`
starts compiling project-wide once `converter toBool(x: int): bool` is imported) — rule 2 closes that.
It takes the first of two converters for one pair silently — rule 4 refuses. It applies converters
inside overload scoring and to both operands (`j + j` gives `0`) — rule 5 applies them only where the
target is already settled and to the operand whose other side is typed. A converter is found by its
pair of types, never by a method's name: `const n: int32 = w` with only `asInt32(this w: W)` declared is
"Type 'W' is not assignable to type 'int32' — … (convert explicitly or declare a converter to 'int32')".

First user: JSX boundary lowering — see `docs/LANG-JSX.md` "Boundary Lowering via Converter".

## Statements

### Control Flow
```typescript
// If/else
if (condition) { ... }
if (condition) { ... } else { ... }
if (a) { ... } else if (b) { ... } else { ... }

// While
while (condition) { ... }

// For (C-style)
for (let i = 0; i < n; i++) { ... }

// For-of
for (const item of items) { ... }
for (const [key, value] of map) { ... }

// Switch
switch (expr) {
    case value1: ...; break;
    case value2: ...; break;
    default: ...;
}

// Return
return;
return expr;

// Break / Continue
break;
continue;

// Throw
throw new Error("message");
```

### Try/Catch/Finally
```typescript
try {
    riskyOperation();
} catch (e) {
    handleError(e);
} finally {
    cleanup();
}
```

A call that raises leaves the target of its assignment unchanged: after `x = mk(-1)` raises inside a
`try`, the handler and the code after it see the old `x`, whatever `x` holds (a number, a struct, a
struct with a string field) and wherever it lives (a local, a field, an array element, a global set
from a function the raise leaves). Measured 2026-10-05 on C (drc, orc, danger), `--target=js` and
`--target=raiser` with corpus `raiseKeepsAssignedValue`; before, C stored the callee's zeroed result.

A failed run-time check (an index out of bounds, a wrong class in `as`, an integer division by zero,
a value outside an enum or integer range, a union member that is not the one held, a change of an
array's length while a `for..of` or `find`, `findIndex`, `findLast` or `findLastIndex` walks it) is not an
exception: it stops the program with `Error: <message>` on stderr and exit 1, inside a `try` too,
and no `catch` sees it. On a JS host without `process.exit` the failure is an error that every
emitted `catch` throws again (read from the emitted code, not run in a browser). Measured 2026-10-06 with C, `--target=js` and `--target=esm` (corpus
`failedConversionInTryStops`, `failedIndexInTryStops`); before, JS caught both. The Raiser stops too
but reports `raiser runtime error: …`, and does not yet check an enum range or a union member.

### Iterators and Generators

`Iterator<T>` is the TS protocol: `next()` and an optional `return()`. A generator returns one, and a
`for..of` that leaves early (`break`, `return`, `throw`) calls `return()`, so the generator's `finally`
runs before the code after the loop:

```typescript
function* numbers(): Iterator<int32> {
    try {
        for (let i: int32 = 0; i < 10; i++) yield i;
    } finally {
        console.log("closed");
    }
}
for (const x of numbers()) {
    if (x == 2) break;   // prints 0, 1, then "closed"
    console.log(x);
}
```

The TS iterator helpers are std methods on every `Iterator<T>`, lazy and single pass: `map filter take
drop flatMap reduce toArray forEach some every find`, with the statics `Iterator.concat` and
`Iterator.zip` (`shortest`, `longest` with a padding value per iterator, `strict`). Arrays have lazy
`values()`, `keys()` and `entries()`, and `every` and `reduce`. Beyond TS, std adds `chunks`, `windows`,
`cycle`, `stepBy`, `scan`, `peekable`, `sum`, `min`, `max` and `Iterator.range(start, end, step)`.
A bad argument throws at the call, closes the receiver and names the error as TS does (`take(-1)` is a
`RangeError` "-1 must be positive", `reduce` of an empty source without an initial value a `TypeError`).

```typescript
const xs: int32[] = [3, 1, 4, 1, 5, 9, 2, 6];
const total = xs.values()
    .map((v: int32, i: number): int32 => v * 2)
    .filter((v: int32, i: number): boolean => v > 2)
    .take(4)
    .reduce((a: int32, v: int32, i: number): int32 => a + v, 0);   // 42
for (const [a, b] of Iterator.zip([xs.values(), numbers()])) { ... }   // breaking closes both
```

A chain consumed where it is written, as the iterable of a `for..of` or as the receiver of a consumer
(`reduce`, `toArray`, `some`, ...) in a declaration, assignment, `return` or expression statement,
compiles to one loop with no iterator object, also across modules and from `Iterator.range` or another
static (`function f(this typeof X, …)`) that returns a generator; `Iterator.zip` and `Iterator.concat` take
an array of iterators and run through their iterator objects. So does a chain named by a `const`
and read once at such a site, after its declaration and not inside a loop or function the declaration
is outside of: its arguments and checks (`take(-1)` throws `RangeError`) still run at the declaration,
its body where it is read. A chain read twice, read in such a loop, held by a `let`, exported, returned,
or passed to a call that is not one of these sites runs through its iterator objects. Both give the same output; the difference is speed. A generator keeps the iterator path when its body uses `yield*`, reads a `yield` as a value,
yields inside a `try` with a `catch` or inside a `finally`, calls itself, declares a function, or
writes module state of another module.

Measured 2026-10-25 on C (drc, orc, danger), `--target=js` and `--target=esm`; the ES2025 part prints
what Node 24.1 prints (corpus `forOfClosesIteratorOnEarlyExit`, `iteratorHelpersMatchNode`,
`arrayIterationHelpers`, `generatorInlinedInPlace`, `iteratorChainInlinedInPlace`,
`iteratorConsumerInlinedInPlace`, `iteratorStoredChainInlinedInPlace`; lang `iteratorHelpers`,
`iteratorStatics`); the static part measured 2026-10-27, where a `for..of` over `Iterator.range(0, 10)` with
a `break` leaves no `range` call in the emitted C and prints the same on C and JS. A helper closed with
`return()` before its first `next()` closes its source once and never pulls it, as in TS (lang
`iteratorHelpers`, measured 2026-10-30 on C, danger and `--target=js`). Not yet: `Iterator.from` and
closing on a labelled `continue` of an outer loop. On the Raiser the helpers run until one closes
its source, which stops the program with `Unknown host function: Maybe_fn_…` (an open Raiser bug).

## Type System

### Type Annotations
```typescript
const x: number = 42;
function f(a: string, b: number): boolean { ... }
const arr: number[] = [1, 2, 3];
const tuple: [string, number] = ["hello", 42];
const map: Map<string, number> = new Map();
const set: Set<number> = new Set();
```

### Generics
```typescript
function identity<T>(x: T): T { return x; }
class Container<T> { value: T; }
interface Comparable<T> { compareTo(other: T): number; }

// Constraints
function longest<T extends { length: number }>(a: T, b: T): T { ... }

// Default type parameters
type Result<T, E = Error> = { ok: true; value: T } | { ok: false; error: E };
```
**Default type parameters** (measured 2026-10-25 on C and `--target=js`, corpus `genericTypeParamDefault`, handoff `typeParamDefault`): a type argument left out takes its default on a type alias, interface, class and function, and a default may name a parameter before it. `type Pair<T, E = string>` makes `Pair<int32>` a `{ a: int32; b: string }`; `interface Holder<T = int32>` and `class Box<T = int32>` make a bare `Holder` and `Box` mean `Holder<int32>` and `Box<int32>`; `function make<T = int32>(): T[]` called as `make()` returns `int32[]`; with `<T, U = T[]>` the default of `U` follows the `T` given. A type parameter that inference leaves unbound takes its default before the call fails, and an explicit argument overrides it (`Box<string>`). A default naming a later or its own parameter, a required parameter after an optional one, a default that breaks its constraint, and a count of type arguments outside the fewest and the most are errors. A class has no inference from constructor arguments, so `new Box("s")` with no destination type takes the default `int32` and then refuses the argument; write `new Box<string>("s")`. Not measured: a default on a method's own type parameter, a default read across modules, and the Raiser backend.
**Declaration identity across module checks.** Re-reading a generic declaration must not turn
it into a different type. This matters when a generic class method calls another module's
generic method: `Shelf<Item>.put` can call `Map<string, Item>.set` without a spurious
“got `Map<string, Item>`, expected `Map<string, Item>`” error.
The checker uses the existing source-declaration identity convention (`sameNominal` in
`src/checker/compat.ms`); equal names in different modules remain different declarations.

Measured 2026-09-30 with the identity-fix candidate: `msc-idfix run smoke.ms` on C and
`--target=js` both printed `H-identity 1` after constructing a cross-module `Shelf<Item>`,
inserting one item and reading its map size. Pins `bug163`, `bug565`, `bug580` and `bug572`
cover the nullable-set variant, same-name module boundaries and invariant type arguments.
Full corpus and downstream deployment were not revalidated by this measurement.

**A class extending a generic class instance.** `class Sub extends Base<int32>` and
`class Pair<U> extends Base<U>` inherit the instance: a `Sub` passes where a `Base<int32>` is
expected, reaches `get()` and `u` with `U = int32`, and `super(u)` runs `Base<int32>`'s
constructor, one or two levels down. A generic class may extend a plain one the same way.

```typescript
class Base<U> { u: U; constructor(u: U) { this.u = u; } get(): U { return this.u; } }
class Sub extends Base<int32> { constructor(u: int32) { super(u + 1); } }
function read(b: Base<int32>): int32 { return b.get(); }
read(new Sub(2));                                   // 3

class Bad extends Base<int32> { get(): int32 { return 2; } }
// error: Method 'Bad.get' overrides 'Base.get'; a method of a generic class cannot override or be overridden
```

An override pair where either class is generic is refused at the declaration: a call through a
`Base<int32>` would need a dispatcher for each instance of `get`, which neither backend builds.
A plain override among the non-generic classes below the instance dispatches as usual. Measured
2026-10-05 on C and `--target=js` with corpus `classExtendsGenericInstance` (same output on
both, and with `Base` imported from another module); the Raiser runs it too since the same day.
Not measured: JS multi-file output, where each module is its own file.


A generic parameter is always a type. A value parameter (a "const generic") is refused by the parser:

```typescript
class Matrix<const ROWS: int32, const COLS: int32> { }
// error: const generic parameter 'ROWS' is not supported: a generic parameter is a type, pass the value as an argument
```

Pass the value as a constructor or function argument instead.

**Inferring one type parameter from several arguments.** The first argument binds `T`; every
argument that binds the same `T` is a candidate. The binding starts as the first candidate and
moves to a later one only when that one is strictly wider (the current binding fits it, not the
reverse); every candidate must then fit the chosen type, and the one that does not is reported.
Argument order never changes the result.

```typescript
class Animal { name: string = ""; }
class Dog extends Animal { breed: string = ""; }
function pair<T>(a: T, b: T): T { return a; }

pair("s", "t");              // T = string
pair(animal, dog);           // T = Animal — Dog fits an Animal binding
pair(dog, animal);           // T = Animal — Animal is strictly wider than Dog
pair3(dog, cat, animal);     // T = Animal, in any argument order
pair(1, 2.5);                // T = float64 — int32 fits float64, not the reverse

pair("s", 3);                // error: arg 1 got int32, expected string — 'T' was bound by argument 0
pair(dog, cat);              // error: siblings, no candidate covers both (TypeScript rejects this too)
pair(anInt32, anInt64);      // error in either order: integer widths never widen into each other
```

One of these differs from TypeScript, deliberately: TypeScript has a single `number`, so
`pair(anInt32, anInt64)` is fine there. MetaScript keeps `int32`, `int64` and `float64` distinct
(see "Numeric Types"); only `int32` → `float64` counts as wider. Say which width you mean:
`pair<int64>(anInt32, anInt64)`.

**Explicit type arguments.** `f<A, B>(...)` must name exactly as many type arguments as the
declaration has parameters — on functions, static methods, templates and `new` alike. Too few,
too many, or any on a non-generic function are all rejected:

```typescript
function f2<A, B>(a: A, b: B): A { return a; }
f2<string>("s", 1);          // error: Wrong number of type arguments to 'f2': expected 2, got 1
f2<string, int32>("s", 1);   // ok
```

A written type argument *is* the binding: every argument must fit it and it is never widened.
`pair<Dog>(animal, dog)` fails at argument 0 even though `pair(animal, dog)` would infer
`Animal`. Templates follow the same rule (`id2<string>(3, 4)` reports argument 0), and a generic
rest parameter checks each trailing argument against its element type (`f<T>(a: T, ...r: T[])`
called `f("a", 3)` reports `arg 1: got int32, expected string`). A default in a function's
parameter list (`<T, E = string>`) is parsed but not applied yet: pass every type argument, or
pass none and let them infer.

An explicit type argument settles `T` before the arguments are looked at: `pair<Animal>(dog, dog2)`
instantiates the `Animal` version even though both arguments are `Dog`, `pair<Dog>(dog, animal)` is
an error, and an explicit binding is never widened.

### Union & Intersection Types
```typescript
type StringOrNumber = string | number;
type Shape = Circle & Drawable;

// Discriminated union with shared boolean-literal field — narrows via `if (r.ok)`.
// See "Discriminated Union Types" below for full coverage of all DU forms.
type R<T, E> =
    | { ok: true;  value: T }
    | { ok: false; error: E };

// Intersection types — combine multiple types
type Extended = IUser & { role: string };

// Struct intersection — compose value types from data-only interfaces
struct SuperUser = IUser & { role: string; };
```

A union is one type whatever order its members are written in, as in TypeScript: `int32 | string`
and `string | int32` are the same type in every module, nullable, inside an array and through a generic
parameter once it is known, and a value moves between them with no conversion. The members are kept in
one canonical order where the union is built; error messages show that order, `null` last
(`int32 | string | null`). A declared discriminated union keeps its declared variant order. A value
narrowed to one member fits any union that holds that member. Measured 2026-10-06 on C, JS and the
Raiser (corpus `unionMemberOrderIdentity`, `narrowedUnionIntoAnotherOrder`); before, the other order
was refused.

#### `as` between a union and its members

`x as T` converts; it never reads one representation as another.

```ms
type Align = "auto" | "center" | "stretch";
type Wire = number | string | null;

const w = a as Wire;            // a: Align | null — the same conversion as `const w: Wire = a`
const a2 = w as Align | null;   // tag test (holds a string?), then membership; null passes
const s = w as string;          // tag test
const b = text as Align;        // text: string — membership test

class Row { value: int32; }
const r = slot as Row | null;   // slot: number | Row | null — a Row converts, null stays null
```

- Widening into a union or a nullable union is the assignment's conversion; a string-literal
  union takes the union's `string` slot, so `const w: Wire = a` compiles too.
- Narrowing to a member tests the tag, and narrowing a string into a string-literal union tests
  membership. A failed test exits 1 with the same line on C and JS:
  `Error: member 'string' is not accessible for type 'number | string' using 'number'`, or
  `Error: invalid union conversion: "middle" is not Align`.
- A class target, `Row` or `Row | null`, from a bare union (`number | Row`) or a nullable one
  (`number | Row | null`), converts by the class of the object the union holds, in whichever
  member it sits, as any object conversion does: a `Child` reached through a `Base`-typed value
  converts out of `Base | Child` to `Child`, and a held `Child` converts to `Base`. A member that
  holds no object stops with `Error: member 'Row' is not accessible for type 'number | Row' using
  'number'`, an object of another class with `Error: invalid object conversion: Base is not Child`.
- JS tests what the value itself names: `instanceof` the class for a class target, `typeof` for
  a primitive member, `Array.isArray` for the only array member, and a non-array object of none
  of the union's classes for the only struct or interface member, with the C message. A union
  with two members of one runtime kind (`P | Q`, `int32 | float64`, two array members) cannot be
  told apart by its value, so JS stores `{ $tag, $v }` for it, as C stores `_tag` and the
  variant, and every checked read tests the tag with the same message. `number | string`,
  `Row | null`, `Base | Child` and the discriminated unions stay raw values. A function declared
  with `extern` that returns such a union is an error on JS, because the host value has no tag.
- `--danger` drops the membership test and the tag test, of a bare and of a nullable union
  (`Wire as Align | null`, `number | Row | null as Row | null`) alike, as it drops bound checks.

Measured on tree `2d72bcc3` plus this change: corpus `649`–`654` on C drc/orc/danger, JS and ESM,
`src/test/js/asConversion.ms`. The nullable tag test under `--danger`: corpus `674`, and `mk(0) as Align | null`
on tree `60b63319` prints the error in debug and `--release` and passes under `--danger`. Not covered: the Raiser VM tests no conversion, and JS tests the tag only for a
string, number or boolean member.

Class members, measured on tree `af10d638` plus the class-member change (`number | Row | null`,
`number | Row`, `Row | Other | null`, `Base | Child | null`): the held value and null convert to
the same result on C drc/orc, JS and Raiser (corpus `656`; Raiser cannot run
`Base | Child`, it does not evaluate `super`). A wrong member stops with the message above on C
drc/orc/release and throws an Error with the same text on JS (corpus `657`, `658`, guard
`asClassMemberChecked`). Under `--danger` neither the nullable nor the bare union stops (exit 139 on
`number | Row | null` as `Row | null` and on `number | Row` as `Row`, measured on this branch). Before the change `a as Row | null` from a union did not
compile on C, and JS passed every class member. Not covered: the Raiser VM accepts the wrong
member at the `as` and fails at the next field read (`expected an object, got value kind Float`).

Conversion by the object's class, measured on tree `719e18ad` plus the change: `Base | Child` holding
a `Child` reached through a `Base` converts to `Child` (`7`), a held `Child` converts to `Base`
(`2`), `u instanceof Child` then `u.k` reads `7`, `Row | Named` holding a `Row` in the `Named` slot
converts to `Row` (`3`), on C drc/orc/release/danger and JS alike (guard `asClassMemberChecked`).
`Base | Child | null` holding a `Base` stops with `invalid object conversion: Base is not Child` on
C drc/orc/release and on JS, and prints `0` under `--danger`; `Box<int32> | Box<string>` holding the
string box stops on both, C naming the target `Box_…__int32` and JS `Box<int32>`. Before the change
C stopped on each of those four valid conversions, and JS passed a related class member untested.
Not covered: an object of another class in an interface member stops on C with `invalid object
conversion: Named is not Row` and on JS with the `member … using 'object'` text; a tuple or
function member was not probed.

Members the JS value names, measured on the same tree: `int32 | string` as `int32`, `Row | int32[]`
as `int32[]`, `Row | Named` as `Named` and `Point | string` as `Point` convert the held member and
stop on the other with `member … is not accessible` on C and JS (guard `asMemberValueChecked`);
before, JS let the wrong member through (`undefined` fields, a string truncated to `0` as an int32).
`P | Q` as `P` holding a `Q`, and `int32 | float64` as `int32` holding `1.5`, stop on C and JS with
`member 'P' is not accessible for type 'P | Q' using 'Q'` and `member 'int32' is not accessible for
type 'int32 | float64' using 'float64'` (guard `asMemberValueChecked` on C and JS, tree `2e22d0152`);
before, JS passed the wrong member (`undefined` for the `P` field, `1` for the `1.5`). The held
members convert to the same output on C, JS, ESM and Raiser (corpus `649`, the `5/6/8 5/6 7/1.5`
tokens: an injection by return, by literal and by `push`, an `as` and a field read after it).
The Raiser stores the same wrapper: `b3` and `c5` stop with the C message (`raiser runtime error: unhandled
exception: member 'P' is not accessible …`) and `e1` prints the held members, `asMemberValueChecked` passes under
`msc run --target=raiser` (by hand; the guard runner has no Raiser lane) and corpus `506`, `509`, `510`, `513`, `252`, `711`
and `649` pass on every lane. The macro bridge unwraps `{ $tag, $v }` by that reserved field pair in `valueToNode`.
`704` and `762` fail to build on every lane with or without this change (known red, `src/test/known-red.json`). A union inside a struct field read through `.field`, a flow-narrowed member read
through a `Maybe` carrier and a tagged union passed as an `unknown` argument of a host function
were probed only on the shapes above.

### Discriminated Union Types

MetaScript supports two flavors of discriminated unions, both lowered to a tagged C union (`_tag` + variant payloads):

1. **`match`-type DU** — explicit `match (disc: T) { Key => {...}, ... }` syntax. Discriminator can be an enum OR a boolean.
2. **TS-style DU** — structural `{ disc: "x", ... } | { disc: "y", ... }` with a shared literal-typed discriminator field (string or boolean). Mirrors TypeScript's discriminated union pattern.

Both forms support narrowing in `if` branches via discriminator equality, so the compiler can prove which variant fields are accessible in each branch.

#### `match`-type with enum discriminator

```typescript
enum NodeKind { NumLit, StrLit, BinExpr }

type NodeData = match (kind: NodeKind) {
    NodeKind.NumLit  => { value: number },
    NodeKind.StrLit  => { value: string },
    NodeKind.BinExpr => { op: string, left: Node, right: Node },
};
```

The discriminant field (here `kind`) is the enum value. Each arm maps one enum member to a set of variant-specific fields.

#### `match`-type with boolean discriminator

For two-state values (success/failure, present/absent), boolean is the natural discriminator. The keys are `true` and `false` literals:

```typescript
type Result<T, E> = match (ok: boolean) {
    true  => { value: T },
    false => { error: E },
};
```

This is exactly how the built-in `Result<T, E>` is defined internally — a boolean-discriminated tagged union, with `r.value` only reachable when `r.ok` is true and `r.error` only reachable in the false branch.

#### Construction

Provide the discriminant field plus the fields for that variant:

```typescript
function makeNum(n: number): NodeData {
    return { kind: NodeKind.NumLit, value: n };
}

function makeBin(op: string, l: Node, r: Node): NodeData {
    return { kind: NodeKind.BinExpr, op: op, left: l, right: r };
}

// Error: "value" belongs to NumLit/StrLit variants, not BinExpr
// return { kind: NodeKind.BinExpr, value: 42 };  // ← compile error

// Error: discriminant field is required
// return { op: "+", left: l, right: r };          // ← compile error
```

#### Field Access

The discriminant field is always accessible and returns the enum type. Variant-specific fields are accessible directly — if a field name is unique across variants, no cast is needed:

```typescript
function getKind(d: NodeData): NodeKind {
    return d.kind;   // discriminant — always available
}

function getOp(d: NodeData): string {
    return d.op;     // "op" only exists in BinExpr — resolves unambiguously
}
```

Fields that appear in multiple variants with the same type also resolve without ambiguity:

```typescript
enum Kind { A, B }
type Data = match (kind: Kind) {
    Kind.A => { value: number },
    Kind.B => { value: number },
};

function getValue(d: Data): number {
    return d.value;  // same type in both variants — OK
}
```

#### TS-style with literal discriminator

A structural union of object types whose variants share a discriminator field with a literal type. The compiler infers which variants belong to the union by spotting the shared discriminant.

```typescript
// String-literal discriminator
interface Circle { kind: "circle"; radius: number; }
interface Square { kind: "square"; side: number; }
type Shape = Circle | Square;

function area(s: Shape): number {
    if (s.kind === "circle") return s.radius * s.radius * 3;
    return s.side * s.side;
}

// Boolean-literal discriminator
interface Ok<T>  { ok: true;  value: T;     }
interface Err<E> { ok: false; error: E;     }
type R<T, E> = Ok<T> | Err<E>;
```

In each branch the compiler narrows the union to a single variant, so accessing variant-specific fields (`s.radius`, `r.value`) is type-safe.

#### C Backend

All three forms lower to a wrapper struct with a numeric `_tag` plus an anonymous union with one slot per variant. A slot holds its variant in the variant's own representation. An arm of `type X = match` is an anonymous object type, a reference like a TS-style variant written as `{ ... }` or as an interface, so its slot holds the pointer (`msAnon_<hash>* v0;`, `Circle* v0;`) and a copy of the union shares the arm with the original. Declared as `struct X = match`, each arm is a value: its slot holds the payload inline and a copy is independent. Measured 2026-10-22 with installed `msc` 682604d01 on C and `--target=js`, an enum and a boolean discriminator each: copying the union, narrowing the copy and writing `2.5` into its arm leaves the original reading `2.5` for `type` and `1.5` for `struct`, and the emitted slots are `msAnon_…* v0` for `type` and `X_v0 v0` for `struct`, 16 bytes in all four. Not measured: a generic match union. The `struct X = match` form:

```c
// Generated C for `struct NodeData = match (kind: NodeKind) { ... }`:
typedef struct {
    NodeKind _tag;          // enum type for match-type with enum disc
    union {
        struct { double value; } v0;           // NumLit
        struct { msString value; } v1;         // StrLit
        struct { msString op; Node left; Node right; } v2; // BinExpr
    };
} NodeData;
```

For boolean-disc and TS-style DUs, `_tag` is `int32_t` (variant index), and reading `r.ok` on the union reads `_tag`. On C, a variant's field whose type has one value (`ok: true`, `ok: false`, `kind: K.A`) is stored nowhere in the inline arm of a by-value union: a read gives the literal. The `struct X = match` arms and both variants of `Result<T, E>` are such arms, so the payload starts at the union's alignment. Any object of the same shape outside such an arm stores every field: an arm of `type X = match`, an object literal or `{ ...p }`, a class and a named struct (`struct Hit { ok: true; at: uint8 }`, 2 bytes). `Result<Key, Failure>` with a 32-byte `Key` of alignment 1 and an 8-byte `Failure` is 40 bytes with the payload at offset 8, where it was 48 with the payload at 9 when each variant stored `ok`. JS keeps every field. Measured with installed `msc` 6b8655024 on C, `--target=js` and `--target=raiser`: `sizeof` 40, 40, 24 and 8 for `Result<Key, Failure>`, `Result<Failure, Key>`, `Result<int32, string>` and `Hit | Miss`; with `uint8` payloads the emitted arm is `{ uint8_t v; }` (1 byte) for `struct S = match (ok: boolean)` and for `struct S = match (kind: K)`, while the object `{ ok: true; at: uint8 }`, `{ k: K.A; at: uint8 }` and each arm of `type T = match` store the discriminator beside the `uint8_t` payload (`MS_BOOL` or `K`), 2 bytes. Not measured: a write to the field, and a one-value string literal field.

A narrowed variant of a value union is a value, so it does not go where an object type (a reference) is expected: `if (s.ok) f(s)` with `f(p: { ok: true; v: int32 })` is refused with `'s' is a value of 'S' (ok: true); ... takes an object (a reference). Copy it with '{ ...s }', take the parameter as 'S', or declare 'S' with 'type' to share it.` on C, `--target=js` and `--target=raiser`. `f({ ...s })`, and the same call with `S` declared `type S = match`, compile and print the same on all three. Not measured: a generic parameter.

A value union is written only through a writable place, as a plain struct is: a write through a parameter, a `const` binding or a `for..of` binding is refused (`cannot mutate value-type parameter 'x': value parameters are read-only views; copy it locally first`, `cannot write '….value' — 'b' is const (use 'let')`, `cannot mutate value-type loop variable 'p'`), while the same writes on `type X = match` compile and reach the shared object (`changed` on all three). Measured with installed `msc` 38009de37 on C, `--target=js` and `--target=raiser`; pins handoff `valueUnionParamWrite`, `raiserValueUnionCopy`.

`sizeof` folds to the size C gives, and C checks it: each anonymous struct, union arm and union is emitted with `_Static_assert(sizeof(T) == n)`, so a size the compiler computes differently from C stops the build instead of folding a wrong number. A `string`, an array and a span are a length and a pointer, `{ int64_t len; ptr }`: 16 bytes on 64-bit targets, arm and wasm32, 12 on i386. A union of string literals is held in a `string`. Measured 2026-10-16: `type Align = "auto" | "center"` with `struct Holder { a: Align | null }` prints `16 24` for `sizeof(Align)` and `sizeof(Holder)` on C and `--target=js` (it printed `24 32`); `sizeof(string)` and `sizeof(Result<int32, string>)` fold to 16 and 24 with `--cpu=arm`, 12 and 16 with `--cpu=i386`; a probe of 40 anonymous structs and unions over every field kind passes its asserts under `zig cc -fsyntax-only` for i386, arm, wasm32, x86_64 and aarch64. Not run: a 32-bit binary (the runtime does not yet compile for i386 and arm).

#### Choosing the right form

| Use case | Best fit |
|---|---|
| Two-state value (success/failure) with custom payloads | `match (ok: boolean) { true => ..., false => ... }` |
| Many variants identified by an enum | `match (kind: K) { K.A => ..., ... }` |
| Adapting external/JSON shapes with `kind: "..."` strings | TS-style string DU |
| Need narrowing on a boolean field — minimal ceremony | TS-style boolean DU (`{ok: true, ...} | {ok: false, ...}`) |

Plain unions (`A | B` without a shared discriminator) work when variants have unique field names, but offer no construction validation and pick the wrong variant on field-name collision — prefer the discriminated forms above.

### Enum Literal Types

Specific enum members as types (Tier 1). An enum literal type is a subtype of its enum — `K.A` is assignable to `K`, but `K` is not assignable to `K.A`.

```ms
enum K { A, B, C }

// Enum literal as parameter type — only accepts that specific member
function handleA(k: K.A): void { }
handleA(K.A);      // OK
// handleA(K.B);   // error: got K.B, expected K.A

// Enum literal as return type
function makeA(): K.A { return K.A; }

// Union of enum literals
function handleAorB(k: K.A | K.B): void { }

// Variable annotation preserves literal type
const k: K.A = K.A;    // k: K.A (literal)
const k2 = K.A;        // k2: K (widened — no annotation)
```

### Number Literal Types

A number literal is a type: `type A = 1 | 2`, `-1 | 1`, `1 | 1.5`. A union of literals of one base is stored as that base: integer literals in an `int32` and fractional ones in a `float64`, a mix of the two as a tagged union. Measured with installed `msc` 6b8655024 on C, `--target=js` and `--target=raiser`: `sizeof` 4 and 4 for `1 | 2` and `-1 | 1`, 8 for `1.5 | 2.5` and 16 for `1 | 1.5` (`{ int32_t _tag; union { int32_t v0; double v1; }; }`), and `let c: 1 | 1.5 = 1.5` prints `1.5` on all three. A compound store into a literal-typed slot is refused, because the result is not one of the literals: `a += 1` on `a: 1 | 2` fails with `'+=' would store a 'int32' in '1 | 2': assign a literal of that type instead`, and `a++` fails with `increment/decrement needs a numeric operand, got '1'`. Not measured: `-=`, `*=` and the other compound operators.

### Function Overload Signatures

Body-less overload declarations followed by a single implementation (Tier 1, TypeScript parity).

```ms
enum K { A, B }

function f(k: K.A): string;          // overload sig 1
function f(k: K.B): string;          // overload sig 2
function f(k: K): string {           // implementation (must come last)
    return "result";
}

f(K.A);  // matches sig 1 (Exact) over impl (Subtype)
f(K.B);  // matches sig 2
f(K.C);  // matches impl (fallback)
```

Rules, checked at the declarations whether or not a call reaches the set; each error sits
on the signature or definition that breaks it:
- A sig's arity lies between the impl's required parameter count and its arity
- Each sig's param types must be assignable to the impl's corresponding params
- A sig's return type and the impl's must be assignable one way or the other, or the sig returns `void`
- Exactly one non-sig definition (the implementation) must exist: none gives
  `Overloaded function 'g' has no implementation`, a second gives
  `Overloaded function 'd' has more than one implementation`
- Every declaration of a set agrees with the implementation on `export`, `static` and
  `private`/`protected` (`Overload signatures of 'e' must all be exported or non-exported`)
- A method implementation written with an empty body `{}` implements its signatures
- Not checked yet: the implementation's position. An implementation before its
  signatures, or a statement between them, still compiles
- Same-name definitions with the same named parameter types cannot differ only
  in their annotated return type. The second declaration is rejected even when
  there is no call; the diagnostic names the function and previous declaration.

Measured on C and JS, 2026-10-03: the conflicting `pick(int32)` definitions error
at line 2; overloads distinguished by `int32` versus `string` still print `7 s`.
Contract: `src/test/c/functions.ms`.
Measured 2026-10-31 on a candidate of this tree: a set with a 3-parameter sig over a
1-parameter impl and no call errors at the sig's line (`Overload signature for 'f' has 3
parameter(s) but implementation has 1`, line 2); a sig `private m` over a public `m` errors at
line 2 and `static s` over an instance `s` at line 4; a sig over a method `ping(…): void {}`
prints `quiet` on C, JS and Raiser (corpus `1263`). Contract:
`src/test/checker3pass/scenarios/overloadSignatureReturn.ms`.

**Known limitation — literal args**: Overload resolution currently scores each
argument against each candidate's param type *without* per-candidate contextual
re-checking. This means object-literal arguments (`{ ... }`) get an anonymous
structural type during scoring that does **not** match specific named struct
param types. Until speculative per-candidate checking lands, do **not** add
overload signatures to functions that take object literals as discriminated
arguments (e.g. a hypothetical `createNodeAt(NodeKind.X, { ... }, loc)` API).
Use a single wide signature with a union param type instead — the caller can
add an `as XxxData` cast if needed. Tier 3 generic aliases
(`createNodeAt<K extends NodeKind>(kind: K, data: DataFor<K>, loc): Node`)
will be the proper long-term solution.

A callback argument whose parameter types come from the overload (an unannotated arrow) ranks
the overloads once it is typed: a block that returns nothing takes a `(…) => void` overload over a
generic `(…) => U` one in either declaration order, and a callback that returns a value takes the
generic one, for functions, class methods and extension methods. Measured 2026-10-20 on the
wt/root-sweep candidate, C (drc, orc, danger) and JS: corpus `overloadContextArgRanksByItsType`.

### Conditional Types

Type-level if/else based on assignability (Tier 3).

```ms
// Basic conditional: T extends U ? TrueType : FalseType
type IsNumber<T> = T extends number ? string : boolean;
const a: IsNumber<number> = "yes";    // resolves to string
const b: IsNumber<string> = true;     // resolves to boolean

// Nested conditionals
type Classify<T> =
    T extends string ? "text" :
    T extends number ? "num" :
    "other";

// infer keyword — extract type from a pattern
type Unwrap<T> = T extends Array<infer U> ? U : T;
const x: Unwrap<number[]> = 42;       // U inferred as number
const y: Unwrap<string> = "hi";       // no match → T = string

// infer with generic aliases
type Box<T> = { value: T };
type Unbox<T> = T extends Box<infer U> ? U : never;
const v: Unbox<Box<string>> = "hello"; // U inferred as string
```

`infer` is only valid inside the `extends` clause of a conditional type. It uses structural unification (`unifyType`) to extract the binding — works with Array, generic instances, Ref/Ptr wrappers, and struct types.

### Discriminated Union Narrowing

Type narrowing in `if` and `match` blocks based on discriminant field checks (Tier 2).

#### String-literal discriminated unions

```ms
type Shape =
    | { kind: "circle", radius: number }
    | { kind: "square", side: number };

function area(s: Shape): number {
    // if-narrowing: s.radius is valid here, s.side would error
    if (s.kind === "circle") {
        return s.radius * s.radius * 3;
    }
    return s.side * s.side;
}

// match-narrowing: each arm restricts to the matching variant
function describe(s: Shape): string {
    return match (s.kind) {
        "circle" => "r=" + s.radius.toString(),    // s narrowed to circle variant
        "square" => "s=" + s.side.toString(),       // s narrowed to square variant
    };
}

// Exhaustiveness: missing variant arms are reported
// match (s.kind) { "circle" => 0 }
// error: Non-exhaustive match: missing variant 'square'

// Call-site validation: wrong fields for a variant are caught
// area({ kind: "circle", side: 5 });
// error: Field 'side' does not exist on the kind-matched variant
```

#### Enum-based discriminated unions

```ms
enum K { A, B }
type V = match (kind: K) {
    K.A => { x: number },
    K.B => { y: string },
};

function f(v: V): number {
    if (v.kind === K.A) {
        return v.x;      // OK — variant A has x
        // v.y would error: Property 'y' does not exist on type 'V.A'
    }
    return 0;
}
```

#### `typeof` narrowing

`typeof x === "tag"` (and `!==`) narrows a union by the tag the value carries at runtime, on both
backends. The tags are the ones JavaScript reports: `"number"` covers every numeric kind,
`"string"` the string kinds, `"boolean"`, `"function"` (closures and function values),
`"bigint"`, and `"object"` for everything else (refs, structs, arrays, `null`). The negated
branch keeps the complement.

```ms
function apply(v: int32 | ((prev: int32) => int32), cur: int32): int32 {
    if (typeof v === "function") { return v(cur); }   // v: (prev: int32) => int32
    return v;                                          // v: int32
}

function size(v: int32[] | int32): int32 {
    if (typeof v === "object") { return v.length; }   // v: int32[]
    return v;
}
```

The compared tag must be a string literal; a variable holding `"function"` does not narrow.
Two members that share a tag (a union of two function types) are not split by `typeof` — the
union stays whole and a call on it is rejected. Inside the branch the narrowed value is used
directly as an operand, callee, condition or receiver; no `as` is needed (an explicit
`v as int32` remains a no-op there).

Separate `if (typeof x === "...")` branches each test the original stored union tag
after the preceding branch rejoins; narrowing a read never changes the storage
representation. `src/test/corpus/programs/sequentialTypeof.ms` printed
`n:8 s:hi b:yes b:no` with `./msc-n2s-roots3 run --gc=orc src/test/corpus/programs/sequentialTypeof.ms`,
`./msc-n2s-roots3 run --target=js src/test/corpus/programs/sequentialTypeof.ms`, and
`./msc-n2s-roots3 run --target=raiser src/test/corpus/programs/sequentialTypeof.ms`
(source tree `80e7b14e66bc590e0a38b4ce1bbf181cc9d29977`).

### Struct Field Type Checking

Object literal construction validates field types against the expected struct type (Gap 1).

```ms
type Config = { port: number, host: string };
const c: Config = { port: 8080, host: "localhost" };    // OK

// const bad: Config = { port: "wrong", host: 42 };
// error: Type 'string' is not assignable to type 'number' for field 'port'
// error: Type 'int32' is not assignable to type 'string' for field 'host'

// Also works with generic aliases:
type Box<T> = { value: T };
// const b: Box<number> = { value: "wrong" };
// error: Type 'string' is not assignable to type 'number' for field 'value'
```

### Utility Types
```ms
Partial<T>           // Every property optional: `{ [P in keyof T]?: T[P] }`
Required<T>          // Every property required: `{ [P in keyof T]-?: T[P] }`
Readonly<T>          // Read-only view of T — deep, never converts back to T. See Spawn.
ReadonlyArray<T>     // `readonly T[]`, as in TypeScript: no write reaches the array's slots or length
                     // through it, and its elements stay T. T[] converts to it, it never converts back.
Record<K, V>         // Literal keys K give an object type; `string` or `number` keys give Map<K, V>
Pick<T, K>           // The properties of T named by K; K must be a subset of keyof T
Omit<T, K>           // The properties of T not named by K
Exclude<T, U>        // The members of the union T not assignable to U
Extract<T, U>        // The members of the union T assignable to U
```

A property written `x?: T` is optional, which MetaScript stores as `T | null`. The field
remembers that it was declared optional, so `Required<T>` and the `-?` modifier make it
required again and take the `null` out. Because `undefined` is an alias of `null` here,
`Required<{ a?: string | null }>` also gives `a: string`, where TypeScript keeps `null`.

When a spread gives a property that was declared optional, a `null` value keeps the value
written or spread before it, so a patch merges the way it does in TypeScript:

```ms
interface User { id: int32; name: string }
const base: User = { id: 1, name: "ann" };
const patch: Partial<User> = {};
const merged = { ...base, ...patch };   // merged.name is "ann"
```

Measured 2026-10-21 on C, JavaScript and the Raiser, with the same output on each: the corpus
programs `partialSpreadMerge`, `requiredDropsOptional`, `pickOmitKeys`, `recordKeys` and
`userMappedType`. Refusals pinned in `src/test/checker3pass/scenarios/mappedTypeRefusals.ms`.
A value of `User` does not pass where `Pick<User, "id">` or `Required<User>` is expected:
MetaScript does not accept an object type with a different set of fields as a wider type.
Not verified: `Record<K, V>` with `K` a type parameter later bound to `string`.

`Readonly<T>` can widen into a union through a compatible read-only member. A mutable
member, or an unrelated read-only member beside a mutable one, does not allow the view
to be dropped. This does not relax the storage restrictions on borrowed views.

Checked 2026-10-06 on Windows x64, source tree `11fdb5911671`: the compatibility guard
passes 542/542 native tests, including Span and reference variants and the refused mutable
branches. A typed macro receiving `["pet", view]` with `view: Readonly<Span<uint8>>`
prints `7` on C and JavaScript; the old compiler refuses both with PARALOCK E24.
The complete compatibility module's JavaScript tests were not run: its unchanged
`checker/types.ms` dependency fails at `(t as unknown).hash()`.

### Mapped Types
```ms
type MyPartial<T> = { [K in keyof T]?: T[K] };
type Nullable<T> = { [K in keyof T]: T[K] | null };
type Mutable<T> = { -readonly [K in keyof T]: T[K] };
type Strict<T> = { [K in keyof T]-?: T[K] };
type NoEmail<T> = { [K in keyof T as Exclude<K, "email">]: T[K] };
type Flags<K extends string> = { [P in K]: int32 };
```

The modifiers `?`, `-?`, `readonly` and `-readonly` and the `as` key clause follow TypeScript.
Over `keyof T` the mapped type keeps each property's optional mark, maps an array or tuple
element by element, and returns a primitive unchanged. `readonly` makes the whole object a
read-only view rather than marking single properties. Keys must be string literal types;
a mapped type with other members in the same braces is refused, as in TypeScript.

### Type Assertions
```typescript
const data = expr as { value: number };   // Type narrowing (borrow, no copy)
const len = (x as string).length;
```

`as` does not extract a payload from a struct or a tagged union. For example,
`Result<string, string> as int32` is a checker error; comparing that Result with
`0` is also an error because the operands have no overlap. Narrow with `r.ok`
and read the selected field instead.

Measured on C and JS, 2026-10-03: the rejected cast names `Result<string, string>`
and `int32`; the rejected comparison names the operator and both types. The valid
`Result<int32, string>` branch prints `7` on both backends. Regression contract:
`src/test/checker3pass/scenarios/resultCarrierConversions.ms`.

An `as` from an object to an object type that is not a leading prefix of it reads the object's own
fields: the cast takes the object's type, the way an `as` from a union takes the member's. So
`(c as { label: string }).label` is `c.label`, a write through `const v = c as { label: string }`
lands in `c`, and a field the view leaves out (`.r`) stays readable where TypeScript refuses it.
A view field the object holds with another representation (`int32` against `number`) is an error at
the cast. Rejected: keeping the view's type, because the view's own layout reads the wrong offset on
C; a copy into the view, because it loses writes through the view. Decided by the person 2026-10-05.
Measured on C (drc, orc) and JS, tree `d125e2de`, corpus `810-objectViewCast`:
`iface=L write=M/M class=N alias=P pair=3M named=N`. Generic views were not probed.

### `satisfies`
```typescript
type Kind = "circle" | "square";
interface Shape { kind: Kind; size: number }
interface Item { id: string | number; label: string | null }

const p = { kind: "circle", size: 2 } satisfies Shape;
const k: "circle" = p.kind;      // ok: the member keeps the literal its context asked for
area(p);                         // ok when area(s: Readonly<Shape>)
p.kind = "square";               // error: Type 'string' is not assignable to type '"circle"'
mutate(p);                       // error when mutate(s: Shape): declare the parameter Readonly<Shape>

const it = { id: 7, label: "x" } satisfies Item;
it.id * 2;                       // ok: `it.id` reads as number, as in TypeScript
```

`e satisfies T` checks `e` against `T` and keeps `e`'s own type, as TypeScript does. The members that stay narrow
are the literal ones (a string or number literal under a literal union, `true` or `false` under `boolean`, a
member under its enum, nested literals too) and a member given one member of a union, a nullable or an optional.
The value passes into `Readonly<T>` as the same object, and into a writable `T` only as the table below says. A
literal written in place where a writable `T` is asked for (`const c: Config = { … } satisfies Config`, an
assignment, a return, an argument, a member of an outer literal, a `Config[]` element, a `Config | null`) has no
other name, so it is built as `T`, as the same literal without `satisfies` is, and `c.mode = "prod"` is allowed.
`{ ...it }` written in place is the same.

**A member the literal omits.** `e satisfies T` refuses an object literal that leaves out a member `T` requires, as
TypeScript does: with `type Pair = { a: number; b: string }`, `{ a: 1 } satisfies Pair` is `Property 'b' is missing
in type '{ a: number; }' but required in type '{ a: number; b: string; }' — write it, or annotate the literal to
take the default`, and `{ a: 1, b: 2 } satisfies Record<"a" | "b" | "c", number>` names `c`, so a table over a key
union is exhaustive. The check reaches every literal written inside the operand: a nested object, an element of an
array or a tuple (`[{ a: 1, b: "x" }, { a: 2 }] satisfies Pair[]`), each branch of `c ? {…} : {…}`, the member of a
union or a nullable the literal resolved to (`{ kind: "b" } satisfies A | B` is `… required in type 'B'`), and
`as const satisfies T`. An optional member may be left out, and so may a class field with an initializer, which the
literal runs. The annotation `const v: Pair = { a: 1 }`, a literal with a spread, and a literal that is a call
argument or sits in a function body inside the operand keep the zero value (§Interfaces, "Fields without a default
value"); a member whose type has no default keeps its own error, `field 'h' must be initialized`. The message names
an interface, a class and a generic instance (`'B'`, `'Box<number>'`) and prints the fields of a `type`
alias and of a `Record`, where tsc 5.9.2 prints `'Pair'` and `'Record<"a" | "b" | "c", number>'`. Measured
2026-11-30 with `msc check`: the installed build (`a425e0c2c02`) accepted every probe; a
Linux candidate of tree `e7c229851f6` (rtx) refused each once, exit 1, on the members tsc 5.9.2 names (TS1360,
TS2741). Handoff `satisfiesRefusesOmittedMember`, corpus `satisfiesCommonTargets`. On native Windows (d87) only the
handoff pins ran; macOS is not measured. An operand that is a name or a call result is related by its own type, as
before.

**An object type or interface.** The kept type is `T`'s fields in `T`'s order with the narrow members narrowed.
A member given one member of a union, a nullable or an optional reads as that member
(`{ id: 7, label: "x" } satisfies Item` reads `it.label` as `string`, a member of `Partial<T>` reads as its base
(`part.port + 1`), a function under `message?: string | ((p: string) => string)` is callable). Every name of the
value reads it that way: a copy, a destructured binding, an import in another module, an extension function or an
overload whose parameter is `Readonly<T>`. The field is stored as `T` stores it (the tagged union, the nullable
carrier), which is why the value still reaches `Readonly<T>` as the same object. A store is checked against the
held member: `it.id = 8` is accepted, `it.id = "s"` is `Type 'string' is not assignable to type 'number'`,
`part.port = null` is `Type 'null' is not assignable to type 'number'`. Any literal that gives a union, nullable
or optional member a value is kept; one that holds nothing narrower is a plain `T`. A member whose value is
itself the wide type (`id: getId()`) stays wide.

**A union of object types.** The literal is the variant it matches, narrowed the same way
(`{ kind: "b", mode: "x" } satisfies U` reads `mode` as `"x"`), and it passes into `Readonly<U>` and into the
variant's `Readonly`; `satisfies U | null` checks against `U` and keeps the value's own type. A union value is
stored as one member. An object that is no member but a structural subtype of one is stored as the member with the
most fields among those that take it, the first declared among equals; `"b" in v` asks which member is held, so
it agrees with TypeScript while the stored member has every key of the value that some member declares. A fresh
literal must be one member whole: a key no member declares is the TypeScript error (`'c' does not exist in type
…`), and keys that only different members declare are refused. A literal with a spread is built as the member
the spread gives every required field of, the one with the most fields, leaving out what that member lacks. A
literal with a computed key, a spread whose fields are not known and the empty literal (`{} as U`) are not checked
this way. Over one object type or class `"k" in x` answers whether the type declares `k`, an optional member included.

**A generic object type or union instance** (`Box<number>`, `Res<number>`) is a target like any other object type
or union. Into `Readonly` of wider arguments it passes as the same object: `Box<"a">` into
`Readonly<Box<"a" | "b">>`, a nested `Box<Box<"a">>`, a `Box<Puppy>` read as `Readonly<Box<Dog>>`, a `Res<"a">`
into `Readonly<Res<"a" | "b">>`. A generic class stays invariant in its arguments.

**A class, a value struct, an array.** The kept type is `T`: an array literal against `Kind[]` is `Kind[]`, and
an object literal against `Cell<number>` keeps `Cell<number>`, so a `tag` given `"bag"` reads `"bag" | "box"`
where TypeScript reads `"bag"`.

**A string-keyed map** (`Record<string, V>`, an alias of it, or `Map<string, V>` written out, which are one type
here). A literal with written keys is checked key by key, each value typed by `V`, and stays an object with its
own keys: `routes.home` reads, and `as const satisfies Record<string, string>` keeps `"/"`. It is then no `Map`.
The annotation `const m: Record<string, V> = { … }` builds the map, and so does the literal written in place in
such a slot. A literal with a computed key, the empty literal and an operand that is not a literal keep the map
type. `Record<"a" | "b", V>` is the object type with those keys.

**`as const`** takes the contextual type of the assertion, as TypeScript does, so `as const satisfies T` and
`const r: Readonly<T> = { … } as const` check the literal against `T`. Every literal member keeps its own type (a
string under `string` too) in `T`'s fields and order, and the value is `Readonly`, nested objects included.
Without a contextual object type it is the anonymous read-only literal.

### TypeScript accepts it; here it is refused or read wider

The first four rows keep one read right: a writable wider name could store another member under a read that
expects this one, and the read of a tagged-union member carries a tag check in the default build and none under
`--danger`.

| what you wrote | what msc says or reads | what to write instead | why |
|---|---|---|---|
| the named `satisfies` value into a writable `T` (`take(it)`, or `it.rw()` for `function rw(this x: Item)`) | `… field 'id' is number here but number \| string in the target, and the target can write it back: declare the parameter Readonly<…>` | a `Readonly<T>` parameter; annotate the literal `const it: Item = {…}`; or write the literal in place | a write through `T` could store another member |
| the held field as an `out`/`ref` argument of the union type (`setW(it.id)`) | `… is written in place, so the variable must be number \| string, not number` | `let w: string \| number`, pass it, convert after; an `out` of the member's own type is accepted | the callee may write any member |
| a store through a join with a plain `T`: `(c ? it : other).id = "t"` | `Type 'string' is not assignable to type 'number'` | build both sides as `Item` (`const q: Item = { ...it }`), then store | the join keeps the narrow member |
| the value into the object type written with the narrow members (`const n: { id: number; label: string } = it`) | `memory layout differs … the field 'id' is stored as 'number \| string'` | `{ id: it.id, label: it.label }` | the stored field is the union |
| an object into a union whose stored member would lack a key another member declares (`AB` into `{ a } \| { b }`) | `it would be stored as a member without 'b', which another member declares`; TypeScript keeps both keys | `ab as A` chooses the member; `"b" in v` is then false (TypeScript true) | a union value is one member |
| a fresh literal whose keys only different members declare (`{ a: 1, b: "s" }` into `{ a } \| { b }`) | `no member … declares 'a' and 'b' together` | the fields of one member, `{ a: 1 }` | a union value is one member |
| a spread whose fields fit no member (`{ ...s }`) | `the fields 'a', 'b' fit no single member of …` | `{ a: s.a }` | a union value is one member |
| `Box<"a">` into the writable `Box<"a" \| "b">` | `Type 'Box<"a">' is not assignable to type 'Box<"a" \| "b">'` | a `Readonly<Box<…>>` parameter, or build the value as the wider `Box` | a writable view could store `"b"` |
| the kept `Record<string, V>` literal where a `Record`/`Map` is asked (`takeRec(routes)`) | `… is not a Map<string, string> …` | annotate `const routes: Record<string, string> = {…}`, or write the literal in place | the kept object has its own keys, no map |
| an `as const` value into a writable `T` | `a read-only view never converts back to the mutable type` | a `Readonly<T>` parameter | the value is `Readonly` |
| `[ … ] as const` | `'as const' on an array literal is not supported` | `const t: [number, string] = [1, "a"]` | needs a readonly tuple type |
| `"b" in v` after `as` to one member; `"size" in pin` for an optional key the literal left out | `false`, where TypeScript is true; `true`, where TypeScript is false | not shown | `in` asks which member, or what the type declares |
| a member given `null` (`label: null`) | reads `string \| null` (`Type 'string \| null' is not assignable to type 'null'`) | not shown | the field is stored as its nullable carrier |
| a nested literal under a nullable or union field (`next: Inner \| null`) | `o.next.kind` reads `"a" \| "b"`, TypeScript `"a"` | a field typed `Inner` without `\| null` keeps `"a"` | the nested literal holds that field's member |
| the rest object of a destructuring (`const { id, ...rest } = it`) | `rest.label` reads `string \| null`, TypeScript `string` | read `it.label` | the rest object is a new anonymous type |
| an integer literal under `number` in `as const` | reads `number`: `Type 'number' is not assignable to type '2'` | nothing; `2.5` stays `2.5` | `2` would be a second representation beside `int32` |
| an array literal against a tuple member of a union (`string \| [number, number, number]`) | `Type 'int32[]' is not assignable to type 'string \| [number, number, number]'`, with or without `satisfies` | `[1, 2, 3] as [number, number, number]`, or annotate the tuple alone | the literal is typed as an array |
| `x satisfies never` in the `default` of a `switch` over every member | `Type '"a" \| "b"' does not satisfy the expected type 'never'` | an `if`/`else if` chain, then `x satisfies never` | `default` does not leave `never` |
| `typeof value` as a type | `… not supported as a type query` | write the `interface` and annotate `value` with it | a type query names a namespace import only |
| a class field with an initializer the literal omits (`{ m: 1 } satisfies Stamped`, `class Stamped { n: number = 7; m: number; }`) | accepted, `stamped.n` reads `7` on every backend; TypeScript TS1360 (`Property 'n' is missing`) | write `n` when the file must also pass tsc | an object literal of a class type runs the initializer of each field it omits |
| `t[k]` with `k` of the key union on a literal-keyed object (`{ a: 1, b: 2 } satisfies Record<K, number>`) | `type '{ a: number; b: number; }' has no '[]' operator`, with or without `satisfies`, and for the annotated `Record<K, number>` | `const m: Record<string, number> = {…}; m[k] ?? 0`, or `k === "a" ? t.a : t.b` | a literal-keyed object has no index operator |
| a named `const q = { ...it }` into `T` | `the literal froze as an anonymous type …` | `const q: Item = { ...it }`; `take({ ...it })` in place is accepted | a named literal has one type |
| an optional member the literal leaves out (`{ text: "p" } satisfies Pin`, `size?: number`) | `pin.size` is `null` where node prints `undefined`; TypeScript refuses the read (TS2339) | compare with `null` (`pin.size ?? 9`) | `undefined` is an alias of `null` here |

Rejected, each by the fact that killed it:
- Seeding a flow fact that `p.kind` is `"circle"` while `p` keeps type `T`: TypeScript reads a property at its
  declared type unless an assignment or a guard narrows it (typescript-go `getTypeAtFlowAssignment`,
  `internal/checker/flow.go:220` at 89d5d5b28), so the narrow member must live in `p`'s own type.
- A separate refinement view type over `T`: a structural object type whose fields are a prefix of `T`'s already
  carries the narrow members and casts to `T` as a pointer.
- Giving the kept type the narrow field itself, the layout of the same literal without `satisfies`, for a member
  whose layout differs from `T`'s field: the value then passes into neither `T` nor `Readonly<T>` without a copy,
  and of 188 named `satisfies` literals in 29 TypeScript projects outside one error table about 100 are only
  passed whole (measured 2026-11-22).
- A wrapper field type "union known to hold one member": every reader of a field's layout would have to peel it
  and their default arms are silent, where the list beside the stored fields leaves every reader that does not
  know it with the stored type.
- The narrower array type `("a" | "b")[]` for an array literal: it reaches no `Kind[]` slot, since arrays are
  invariant in their element (candidate of main `f4731dc`, rtx, 2026-11-20).
- A second representation for an integer literal under `number` (the literal `2` beside the `int32` one): the
  two compare by name.
- A readonly tuple type for `[ … ] as const`: measured on main `f4731dc`, a tuple has no `length`, no `for … of`
  and no `includes`, `(typeof t)[number]` is not a type query, and a `Readonly<[number, string]>` local takes
  `t[0] = 2`.

Measured on a candidate of `wt/ts-satisfies` for each slice, on C, danger, JS, ESM and the Raiser, SAN as noted;
every program is accepted by tsc 5.9.2 and its lines are node's wherever TypeScript can say them. Corpus
programs (their `@stdout` head owns the lines): `satisfiesKeepsLiteralMembers` and
`asConstSatisfiesKeepsLiteralMembers` (literal members, `as const`; rtx and d87 on tip `499c62a`, 2026-11-13, the
`as const` one on C and JS, rtx, 2026-11-14); `unionTakesStructuralSubtype` (union targets, the stored member and
spreads, with `1211-inKeywordNarrowsUnion` and `1260-inKeywordSeesMethodsAndAccessors` for `in`; rtx on main
`8912c12`, 2026-11-19, and m1m on main `a644e0a`, 2026-11-21, SAN too); `satisfiesGenericObjectTarget` (generic
targets, the same values held in a local across a `yield` and an `await`; rtx on `8912c12`, d87 on main
`1e63eb9`, 2026-11-19, SAN too) and `genericObjectAliasIsStructural` (`Readonly` of wider arguments; rtx, tree
`add77c38942a`, 2026-11-20, SAN too); `satisfiesKeepsOperandType` (a non-literal operand keeps its own type);
`satisfiesCommonTargets` (the targets above in the shapes authors write them, a literal in place, the string-keyed
map, `satisfies never` after an `if` chain; rtx, main `547bbb74a39`, 2026-11-22, SAN too); `satisfiesNarrowMembers`,
`satisfiesHeldMemberPlaces`, `satisfiesKeptValueCalls` and `satisfiesHeldMemberAcrossModules` (held members: reads,
stores, `+=` and `++`, a guard, a spread copy, destructuring, an extension function, an overload set, a call
argument, a template, a closure, a comparison; the `out` and `ref` lines are the C result, since TypeScript has no
such parameter; Linux, main `ee8b187d281`, 2026-11-22, SAN too). `src/test/ic/cases/satisfiesHeldMember.txt`: an
importer is checked again when an exporter's literal comes to hold another member. Refusals are handoff files:
`satisfiesKeepsLiteralMembers.ms` (literal members, `as const`, union and generic targets),
`satisfiesFreshLiteralSlot.ms`, `satisfiesRecordTarget.ms`, `satisfiesHeldMembers.ms`,
`satisfiesHeldMemberAliases.ms` (every second name of the value), `satisfiesKeptValueCalls.ms` (extension
receivers, overloads), `unionContextual.ms` and `writableViewInvariant.ms`. On the same candidates, C and JS,
agreeing with tsc: `x satisfies T` inside a generic function, `[1.5, 2.5] satisfies Array<number>`, a `Map` against
`Map<string, number>`, `satisfies U | null`, `new Cell(1.5, "box") satisfies Cell<number>` (m1m, `c0faa56`), a
`Res<"a">` into `Readonly<Res<"a" | "b">>`, a quoted key (`"a-b"`) reading back, an alias of the map type and
`Readonly<Record<string, string>>` as the target. The 2026-11-28 probes of this section ran on `binary 91f039d23c1`
with `msc check` and `msc run --target=js` only.

On native Windows (d87, a candidate of main `c97d4170860` with this section's tests, 2026-11-28): the ten corpus
programs above `60 pass · 0 fail` on C, danger, JS, ESM and the Raiser and `10 pass` under SAN, and the handoff,
`lang`, `c` and `js` files named here pass.

Not measured: `in` over an instance of a generic object type or a value struct; a spread of a value with
an optional member; a number-keyed `Record` with a literal operand; the index-signature form `{ [k: string]: V }` as
the target; a held member of a generic object type's own parameter (no entry is recorded there); a generic target
inside an async generator, whose consumer `for await (const x of each(1.5))` is `Parse: Expected '(' after 'for'`.

Measured and left (each differs for a reason outside `satisfies`): `"x" in xs` over an array or a `Map` stops the C
build with an internal error and prints `false` on JS (guard `src/test/guard/operatorUnresolvedGate.ms` holds the
message); a spread of an object into a map literal is refused on C (`a spread of '{ a: string; }' is unsupported on
this backend`) and throws on JS (`TypeError: … is not iterable`), with or without `satisfies`; an `out` argument of
a held nullable or optional member on the Raiser loses the write, as it does for any null-checked nullable (inbox
`2026-11-22-raiser-loses-an-out-argument-of-a-narrowed-nullable.md`).

## MetaScript-Specific Syntax

### Move Semantics
```typescript
// Transfer ownership — source is zeroed, no copy
const y = move x;        // y owns the data, x is zeroed (wasMoved)
return move data;         // caller takes ownership, local zeroed
consume(move buffer);     // callee takes ownership

// Without move: analyzer decides sink vs copy via last-read analysis
// With move: forces sink path, source always zeroed
```

`move` promises that no copy is made, and a `move` that would copy is refused. An element of an
array lives behind the array's shared storage and cannot be moved out, even at its last read:

```typescript
const arr: string[] = ["a".repeat(2), "b"];
const x = move arr[0];           // error: cannot move 'arr[0]', which introduces an implicit copy
return move grid[0][1];          // error: cannot move 'grid[0][1]', which introduces an implicit copy
const t = move h.f;              // ok: a field moves, and h.f is left empty
take(move arr[0]);               // ok when `take` has a plain parameter: nothing is copied, arr[0] stays
```

Measured on C, JS and the Raiser with a candidate of `21f91dd6c66` (main `fa6dca87101` with this branch,
2026-11-02): C and the Raiser refuse the two refused lines above; the JS backend does not check element
moves yet, accepts them and empties the element (`const x = move arr[0]` leaves `arr[0]` as `""`).

A field or element whose type has no default value (a class, an array `T[]`, a struct holding one) cannot
be moved out, on every backend, because the move would leave it without a value, unless nothing can read
the emptied slot: the path starts at a local of the enclosing function (not a parameter, `this`, a global
or a captured variable), every step is held by value (a struct, a `Vec`, a fixed array, a tuple, a `Result`),
and the local is not named again after the move nor moved inside a loop that does not declare it. A class
on the path (`s.room.wrap.leaf` with `room` a class) keeps the refusal, because another reference can reach
the slot, and so does a destroy hook on any holder of the path (`Holder`'s `onDestroy` reads the slot when
the local dies). Otherwise read it without `move` (a class reference is shared, not copied), declare the slot
nullable, or exchange it with `swap`:

```typescript
const t = move h.leaf;           // error when leaf: Leaf — cannot move 'h.leaf': type 'Leaf' has no default value
const u = move h.maybe;          // ok when maybe: Leaf | null — h.maybe is left null
swap(h.leaf, spare);             // ok: the two places trade values, each evaluated once
let w: Wrap = made();            // struct Wrap { leaf: Leaf }
const k = move w.leaf;           // ok: w is a local never named again
w.leaf.v;                        // with this line the move is refused: 'w' is used again at line …
```

Until the slot is put back it may not be read through any name that can reach it: a `const` or a `let` that
names its holder, a destructured binding, or a local computed from the holder by `?:`, a call or a closure.
`let kids = h.kids; h.kids[0] = peek(move h.kids[0], kids)` is the `cannot move 'h.kids[…]': type 'Owned<N>'
has no default value` of the `const` form, and a read of such a local between a move and its write-back is
`cannot use 'h.k.v': 'g.h.k' was moved out of it at … and is not put back yet`. A local holding its own
count of the moved value (`const k: N = h.kids[0]`, or a struct literal built from it) is read freely.
Measured 2026-11-28 on rtx, C and JS (handoff `bindingOwnership`, 16 tests): the compiler before it accepted
13 of the refused shapes, and the callee printed the emptied slot (`callee sees 5`).

The same holds for a local that lives across an `await` in an async function or actor method: its
storage moves into the routine's frame, and `move answered.body` still empties the field there, so a
reply built from it carries the only reference. Measured 2026-11-20 on rtx, C, on a candidate of main
`aef232e24cf` carrying the change (corpus `actorReplyMovesAFieldOfALocalKeptAcrossAnAwait`, a cyclic
class and a JSON body): every row prints, where the installed compiler `f4731dcbe68` shared the field
and aborted with `M1 owner violation at free`. Not covered: a struct copied out of a frame temporary at
its last read keeps a count in the frame (`let o: Outer = { inner: await build() }`; inbox
`2026-11-20-a-value-local-kept-across-an-await-is-copied-at-its-last-read-and-the-frame-keeps-a-count`).

Where the move hands its value on (a binding, an assignment, a return, a throw, a sink or constructor
argument, a literal), C, JS and the Raiser all leave the field empty, and all three keep the value of a
number field or a plain-number struct field (corpus `fieldMoveLeavesZero`, `movedPathEmptiesItsSlot`).
A field or a nullable element passed with `move` where the value is only read (an argument of a plain
parameter, an argument of a constructor that does not keep it, a statement of its own) is emptied the same
way on all three, and the moved value is destroyed in the scope that moved it (corpus
`moveAtAReadOnlyPositionEmptiesItsSource`). Measured 2026-11-12 on a candidate of tree `de58c4078ae0`:
`take(move h.s)`, `take(move h.kids[0])` with `kids: (Leaf | null)[]` and `take(move h.leaf)` print
`s=| kids0=null| leaf=null` on C, JS and the Raiser, where main e3f94f82fda4 printed
`s=s1| kids0=leaf| leaf=leaf` on C and the Raiser. An element whose type has no null (`take(move h.names[0])`
with `names: string[]`) is still only lent on C and the Raiser (`names0=a1`) and emptied on JS (`names0=`);
inbox card `2026-11-02-js-move-empties-a-lent-argument-and-a-plain-struct-field-c-keeps`. The dead-local cases (a
field, a `Vec` element, a nested struct field, a `Result` payload, a local declared in the loop) compile and
the refused ones are rejected through the C pipeline (handoff `bindingOwnership`); not run as programs on
JS or the Raiser.

A struct `onMoved` hook runs after the compiler has emptied the value's counted fields (strings, arrays,
class references, closures); plain fields keep what the hook writes, so a sentinel such as `fd = -1` survives
and the hook reads a counted field as empty. A hook that writes a counted field is safe too. Measured on C and
`--danger` (corpus program `onMovedFieldsEmptyBeforeTheHook`): `Fd { fd, name: string }` prints
` moved5 take5:aa close5`, a type of plain fields only prints ` moved5 take5 close5`.

A user `onMove` can only copy from its source, because `src` is a read-only view (`dest.name = move src.name`
is refused: `cannot mutate value-type parameter 'src'`), so after it the source still holds its own counted
fields. The sink therefore releases them right after the hook, and `onMoved` then runs on them empty, as after
any other move. Measured on tree `ff0c02f3e035` (rtx, C, `--danger`, the Raiser and SAN), corpus
`onMoveThatCopiesLeavesNothingBehind`: a struct holding a string and a `Tag | null` frees every `Tag` once when
it is reassigned from a local, from a call result, or bound by a declaration (`drops 2`, `drops 4`, `drops 5`);
on main `780d3cd79a73` C freed one `Tag` too few on the reassignment and the Raiser reported the moved string
or cell as leaked. Not covered yet: on the Raiser such a struct's cell leaks when it moves inside another
struct or into a class field (corpus `onMoveNestedOrIntoAFieldLeavesNothingBehind`, `@xfail(raiser)`, inbox
card `2026-12-09-raiser-leaks-the-cell-of-a-hooked-struct-moved-inside-another-or-into-a-field`), and a
`distinct string` with a copying `onMove` still leaks its string on the Raiser (C not measured).

A struct `onDestroy` hook must tolerate a zeroed, moved-from value: a moved-from value is reset field by
field (plain fields too), and its hook runs on the zeros wherever the scope keeps its destroys in a `finally`,
which it does when a call in it can raise. Where no call can raise, the `wasMoved`/destroy pair sits in one
block and is elided, so the hook does not run on the moved-from value; a `wasMoved` in a try body never pairs
with the destroy in its `finally`. Whether a call can raise is inferred, so one scope can keep the hook run in
one build and drop it in another: a hook must be correct either way. Hooks run on C and the Raiser; JS runs
none. Measured on tree b7568b0e3351 (C and `--danger` on macOS arm64, C and the Raiser on Windows x86-64),
with `function mk(id: int32): R { return { id: id }; }` and a hook that prints `destroy R <id>`:
`const t = mk(1); const h: Holder = { r: t, tag: "t" };` prints `destroy R 1` once; followed by
`seen = picky(3)`, where `picky` can throw, it prints `destroy R 3`, `destroy R 0`; followed by
`console.log("log")` it prints the hook line once. Followed by `const p = new Plain()` whose field
initializers and constructor cannot raise, or by an instance or static method call that cannot raise, it
prints the hook line once on C and on the Raiser (tree 048e18bff46b, Linux x86-64). Before the inference ran ahead of the destroy injection, every call to a
MetaScript function counted as raising and each of these printed the `destroy R 0` line. Not measured: an
HCR or kept-session build, which infers no raises (`compile.ms`, the `inferRaises` calls).
`const h: Holder = { r: mk(8), tag: "t" }` prints `destroy R 8` once on both.

The hook also runs on zeros where a value is stored into a slot that was only zero-filled: the declaration
of a local a closure captures (its slot is a field of the fresh closure environment) and the local a
function returns. With `struct Fd { n: int32 }` and a hook that prints `close <n>`,
`const fd: Fd = { n: 1 }; const f = () => fd.n; console.log(f());` prints `close 0`, `1`, `close 1`, and
`const r = ret()` for `function ret(): Fd { let a: Fd = { n: 2 }; return a; }` prints `close 0` before
`close 2`, the same lines the reference prints for its twin. Measured on tree 061f3da2c3f8 (C, macOS arm64); not measured on the Raiser.

A temporary a condition makes lives to the end of the scope that holds the statement, not to the end of
the arm: the condition of an `else if`, and the right operand of `&&` or `||`. With a hook that prints
`destroy<id>`, an `else if (mk(3).id == 3)` that is taken prints `begin mk3 elif end destroy3`, and two
conditions in a chain destroy in reverse (`mk1 mk2 two end destroy2 destroy1`). A loop test's temporary
lives to the next test: each test stores its value over the one before, and the scope around the loop
destroys the last, so a `while` or `for` test prints `mk1 body1 mk2 destroy1 body2 mk3 destroy2 destroy3 end`.
The slot of an operand that never ran, and a loop test's slot before the first test, is zero-filled, so a
struct hook runs on those zeros too (`elif skipped: if end bare0`). A for-of iterable and a `do while`
test already lived this long. Measured 2026-12-01 on rtx (Linux x86-64): corpus
`conditionTemporaryLivesToScopeEnd`, `loopTestTemporaryLivesToTheNextTest`, `elseIfSpanSourceLivesToScopeEnd`
on C, `--danger`, the Raiser and under SAN, and `conditionTemporaryHookRunsOnEmptySlot` on C, `--danger` and
under SAN; the Raiser runs no hook on the empty slot (inbox card
`2026-12-01-raiser-runs-no-hook-on-the-empty-slot-of-a-compiler-temporary`). Not measured: macOS, Windows,
and async or generator bodies beyond one probe.

### Defer

```typescript
// Execute at scope end (LIFO order)
function process(): void {
    const buf = allocate(1024);
    defer free(buf);           // Always runs when scope exits

    if (error) return;         // defer still runs
}

// Pair a Handle's +1 with its release (std/ffi)
const h = Handle.retain(view);
defer h.release();
```

### Match Expression
```typescript
// Expression match — simple arms (implicit return)
return match (escChar) {
    "n" => "\n",
    "t" => "\t",
    _ => escChar,
};

// Expression match — a block arm's value is its last expression
const label = match (node.kind) {
    NodeKind.Identifier => getName(node),
    NodeKind.BinaryExpr => {
        const d = node.data as BinaryExprData;
        d.left.toString() + d.op + d.right.toString()
    },
    NodeKind.Call => {
        if (isBuiltin(node)) { "builtin" } else { "call" }
    },
    _ => "unknown",
};
// Rule: an arm's value is its expression, or the last expression of its block, through a
// trailing if/else or a nested match. `return x` always returns x from the function,
// whether the match is returned, bound, passed or an arrow body, and is checked against the
// function's return type; the arm that returns gives the match no value.
// A path ending in throw, break or continue gives no value; any other ending (a loop, a
// declaration, an `if` without `else`, an empty block) is an error.

// Statement match with side effects (generates native C switch)
match (ch) {
    "(".code => { advanceChar(s); addToken(s, LParen); return true; },
    ")".code => { advanceChar(s); addToken(s, RParen); return true; },
    _ => { return false; },
};

// Destructuring
match (result) {
    { ok: true, value: v } => process(v),
    { ok: false, error: e } => handleError(e),
}

// Or-patterns
match (token.kind) {
    TokenKind.Plus | TokenKind.Minus => parseBinary(),
    TokenKind.Star | TokenKind.Slash => parseMulDiv(),
    _ => defaultCase(),
}

// Guards — `when` adds a condition after the pattern match (parentheses optional)
match (token.kind) {
    TokenKind.Ident when isKeyword(token.value) => handleKeyword(token),
    TokenKind.Ident when isBuiltin(token.value) => handleBuiltin(token),
    TokenKind.Ident => handleIdentifier(token),  // fallback when guards fail
    TokenKind.Number => handleNumber(token),
    _ => handleOther(token),
}

// Guard on binding — binding is assigned before guard is evaluated
match (score) {
    x when x >= 90 => "A",
    x when x >= 80 => "B",
    _ => "F",
}

// Guard on wildcard — conditional default
match (mode) {
    _ when strictMode => { unreachable; },
    _ => handleFallback(),
}

// Guard with char codes
match (ch) {
    "\\".code => "\\\\",
    "\n".code => "\\n",
    "\"".code when quote === "\"".code => "\\\"",
    "'".code when quote === "'".code => "\\'",
    _ => s.byteSlice(i, i + 1),
}
```

**Guard rules:**
- `when` keyword after pattern, before `=>`
- Parentheses around guard expression are **optional**
- Guard is evaluated only when the pattern matches (short-circuit)
- Multiple guards on same pattern: tried top-to-bottom, first match wins
- Guarded arm does **not** count as exhaustive — an unguarded fallback is required
- Enum/integer discriminants generate C `switch` with `if` chains inside case bodies

### Result Type & Try Operator
```typescript
function divide(a: number, b: number): Result<number, string> {
    if (b === 0) return Result.err("division by zero");
    return Result.ok(a / b);
}

// Try: unwrap or early-return error
const result = try divide(10, 2);

// Try with catch: unwrap or use default
const value = try divide(10, 0) catch 0;
```

A function that returns `Result<void, E>` still returns a value on its success path, which is
`Result.ok(null)`. Like every function whose return type needs a value, it must return on every
path:

```typescript
function save(ok: boolean): Result<void, string> {
    if (!ok) return Result.err("disk full");
    return Result.ok(null);   // without this line: 'save' lacks an ending return statement: its return type 'Result' needs a value on every path
}
```

### Promise<T> & Async/Await

MetaScript provides TypeScript-compatible `Promise<T>` with `async`/`await` syntax. Internally, `Promise<T>` maps to `msFuture*` in the C backend — a callback-driven future with deterministic reference counting.

#### Async Functions

```typescript
async function fetchUser(id: number): Promise<string> {
    const data = await httpGet(`/users/${id}`);
    return data;
}

// Await unwraps Promise<T> → T
const user = await fetchUser(42);
```

`async` functions return `Promise<T>`. The compiler desugars `await` into a state machine (stepper pattern) — each `await` splits the function body into states, with callbacks resuming execution when the awaited promise settles.

A promise never holds a promise. `Promise<Promise<number>>` is refused where it is written (through
an alias too), `spawn(work)` with `async function work()` is refused at the call with the rewrite
`await work()` or `await spawn(() => workSync())`, and an async body whose return is itself a
promise (`async function wrap() { return work(); }`) is refused with `return await ...`. TypeScript
flattens these; refusing them keeps C, JS and the Raiser on one meaning (checker3pass `nestedPromise`).

An async function that declares `Promise<T>` and returns a `Promise<T>` awaits it, as TypeScript
does: `return g()`, `return Promise.resolve(7)` and `return Promise.reject(new Error("boom"))` mean
`return await …`. Inside a `try` that has a `catch` or `finally` the same return is refused, because
TypeScript's catch would not see that promise's rejection:

```typescript
async function g(): Promise<int32> { return 5; }
async function f(): Promise<int32> { return g(); }          // await f() gives 5
async function h(): Promise<int32> {
    try { return g(); } catch (e) { return 0; }            // error: a returned promise is not awaited inside try — write `return await …` so catch and finally see its result
}
```

Measured 2026-10-20 on C (drc, orc) and JS: the three returns print `5`, `7` and `caught boom`, and
the `try` form is refused with that message (corpus `asyncReturnPromise`, checker3pass
`promiseFlow`). The Raiser printed the same three results; its `try` refusal was not run.

`await` takes a thenable as TypeScript does, through the `then` protocol (see
["`then` — thenable adoption"](#then--thenable-adoption)).

#### Promise Chaining (.then / .catch / .finally)

```typescript
fetchUser(42)
    .then((user) => { console.log(user); })
    .catch((err) => { console.log("failed: " + err.message); })
    .finally(() => { cleanup(); });
```

| Method | Callback Signature | Returns | Behavior |
|--------|-------------------|---------|----------|
| `.then(fn)` | `(value: T) => void` | `Promise<void>` | Called on fulfillment, rejection propagates |
| `.then(fn)` | `(value: T) => U` | `Promise<U>` | Resolves with what `fn` returns |
| `.then(fn)` | `(value: T) => Promise<U>` | `Promise<U>` | Adopts the promise `fn` returns, one level as in TS |
| `.then(fn, onRejected)` | `(value: T) => void`, `(error: Error) => void` | `Promise<void>` | `onRejected` is called on the input's rejection only; a throw from `fn` rejects the output |
| `.then(fn, onRejected)` | `(value: T) => U`, `(error: Error) => U` | `Promise<U>` | Resolves with the result of the callback that ran; a throw from `fn` skips `onRejected` and rejects the output |
| `.catch(fn)` | `(error: Error) => void` | `Promise<void>` | Called on rejection |
| `.catch(fn)` | `(error: Error) => T` | `Promise<T>` | Resolves with the input's value, or with `fn`'s on a rejection |
| `.finally(fn)` | `() => void` | `Promise<T>` | Called always, original value/error preserved; a throw from `fn` rejects the output |

All of them return a new `Promise`, enabling chaining. Exceptions thrown inside callbacks are captured and propagate as rejections on the output promise.

The callback picks the row: a block that returns nothing takes the `void` row, which the runtime
calls directly, and a callback that returns a value takes the `U` (or `T`) row, an async method of
`Promise`. Measured 2026-10-20 on the wt/root-sweep candidate, C (drc, orc, danger) and JS: corpus
`promiseThenValue`, `promiseThenFlattens`, `promiseThenOverload`, `promiseThenNoValue`,
`promiseThenStruct`, `promiseThenRegistersArguments`, `promiseThenValueOwned`,
`promiseCatchFinallyValues`, `promiseRejectThroughThen` and `promiseFinallyHandlerThrowRejects`
print their pinned lines; all but the last also under SAN. Not run: the Raiser.

Every rejection reaches its reader as an `Error`: `try { await p } catch (e)`, `.catch` and the
second callback of `.then` see the same object, a string reason having become an `Error` whose
`message` is that string. Measured 2026-10-20 on C (drc, orc) and JS with `Promise.reject("boom")`
and an executor's `reject("boom")`: all six readers print `boom`, and an `Error` subclass reaches
`.catch` and `.then` with its own field (corpus `rejectionReasonIsAnError`). Not run: `.then` and
`.catch` on the Raiser, which has no host bridge for them.

#### Promise Combinators (Static Methods)

```typescript
extern function msPromiseAll(promises: Promise<void>[]): Promise<void> from "msPromiseAll";
extern function msPromiseRace(promises: Promise<void>[]): Promise<void> from "msPromiseRace";
extern function msPromiseAllSettled(promises: Promise<void>[]): Promise<void> from "msPromiseAllSettled";
extern function msPromiseAny(promises: Promise<void>[]): Promise<void> from "msPromiseAny";
```

| Combinator | Resolves When | Rejects When | Empty Array |
|------------|---------------|--------------|-------------|
| `Promise.all` | ALL resolve | FIRST rejects | Resolves immediately |
| `Promise.race` | FIRST settles | FIRST settles (if rejection) | Never settles |
| `Promise.allSettled` | ALL settle | Never | Resolves immediately |
| `Promise.any` | FIRST fulfills | ALL reject | Rejects immediately |

A list whose elements hold different types keeps each of them, as in TypeScript: `Promise.all` over an
array literal resolves to a tuple, `Promise.race` and `Promise.any` to the union. An element that is a
plain value counts as a settled promise. A list of one type resolves to an array, `T[]`.

```typescript
const [names, count] = await Promise.all([loadNames(), loadCount()]); // [string[], int32]
const first = await Promise.race([loadCount(), loadTitle()]);         // int32 | string
```

The list has to be written where the call is. An array bound on its own (`const ps = [loadNames(), loadCount()]`)
holds one element type, so promises of different types in it are an error, and so is a spread beside an element
of another type, a `race` or an `any` with a `Promise<void>` beside a value, and `Promise.all` over an array of
plain values. Pinned by the corpus programs `promiseAllOfMixedTypesResolvesToATuple`,
`spawnGroupOfMixedTypesResolvesToATuple` and `promiseRaceOfMixedTypesResolvesToTheirUnion`, and by
`src/test/handoff/promiseArrayElementTypes.ms`.

#### Promise.resolve / Promise.reject

```typescript
const done: Promise<int32> = Promise.resolve(7);
const failed: Promise<int32> = Promise.reject("boom");             // rejects with an Error, message "boom"
const coded: Promise<int32> = Promise.reject(new CodeError("x", 7)); // an Error subclass passes as it is
const bad: Promise<int32> = Promise.reject(42);                    // error: only an 'Error' or a 'string' can be thrown, got 'int32'
```

Create pre-settled promises. `Promise.reject` takes what `throw` takes, under the same rule and
diagnostic: a string becomes an `Error` carrying it, an `Error` passes, and anything else is
refused. TypeScript accepts any reason; MetaScript has no carrier that keeps every value readable
as `e.message` on every backend. Its result is a `Promise<never>`, which fits a promise of any
payload. Measured 2026-10-20 on C (drc, orc) and JS; `Promise.reject("boom")` awaited in a
try/catch also printed `boom` on the Raiser.

#### new Promise(executor) — Constructor Pattern

```typescript
const p = new Promise<string>((resolve, reject) => {
    // resolve and reject are closures provided by the runtime
    if (success) {
        resolve(data);     // settles the promise as fulfilled
    } else {
        reject("failed");  // settles the promise as rejected with an Error, message "failed"
    }
});

const result = await p;
```

`reject` takes a `string | Error` and boxes a string as `Promise.reject` does. An executor that
annotates it writes `reject: (reason: string | Error) => void`; `reject: (e: Error) => void` does not
fit, because a callback taking `Error` and one taking `string | Error` are called differently.
`reject(42)` is refused as an argument mismatch (`got int32, expected Error | string`), not with
throw's wording, because `reject` is an ordinary callback parameter.

An unannotated `(resolve, reject) =>` takes its types from the constructor, and `T` comes from
`<T>` or from the type the expression is assigned or returned to: `const p: Promise<string> = new
Promise((resolve, reject) => …)` and `return new Promise((resolve) => resolve(7))` in a function
returning `Promise<int32>` both check. For `Promise<void>`, call `resolve()`.

The executor runs **synchronously**, and a `throw` inside it rejects the promise. Only the first
call to `resolve` or `reject` takes effect; later calls are ignored (settled flag). The constructor
is lowered to `msPromiseNew(executor)` by the compiler.

Measured 2026-10-21 with msc afcd22f19 on C, JS and the Raiser: `reject("failed")` and
`reject(new Error("boom"))` are caught with those messages, a `throw` in the executor is caught,
`resolve()` settles a `Promise<void>`, `resolve(1); resolve(2); reject("late")` awaits `1`, and
both contextual-`T` forms above print their values.

#### Promise.withResolvers (ES2024)

Creates a pending promise with explicit `resolve`/`reject` control — the deconstructed form of `new Promise(executor)`:

```typescript
extern function msFutureCreate(): Promise<void> from "msFutureCreate";
extern function msPromiseSettle(p: Promise<void>, value: void): void from "msPromiseSettle";
extern function msPromiseRejectFuture(p: Promise<void>, error: string): void from "msPromiseRejectFuture";

// Create pending promise
const p = msFutureCreate();

// Settle it later (first call wins — double-settle is no-op)
msPromiseSettle(p, null);

// Or reject it
msPromiseRejectFuture(p, "error");
```

Useful when resolve/reject need to be called from a different scope than where the promise was created — e.g., event handlers, timers, or cross-module coordination.

#### Spawn — Thread Pool Parallelism

`spawn` offloads work to a thread pool (Malebolgia-style: fixed workers, backpressure, help-first scheduling):

```ms
const handle = spawn(() => heavyComputation());  // returns Promise<T>
const result = await handle;                      // block until complete
```

`spawn` returns a `Promise<T>` tagged as **affine** under the hood — it is consumed exactly once: awaited, or handed on. Surface type is `Promise<T>`; the affine semantics are attached via internal flags so the compiler can enforce safety without forcing users to learn a second type name:

```ms
const h = spawn(() => 42);
// COMPILE ERROR if h is never awaited or handed on (PARALOCK R1/E2)
// COMPILE ERROR if h is awaited twice (PARALOCK R2/E3)
```

What the thunk captures decides how far the handle may go:

```ms
function isolated(m: Map<int32, Promise<int32>>, k: int32): void {
    m.set(k, spawn(() => work(k)));   // OK: captures a copy; the task outlives this call
}

function borrowing(d: Data): Promise<int32> {
    const h = spawn(() => read(d));   // reads `d`, which this scope lends to the task
    return h;                         // COMPILE ERROR: the handle stays in this scope
}
```

- **Isolated** — the thunk captures only copies (numbers, strings, plain structs), moved values, `Arc<T>` or `Locked<T>`. Its handle is an ordinary promise: it may be stored, passed and returned, nothing joins or cancels the task when the scope exits, and the program does not end before the task finishes. A failure nobody awaited is reported as an unhandled rejection at exit, exit code 1.
- **Borrowing** — the thunk reads a reference the parent lends it. Every exit of the scope cancels the tasks no worker has started and waits for the rest, so the handle stays in that scope: returning it, storing it in a field, a module variable or an object, or passing it to a function or a constructor is a compile error. Keeping it in a local array or `Map` and passing it to `Promise.all` stays inside the scope and is accepted.

The scope that waits is the block that binds the handle when that block only awaits it, by name or
as an element of an awaited `Promise.all` or `Promise.allSettled` list: a `break`, a `continue` or
a callee's throw that leaves the block before the `await` waits for the task there, so the code
after the block cannot write what the task still reads. A handle the block hands to an outer
holder, such as an array of an enclosing block, is joined when the function exits, so tasks started
in a loop still run together.

Measured 2026-11-20 on rtx, C, on a candidate of main `f4731dcbe68` carrying the change (corpus
`spawnJoinsAtEveryBlockExit`: the task records how much its borrowed object changed against the
count the caller passed, and the caller adds 5 as soon as the block has left): 0 for a break, a
continue and a throw between in an async function, and for a group left by a break in an async
and in a plain function, where the installed compiler `042e4d5e23e` printed 5 for each; 20 of 20
runs, clean under ASan and TSan. A loop of 200000 awaited spawns in an async function took 157,
137 and 159 ms against 159, 120 and 154 ms before, `--release`, with other jobs on the host. Not
checked: Windows and macOS. JS has no exit join.

The same `Promise<T>` produced by `async function`s, actor CALLs, and `spawn(...)` all interoperate: you can mix them in arrays, pass them through generic code, etc. When a spawn-origin `Promise<T>` flows into a context that drops the affine guarantee (mixed array, generic parameter, explicit upcast), the compiler emits a lint so the safety loss is visible.

**An await nothing can settle** ends the program with exit code 13 and the warning `Detected unsettled await` on stderr, as Node does for a top-level await, instead of waiting forever. The program is ended when the awaiting thread finds no pending task, timer, interval, loop message, actor run, actor idle timeout, pending stop or I/O request; a suspended actor counts only through what will settle its own await. So an actor CALL cycle (A awaits B, and B awaits a CALL back into A, which stays frozen under A2) ends with exit 13 on C and the Raiser. While a timer, an interval or a server keeps the program alive, the cycle is not detected and waits: a live `setInterval` held it past 20 s on C and JS (measured 2026-11-13). A method bounds its own wait by racing the call against a sleep, `await Promise.race([this.peer.back(), late(100)])`: it resumes with the sleep's value and its actor serves the next call (`hit -99`, `tail 1` on C and JS, corpus `actorCallCycleEndsAtTheCallersTimeout`). Pinned by the corpus programs `unsettledAwaitExits`, `unsettledAwaitActorCycle`, `unsettledAwaitLiveSources` and `unsettledAwaitLiveActors`.

**Spawn groups** — parallel fan-out with structured results:

```ms
// Parallel execution — Promise.all with spawn handles
const results = await Promise.all([
    spawn(() => workA()),
    spawn(() => workB()),
    spawn(() => workC()),
]);
// results: [resultA, resultB, resultC]
```

When all elements are spawn calls, `Promise.all` is automatically optimized to use AwaitGroup (condvar + zero-alloc) instead of the generic callback path.

**Memory ownership** — three verbs, one keyword:

```ms
const c: Counter = { n: 0 };
const cfg: Config = { size: 8 };

spawn(() => c.n + cfg.size);                             // BORROW: captures are read at Readonly<T>
spawn(() => { c.n = 1; return c.n; }, { move: [c] });    // MOVE:   c is the thunk's now; the parent cannot use c again
spawn(() => lockedUpdate(gate, (v: int32): int32 => v + 1)); // SHARE:  writes go through a Locked<T> critical section
```

- A captured binding is a **read-only view** inside the thunk: assignment, `++`, `out` arguments, `move`, an array method whose receiver is `T[]` or `Span<T>` (`push`, `splice`, … or a user extension) and an `as` cast back to the mutable type are compile errors (`cannot write through Readonly<Counter> — … (PARALOCK E24)`). The view is deep and follows the value through aliases, `for..of`, destructuring, and struct copies that carry a ref; a POD struct copy is a plain value again.
- A callee that only reads says so in its signature: `function readOnly(c: Readonly<Counter>)`. A class method says it with a TypeScript `this` parameter — `peek(this: Readonly<Counter>): int32 { return this.n; }` — and only such methods are callable through a view (`v.bump()` on a view: `a method callable through the view declares its receiver … (PARALOCK E24)`); inside, `this` is the view, so a write is E24. An extension spells the same receiver `function peek(this c: Readonly<Counter>): int32`. The `this` parameter must come first, name the enclosing class (`C` or `Readonly<C>`), and is refused on static methods, constructors, free functions and lambdas. A getter has no `this` to declare (TypeScript refuses one on an accessor, TS2784), so the compiler reads its checked body: a getter that neither writes `this` nor hands it, or a value read from it, to a method or parameter that is not read-only is read through the view, and its result is read through the view too (`t.list.push(3)` is `'push' mutates its receiver, and Readonly<int32[]> is a read-only view (PARALOCK E24)`); any other getter is refused at the read with the write it does: `cannot read 'lazy' through Readonly<Tally>, a read-only view: its getter writes 'this.cache' at 4:47 (PARALOCK E24)`, and likewise for a helper call, an alias local, another getter or an override that writes. Measured 2026-11-24 on a candidate of `wt/std-ms-string-rogetter` with `msc run` on C and `--target=js`; corpus `getterReadsThroughReadonlyView` prints `3 6 2 9 x,y 2 3 7` on every lane, and the refusals live in `handoff/storageMutability.ms`. A struct getter follows the same rule (`struct Pair { items: int32[]; get count(): number { return this.items.length; } }` read through `Readonly<Pair>` prints `2` on C and `--target=js`).
- `{ move: [x, y] }` hands the listed bindings to the thunk on the parent thread at the spawn site. Inside the thunk they are owned and writable; a later use in the parent is an error (`'c' was moved into a spawn thunk and cannot be used afterwards`), rebinding a `let` revives it. Entries must be plain local names. `{ timeout: ms }` is the other option; any other key is an error.
- `move x` *inside* the thunk is refused (`cannot move out of Readonly<…>`): it would reset the parent's slot from the child thread.
- A moved binding must be its **sole owner** (PARALOCK E148): a local of the enclosing function, built from a fresh value (a literal, an object/array literal, `new`, a call, `move`) and re-assigned only from fresh values, and never copied anywhere the parent can still reach before the spawn — another name, a field, a literal, a call argument, a closure, a `defer`. A parameter, a `for..of` element, or a module-level binding cannot be moved. The error names the site: `cannot move 'c': it is not the sole owner — it is bound to 'a' at 4:2; only a binding nothing else can reach may cross into the thunk (PARALOCK E148)`. Calling a method on the binding before the move is fine (`buf.push(i)`), as long as what goes in is fresh too.

**Lint E40**: `await spawn(...)` inside a loop body is a warning — spawns execute sequentially. Collect handles first, then await outside the loop.

#### AbortController — Cooperative Cancellation

ECMAScript-compatible cancellation for async and spawned work:

```typescript
const controller = new AbortController();
const signal = controller.signal;

// Check cancellation
if (signal.aborted) { /* cancelled */ }

// Abort with reason
controller.abort("timeout");

// Throw if aborted (cooperative check)
signal.throwIfAborted();  // throws AbortError if aborted

// Static factory
const preAborted = AbortSignal.abort("already done");
```

Works with spawn, async, and all Promise combinators — model-agnostic cooperative cancellation.

#### Value Boxing

Async functions returning non-pointer types (`number`, `boolean`, `int32`) require value boxing because the C runtime stores results as `void*`. The compiler automatically inserts boxing/unboxing:

```typescript
async function compute(): Promise<number> {
    return 42;  // compiler inserts msBoxDouble(42)
}

const n = await compute();  // compiler inserts msUnboxDouble(result)
```

| Type | Box Function | Unbox Function |
|------|-------------|----------------|
| `number` | `msBoxDouble` | `msUnboxDouble` |
| `boolean` | `msBoxBool` | `msUnboxBool` |
| `int32` | `msBoxInt32` | `msUnboxInt32` |

String and pointer types pass through without boxing (they are already pointer-sized).

#### Feature Parity with TypeScript/Node.js

| Feature | TypeScript | MetaScript | Notes |
|---------|-----------|------------|-------|
| `async`/`await` | Yes | Yes | State machine desugaring |
| `Promise.all` | Yes | Yes | Typed collection; corpus-gated c/orc/danger/js parity (2026-08-28) |
| `Promise.race` | Yes | Partial on C | Scalar `T` verified; `T = string` silently wrong (probed 2026-08-28) |
| `Promise.allSettled` | Yes (ES2020) | **Broken on C** | Typed use crashes (NULL result array, probed 2026-08-28); decl is `Promise<T[]>`, not the JS outcome-object shape |
| `Promise.any` | Yes (ES2021) | Partial on C | Scalar `T` verified; `T = string` silently wrong (probed 2026-08-28) |
| `Promise.resolve`/`.reject` | Yes | Yes | Pre-settled futures |
| `.then()`/`.catch()`/`.finally()` | Yes | Yes | Callback chaining |
| `new Promise(executor)` | Yes | Yes | Synchronous executor |
| `Promise.withResolvers` | Yes (ES2024) | Yes | `msFutureCreate` + `msPromiseSettle` |
| `AbortController`/`AbortSignal` | Yes | Yes | ECMAScript-compatible |
| **`Promise<Result<T,E>>`** | No | **Yes** | Typed errors, no rejection |
| **V1: throw-ban enforcement** | No | **Yes** | Compiler-enforced safety |
| **V2: unguarded await-ban** | No | **Yes** | Compiler-enforced safety |
| **`try await` composition** | No | **Yes** | Unwraps both layers |
| **Thread-safe combinators** | No | **Yes** | Atomic ops for spawn |
| **`spawn` + thread pool** | No | **Yes** | Malebolgia-style parallelism |

---

### Promise<Result<T, E>> — Typed Async Errors

`Promise<Result<T, E>>` is MetaScript's recommended pattern for async error handling. It combines the strengths of both systems:

- **Promise<T>** handles async execution (suspend/resume)
- **Result<T, E>** handles typed errors (no exceptions needed)

`Result.err(e)` is a typed value carried by a fulfilled promise. The type is **not a no-rejection
guarantee**: an awaited promise can reject and a called function can throw. Handle that separate
failure path at the boundary that owns it; a typed return annotation does not convert it into `E`.

#### Basic Usage

```typescript
async function fetchUser(id: number): Promise<Result<User, string>> {
    const resp = await httpGet(`/users/${id}`);       // OK: httpGet returns Promise<Result>
    if (resp.status !== 200) return Result.err("not found");
    return Result.ok(parseUser(resp.body));
}
```

#### Composition with `try` and `await`

The `try` operator unwraps `Result<T, E>` → `T`. The `await` keyword unwraps `Promise<T>` → `T`. Together, `try await` unwraps both layers in a single expression:

```typescript
// Two layers: Promise<Result<User, string>>
//   await unwraps: Promise<Result<User, string>> → Result<User, string>
//   try  unwraps: Result<User, string> → User (or early-returns error)
const user = try await fetchUser(42);
```

**Desugaring of `try await`:**

```typescript
// try await fetchUser(42)  desugars to:
const $tmp = await fetchUser(42);              // Promise → Result<User, string>
if (!$tmp.ok) return Result.err($tmp.error);   // propagate error
const user = $tmp.value;                        // Result → User
```

#### The `try await ... catch` Pattern

When you want a fallback value instead of propagating the error:

```typescript
// If fetchUser fails (Result.err), use defaultUser instead
const user = try await fetchUser(42) catch defaultUser;

// Equivalent to:
const $tmp = await fetchUser(42);
const user = $tmp.ok ? $tmp.value : defaultUser;
```

#### All Unwrapping Combinations

| Expression | Input Type | Output Type | On Error |
|---|---|---|---|
| `await p` | `Promise<T>` | `T` | Promise rejects → exception propagates |
| `try expr` | `Result<T,E>` | `T` | Early-returns `Result.err(e)` |
| `try expr catch fallback` | `Result<T,E>` | `T` | Uses fallback value |
| `try await p` | `Promise<Result<T,E>>` | `T` | A fulfilled `Result.err(e)` early-returns; rejection is a separate path |
| `try await p catch fallback` | `Promise<Result<T,E>>` | `T` | Result error uses the fallback; do not infer universal rejection handling from the type |

#### Checked restriction and failure channels

A direct `throw` in an async function returning `Promise<Result<T,E>>` is refused with
`throw is not allowed in a function returning Promise<Result<T,E>> — use Result.err(...) instead`.
That local restriction does not prove transitive no-throw/no-rejection behavior. A plain
`await Promise<T>` in the same context was accepted, not banned.

For example, this function can reject:

```typescript
async function rejectedInput(): Promise<int32> {
    throw new Error("operand");
}

async function wrapped(): Promise<Result<int32, string>> {
    const value = await rejectedInput();
    return Result.ok(value);
}

try {
    await wrapped();
} catch (error) {
    console.log((error as Error).message);
}
```

A second checked shape called a synchronous throwing function from the Result-returning async
body; it rejected too. Returning `Result.err("typed")` instead fulfilled with the error value.
The three paths printed `rejected operand`, `rejected callee`, `error typed` on C, JS and Raiser
using installed binary/support `56ad1fdf80f` (source tree and measurement scope in
[Advanced contracts](CONTRACTS.md#bounded-findings-not-new-features)). This is not a claim that
all callback, extern or nested-await combinations were exercised.

#### Comparison: Promise<T> vs Promise<Result<T, E>>

| Aspect | `Promise<T>` | `Promise<Result<T,E>>` |
|---|---|---|
| Error signaling | Rejection | Typed `Result.err(e)` value, plus possible rejection |
| Needs try/catch? | At the rejection-handling boundary | Also at the rejection-handling boundary; `try await` propagates typed Result errors |
| Error type known? | Not from `Promise<T>` | `E` describes Result errors, not every rejection |
| Can reject? | Yes | Yes |
| Recommended for | Fire-and-forget, side effects | All fallible async operations |

#### Real-World Example

```typescript
// Service layer — all errors are typed Results
async function createOrder(req: OrderRequest): Promise<Result<Order, OrderError>> {
    const user = try await fetchUser(req.userId);          // Promise<Result<User, OrderError>>
    const inventory = try await checkStock(req.items);     // Promise<Result<Stock, OrderError>>

    if (inventory.available < req.quantity) {
        return Result.err(OrderError.OutOfStock);
    }

    const order = try await saveOrder(user, req);          // Promise<Result<Order, OrderError>>
    return Result.ok(order);
}

// Caller — clean linear flow, no try/catch blocks
async function handleRequest(): Promise<Result<Response, string>> {
    const order = try await createOrder(request);
    return Result.ok({ status: 200, body: order });
}
```

For a fulfilled promise, `try await` unwraps the value or propagates the typed Result error.
The example does not establish that its dependencies never throw or reject.

### Actors

Actors are long-lived stateful objects that communicate via message passing. Each actor has its own mailbox and processes one message at a time — no internal locking needed.

#### Declaration

```typescript
actor Counter {
    private count: number = 0;

    // void return = SEND (fire-and-forget, enqueue and return immediately)
    increment(): void {
        this.count += 1;
    }

    // non-void return = CALL (request/reply, returns Promise<T>)
    get(): number {
        return this.count;
    }
}

const counter = new Counter();
counter.increment();                  // send: returns immediately
counter.increment();
const value = await counter.get();    // call: returns Promise<number>
```

A method that throws rejects its own CALL, before or after it suspends, so the error reaches the
`catch` around that call's `await` and no other: after `const q = v.fails();`, `await w.ping()`
gives its value and `await q` throws. A SEND whose method throws has no caller to reach: the error
is an unhandled rejection reported when the program ends, exit code 1, as for an isolated task
nobody awaits, and the actor keeps serving. Node ends the process at that rejection instead, so on
JS nothing after it runs.

Measured 2026-11-20 on rtx, C, on a candidate of main `fe5fda8aec1` carrying the change (corpus
`actorMethodThrowRejectsItsReply`, `actorSendThatThrowsIsAnUnhandledRejection`, 20 of 20 runs
each): the held call, a `Promise.all` over a suspending CALL and a failing one, and a string and
an array reply each reach their `catch`, as JS prints. The installed compiler `f4731dcbe68`
resolved a throwing CALL that does not suspend with its default value and raised the error at the
caller's next `await` (`ping threw no`, then `fails gave 0`), which aborted when that `await` was a
suspending CALL to another actor; it raised a throwing SEND at the sender's next `await` and
dropped a SEND that threw after suspending. Not checked: Windows and macOS. `Promise.allSettled`
over actor calls is not covered: it aborts on C whatever its inputs (inbox
`2026-10-17-promise-allsettled-is-typed-as-the-values-but-gives-settle-records`).

#### Actor Isolation

An actor's mutable state is only accessible from within the actor itself. External access goes through the mailbox:

```typescript
const counter = new Counter();
counter.count;                 // COMPILE ERROR: actor-isolated property
await counter.get();           // OK: goes through mailbox
```

A field marked `@nonisolated` is readable from outside without await. The
decorator is an ordinary symbol exported by `std/actor`, not a word the checker
knows by spelling, so it has to be imported — and it may be renamed on import
like any other name:

```typescript
import { nonisolated } from "std/actor";

actor Server {
    @nonisolated
    public readonly name: string = "api-1";
    private connections: number = 0;

    getConnections(): number { return this.connections; }
}

const s = new Server();
s.name;                           // OK: nonisolated, readonly
await s.getConnections();         // OK: through mailbox
```

A nonisolated field is read from other threads while the actor runs and while it stops, so the declaration must be `readonly` and of a value type: a number type, `bigint`, `boolean`, `string`, an enum, or a literal of one. Any other `@nonisolated` field is a compile error: `a nonisolated field is read from other threads, so it must be readonly and of a value type (number, bigint, boolean, string, enum)`. Each read returns an independent copy. Reading a nonisolated field of an actor that has stopped ends the program with `actor <pid> has stopped, so its nonisolated field cannot be read`.

Without the import the name resolves to nothing and the field stays isolated:
`Cannot find name 'nonisolated'`, followed by `cannot access actor field 'name'
directly — use actor methods` at the read.

Every actor has a `pid` field (int64) — its unique runtime identity, always nonisolated.

#### Transfer verbs

Actor boundaries distinguish COPY, MOVE, BORROW and SHARE. A value copy, an ownership
transfer, an awaited read-only borrow and explicit atomic sharing are different obligations;
`isSendable` in `src/checker/sendable.ms` owns their classification. Readonly fields do not
turn an ordinary reference into an `Arc<T>` or establish exclusive ownership.

A checked contrast used `interface Config { readonly port: int32; }` with a local const
instance: passing it to a void actor SEND was refused with
`fire-and-forget actor call would share a plain reference across threads`; passing it to an
immediately awaited value-returning CALL passed `msc check` on installed binary/support
`56ad1fdf80f`. This checks the SEND/CALL distinction, not native retention or every actor
argument shape. Use the [authoring recipes](LANG-PREFERENCE.md#9-one-awaitable-surface-three-execution-tools)
and [boundary obligations](CONTRACTS.md), not a blanket “readonly means shareable” rule.

The parameter that receives an awaited borrow is a read-only view for the call and does not
outlive it; the caller may read what it lent while the actor runs. Checked 2026-11-19 on a
candidate of main `8912c128b37` carrying this rule (guards `actorLentParamRejects` and
`actorLentParamReadsRun`, C and JS, on rtx and m1m): `msc check` refuses, naming the method,
the parameter and the site, a method that

- writes through it: `b.n = …`, `a.push(…)`, a helper, a method of the lent object or a
  callback that does (`writes through its parameter 'b'`);
- keeps it: a field, a helper's store into the actor's container, a fresh container or a
  spread the actor then keeps, a stored closure that reads it (`keeps its parameter 'b'`);
- leaves code running that still reads it: a timer, a `.then`, an async call it does not await.

It accepts a method that reads the parameter, hands it to a helper that writes only what the
actor owns, puts it in a container that dies with the call, awaits an async helper that reads
it, and lends it on to another actor in a CALL it awaits. The fix the error names is `move`
at the call, a copy of the scalars the actor needs, or a reply the caller stores. Not checked:
the accepted program on Windows (d87 showed the refusals only), and the repos that use actors.

While an actor lends a reference, its own other work waits: timers and callbacks its other
methods started, and new messages. What the lending method call itself started still runs, so
a timeout it arms beside the lend fires. The lend is a spawn that captures a reference, or a
CALL with a result that passes one without `move`, awaited where it is written or through a
held promise; it ends when the method resumes past that await. Measured 2026-11-19 on rtx, C,
on a candidate of main `93a3c7491db` carrying the hold (corpus
`actorLendHoldsJobsOnEveryAwaitedForm`): a 1 ms interval that bumps the lent field moved it by
0 during a spawn, a spawn with a string result, an all over two spawns and a CALL, in 10 of
10 runs, against 14, 1, 23 and 14 on the compiler before, and ticked again afterwards; during
a spawn that captures no reference and a CALL whose reference is moved it kept ticking. The
held-promise CALL is the program's `held` row: 0 on a candidate that also returns what such a
call lends (next paragraph), 14 on the compiler before. Not the same on JS: its actors have no
such hold, and the same program prints nonzero there
(inbox `2026-11-19-js-an-actor-lend-does-not-hold-its-timers`).

A method that keeps what its CALL lends across an `await`, the parameter itself or a value read
from it by a field or element path, holds it as a view: the actor takes no count on it and roots
nothing, so the caller frees it later without an owner fault. A value read from the actor's own
state is still counted across the `await`, because the actor's timers may change that state
meanwhile. Measured 2026-11-20 on rtx, C, on a candidate of main `de1c9363674` carrying the change
(corpus `actorLentArgumentKeptAcrossAnAwait`, a cyclic graph): the element, the parameter and a
two-step path print their values and the program ends, 20 of 20 runs, clean under ASan and TSan;
the installed compiler `f4731dcbe68` aborted at exit with `M1 owner violation at free`. Not covered:
an async function the method awaits that keeps the view across its own `await` still counts it
(inbox `2026-11-20-a-view-an-actor-lends-to-an-async-callee-is-counted-in-the-callees-frame`).
Not checked: Windows and macOS.

What a CALL lends stays alive until its reply reaches the caller, and is released there once:
the reply holds a count on each reference argument from the call until then, whether the
caller awaits it where it is written, later, in a `Promise.all`, after leaving the scope that
made the call, or never gets a result because the receiver threw or had stopped. Measured
2026-11-19 on rtx, C, on a candidate of main `76dc675460e` carrying the change (corpus
`actorCallArgReleased`, `onDestroy` counted after each form): each form destroyed its object by
the next line, 22 objects over 22 rows, identical in 20 of 20 runs and clean under ASan and
TSan; the installed compiler `eb182f146fe` destroyed none of the 16 objects of the forms not
awaited where written. Not checked: Windows and macOS, and what the count pair costs a call.

A block that binds the promise of a lending CALL leaves only after the reply: a `return`, a
throw from a callee, a `break` or a `continue` between the call and its `await` waits for the
reply first, so the caller of that block cannot write what the actor still reads. The promise
has to sit where the block's exit can find it: bound with `const`, awaited where it is
written, or an element of a `Promise.all` list awaited at the top of a statement; a list
awaited inside a larger expression is refused
(`the promise of 'see' is kept where this scope's exit cannot join it`), and the fix is to bind
the awaited value to a `const` first.

A block that binds the promise of a call lending to a spawn and does not await it, pushing it to
an outer array instead, leaves at once; the function's exit joins that promise, so calls started
in a loop overlap (corpus `spawnJoinsAtEveryBlockExit`, last row `true`; the compiler of
`3bfb2e1d6fa` waited at the end of each iteration and printed `false`, this Mac, 2 of 2).

```ts
async function leavesEarly(w: Tally, st: State): Promise<int32> {
	const p = w.slow(st, st.count);
	if (st.count >= 0) return -1; // waits for the reply of slow, then returns -1
	return await p;
}
```

Measured 2026-11-20 on rtx, C, on a candidate of main `946f79a5a9b` carrying the change (corpus
`actorCallLendJoinsAtEveryExit`: the actor records how much its lent object changed against the
count the caller passed with the call, and the caller adds 5 as soon as the block has left): 0
for an early return, a throw between, the lent object returned, a break and a continue, where
the installed compiler `042e4d5e23e` printed 5 for each. Not the same on JS, which joins nothing
at a scope exit (inbox `2026-11-20-js-a-scope-that-binds-a-lending-actor-call-leaves-before-its-reply`).
Not checked: Windows and macOS; a `Promise.all` another input fails first, which aborts today
(inbox `2026-11-19-promise-all-over-a-lending-actor-call-and-a-failing-one-aborts`); module-level
statements outside a block.

#### A thread-local module let

`@threadLocal let name: T;` at module level is one copy per thread, zero when the thread starts.
It is not module state that crosses threads, so a spawned task or an actor may read and write it,
directly or through a function it calls, where a plain module `let` is refused
(`uses module-level 'hits'`).

```ts
struct Seen { last: int32; writes: int32; }
@threadLocal let current: int32;
@threadLocal let seen: Seen;
```

What a task reads there depends on the thread that runs it, and that is not always a worker: a
thread waiting on its tasks runs some of them itself. Twelve spawned tasks that print their thread
and the value they find before writing their own id, with the main thread's copy set to 99 first
(m1m, macOS arm64, `--danger`): ten ran on the main thread and found `99`, then each other's id;
the two on worker threads found `0`, and each thread printed its own address for the variable. So
keep state there whose result does not depend on the thread: a generator's state, a cache, a
scratch buffer's address. A value written and read back inside one task is that task's own,
because a task without an `await` stays on one thread (`same 1` on all twelve).

It may be exported: another module reads it through its import, each thread reading its own copy,
and only the declaring module assigns it, as with any imported `let`. On the JS target and in the
Raiser there is one thread, so the declaration is a module `let` and a program whose result does
not depend on the thread prints the same on every backend.

`@threadLocal extern let errno: int32;` says that a C variable is one the C side keeps per thread.
The compiler declares nothing for it, as for any `extern let`: the header spells the name, a macro
included. The decorator carries what the header cannot tell the checker, so a spawned task or an
actor may read and write the variable, where a plain `extern let` is refused
(`mutable variable 'errno' cannot be captured by spawn`). It is the author's word about the C side:
on a C variable that every thread shares, it lets tasks write that variable without a lock.

Written once over a declaration list, `@threadLocal let a: int32, b: int32;` makes every variable
in it thread-local, as `export` and `static` reach every declarator; until 2026-11-28 it reached
only `a` and left `b` a plain module `let` without a word (corpus
`threadLocalListMarksEveryVariable`: 64 tasks write and read back both, `tasks 64 kept 64` on c,
danger, js, esm, the Raiser and SAN on m1m; the installed `91f039d23c1` refuses it, `uses
module-level 'last'`).

Refused at the declaration, each with a message that names the case: an initializer (it would run on
the main thread only), `const` and `extern const`, an argument, a function or a local declaration,
and a type that is not plain data. The type rule is forced: nothing destroys a thread-local value when its thread ends,
and a thread that ends hands its memory region to the next thread instead of freeing it, so a
string, an array or a class held there would never be freed. Hold numbers, booleans, enums, `Ptr<T>`
or a struct of those.

Under `--hcr` the variable has no storage in its module's image, because a reload replaces the
image: the reload engine keeps a slot per thread, zero on the thread's first use and freed when the
thread ends. Each thread's value survives a reload as a module `let`'s does, another module reads
the same slot through its import, and a reload that changes the variable's type is rejected while
a loaded module still binds the old one.

Measured 2026-11-19 on candidates of `wt/std-ms-string`, rtx (Linux x86-64) and m1m (macOS arm64):
pipeline `src/test/c/threadLocalEmit.ms` 10 of 10 on m1m (9 of 9 on rtx before the export and JS
cases were added); corpus `threadLocalKeepsEachThreadsValue` (64 tasks write their id into an
exported and a private thread-local, work, and read both back: `tasks 64 kept 64`) passes on c,
danger, js, esm and the Raiser with identical output and under SAN on m1m, and does not build on
the installed `eb182f146fe`; on macOS the variable sits in `(__DATA,__thread_vars)`. The hcr case
`hcrThreadLocal` (16 tasks each set an exported thread-local, add to it and read it back, before a
reload and through the reloaded module: `tasks: 16` both times; the main thread's `8` reads `9`
after the reload, from the reloaded module and across the import; a reload that makes it `int64` is
`rejected` naming the binding) passes on macOS arm64 and on d87 (Windows x64), there on a candidate
that also renames the `__in` local of `runtime/core/checkedArith.h`, without which no `--hcr` build
compiles on Windows; the same d87 candidate passes the pipeline test 10 of 10 and the corpus
program on c, danger, js and esm. Not verified: `--hcr` on Linux (no Linux host took a job when
this was measured), the Raiser and SAN cells on Windows, Android and iOS, and a thread the runtime
did not start.

The extern form, measured 2026-11-19 on candidates of `wt/std-ms-string` over main `aa6ba2ee3c6`:
corpus `threadLocalExternLetIsItsThreadsErrno` (64 tasks each write their code to `errno` through a
`.cms` module, work, and read it back: `tasks 64 kept 64`) passes on c and danger with identical
output and under SAN on rtx (Linux x86-64), this Mac (macOS arm64) and d87 (Windows x64), where
`errno` is three different macros; its emitted C reads `(errno = id_p0)` under `#include "errno.h"`
with no declaration of the name. The candidate before the change refuses the program twice
(`@threadLocal applies to a module-level let`, `mutable variable 'errno' cannot be captured by
spawn`). Pipeline `src/test/c/threadLocalEmit.ms` 14 of 14 on rtx and d87. Under `--hcr` the same
module emits the same `errno` lines and no slot (emitted C read on the Mac, the program not run
through a reload). Not verified: a C variable that is not thread-local declared so, Android and iOS.

#### A local left unwritten

`@noInit let name: T;` inside a function declares a local with no zero store, for a buffer the function
fills itself. It takes no initializer and holds only numbers, booleans, enums, `Ptr<T>` or a struct or
sized array of those; a type that owns memory or runs a hook (`string`, a class) is refused, because it
could be released before its first store. The read-before-assigned check treats the name as written.

```ts
@noInit let buf: uint8[128];
```

The C for `use` above holds `msSizedArray_uint8_t_128 buf_1_;`, where the same `let` without the
decorator holds `buf_1_ = (msSizedArray_uint8_t_128){0};`. Pipeline `src/test/c/noInitLocalEmit.ms`
4 of 4 on rtx (Linux x86-64); the installed compiler refuses the decorator
(`Decorators are not valid here`). Not verified: the JS backend, Windows and macOS, and the
speed of a consumer (lane POOL's edge local, lane HCR's copy buffer).

#### An exported C name

`@exportName("cName")` on a module-level function or `let` gives its C definition that name, so C
code linked into the program calls the function, or reads and writes the variable, by it. The bare
form `@exportName` keeps the declared name. On a `@threadLocal let` the name stays one copy per
thread, so C declares it `extern _Thread_local`.

A function that returns a struct returns it by value, the prototype C code declares for it
(`Pair makePair(int32_t kind)`), and so does an `extern function`, whether C or an exported
function defines it. A function value returns a struct through the caller's result slot,
so naming such a function as a value is refused (`an @exportName or extern function returns 'Pair' by
value, as C declares it, …; pass a lambda that calls it`).

```ts
@exportName("appTally") export let tally: int32 = 5;
@threadLocal @exportName("appMark") export let mark: int32;
```

The declaring module emits `int32_t appTally = (int32_t)5;` and `MS_THREAD_LOCAL int32_t appMark;`
(each prefixed `MS_LIB_EXPORT`, which exports it from a library build and is empty otherwise; std
modules leave it off), and a module that imports them declares `extern int32_t appTally;` and
`extern MS_THREAD_LOCAL int32_t appMark;`. A computed initializer runs in the module's init under the
same name. On JS the declaration and every reader take the name too, as for a function.

On a module-level `struct` the same attribute names its C type: `@exportName("corpusExportedPair") export struct Pair { tag: uint8; big: int64; }` emits `typedef struct corpusExportedPair corpusExportedPair;` and one definition with the fields in declaration order under their own names, in every module that uses the type, so C code that declares the same layout by that name reads and writes the same bytes. Refused at the declaration, each naming the case: a generic struct, an extern struct (a header defines its layout), a field C would rename (`register`), a class, interface or local struct, and a C name another `@exportName` struct, function or let also takes (reported by the codegen of the struct's module). A name a C header defines is refused by the C toolchain instead. A kept C header must not define the same type name in a unit that includes emitted C, so a type whose layout kept C reads stays an `extern struct` over its header.

On a module-level `const` of static data (numbers, booleans, strings, and structs or sized arrays of them written as a
literal, and in a struct field a plain function pointer or `CFunction<F> | null` given as a function name or `null`, or a `cstring` given as a string literal) the
name is a C `const` definition with a braced initializer: `@exportName("corpusInfoTable") const info: corpusInfo = { weight: 7, hook: triple, other: triple, big: 5000000000 };`
emits `MS_LIB_EXPORT const corpusInfo corpusInfoTable = { .weight = 7, .hook = triple__…, … };` and a reader in another
module declares it `extern const`. When the type is a header's struct, C declares the same symbol with its own
`extern const` and the two agree (corpus `exportedConst`, c and danger). A sized array is the one place an exported
const is a plain C array, `const T name[N] = { … };` with `extern const T name[N];` in every reader, so a header's own
`extern const corpusRow corpusRows[3];` agrees with it; MetaScript reads it through a cast to the sized-array struct
that has the same bytes. A `cstring` field takes a string literal and is written as the C literal (`.name = "Error"`).
A header's macro or enum constant, declared `extern const NAME: T` with no definition, is written in the initializer by its C name, alone or as an `|` of such names (`flags: FLAG_A | FLAG_B` emits `.flags = (FLAG_A | FLAG_B)`).
A const whose value is computed is refused
(`@exportName on the const 'doubled' needs data a C definition can hold`), where `let` runs it at start.

Over a declaration list the bare form names every variable after itself, and a given name is
refused, because one C symbol cannot name two variables (`@exportName names one C symbol, and this
let declares 'b' beside another variable`).

Refused at the declaration, each with a message that names the case: a `const` (its readers use
the value itself, so a C write would not reach them), an `extern let` or `extern const` (it binds a
C name: write `from "c_name"`), a local declaration, more than one argument or one that is not a
string literal, and on a `@threadLocal` an initializer. Not checked by the compiler, and refused by
the C toolchain instead: two declarations with one C name (`ld.lld: error: duplicate symbol:
probeDupName`), a name the runtime defines (`duplicate symbol: msErr`, or `redefinition of 'msErr'
with a different type` when the types differ), and a name a header defines as a macro (`illegal
initializer` for `errno`).

Under `--hcr` a `let` of a reloadable module has no storage in its image: the reload engine keeps
its slot under the export name, so MetaScript readers keep it across a reload, and C code in the
image cannot link to the name. A std module's let that the runtime's C reads is outside the HCR core
image unless an `@compilerFunc` extern of that module pulls it in, because the core group is chosen
by those function bindings only (`hcrCoreModules`, `collectCFunctionNames` in
`src/compiler/compile.ms`); not measured.

Measured 2026-11-28 on candidates of `wt/std-ms-string-exportvar` over main `95e4cbb9a43`: pipeline
`src/test/c/exportedModuleLetEmit.ms` 6 of 6 on rtx (Linux x86-64), 0 of 6 with the source before
the change; `src/test/lang/exportSymbols.ms` 2 of 2 (an `extern let` of the C name reads and writes
the same storage); corpus `exportedModuleLet` (a C file reads `tally` and a computed `doubled`, adds
to `tally`, and 64 tasks each write their id through the module and read it back through C, then the
reverse: `tasks 64 kept 64`) passes on c, danger, js, esm and the Raiser with identical output and
under SAN on m1m (macOS arm64), and does not build on the installed `2146a812ad9`; guard
`libraryExportsOnlyItsApi` (a library exports `guardLibraryTally`, a host reads 9 through ctypes, and
a plain exported let stays hidden) passes on rtx and fails to build on `2146a812ad9`; hcr
`hcrThreadLocalExported` (the `hcrThreadLocal` fixture with the variable exported as `hcrTlsHits`:
values kept across a reload, a type change rejected naming `logic::hcrTlsHits`) and `hcrThreadLocal`
pass on m1m and on d87 (Windows x64), where the pipeline test, the lang test and the corpus program
(c, danger, js, esm, Raiser) pass too and the three toolchain refusals read the same. Not verified: a library build on Windows, an exported thread-local in a library build on any
platform, Android and iOS, and the HCR core-image case above.

#### An immutable module const is shared (SHARE without atomics)

A module const the checker judges immutable is one object every thread sees: an actor may keep it in
a field, a task may store it and return a value reached from it, and `===` holds across threads. No
copy is made and no count becomes atomic.

```ts
class Node { next: Node | null = null; }
function chain(): Node { const a = new Node(); a.next = new Node(); return a; }
const EMPTY: Readonly<Node> = chain();             // built in its own initializer: shared

actor Tree {
	head: Readonly<Node> | null = null;
	reset(): void { this.head = EMPTY; }           // kept by the actor
	isEmpty(): boolean { return this.head === EMPTY; }
}
const next = spawn((): Readonly<Node> | null => EMPTY.next);
console.log((await next) === EMPTY.next);          // true
```

What qualifies: a `const` that is deep `Readonly` and built by its own initializer (a `new`, a
literal, a call returning a fresh value), or whose type the const rule keeps unwritable, and whose
shape is a class handle (`Readonly<C>`, `Readonly<C> | null`), a `Readonly` struct, a const-frozen
struct that carries a count, or a `Sendable` function (`isImmortalModuleConst`,
`src/checker/effects.ms`). The slot that receives it is typed `Readonly<…>` or `Sendable<…>`.

What stays refused:

- A `Readonly` alias of mutable module state is not immutable: `const SHARED = new Node();
  const ALIAS: Readonly<Node> = SHARED;` stored by an actor or a task is `uses module-level 'ALIAS'`
  (`module state crosses threads only as …`).
- A C extern still never receives it, directly or through a parameter bound to it:
  `C may count or write what it receives there …`. The generic array primitives `push`, `pop` and
  `capacity` move elements as bytes and are allowed on an array that holds it.
- A const of a union of classes or of a generic struct instance keeps the store refusal
  (`stores the module const '…'`).

Why it is safe without atomics: right after its initializer, before any task can start, the
const's whole graph is marked immortal (its count holds a halfway value). Every count op that can
reach it is the Ro flavor chosen by the use type (`Readonly<T>`, `Sendable<F>`), which skips an
immortal header with one compare; every other op emits the C it emitted before. One exit phase
after all module deinits destroys each marked graph once. The rule is ULTRALOCK V0/V7. Prior art
for the immortal count is CPython PEP 683 and Swift; Nim counts a shared global with
`--mm:atomicArc` instead, which costs every op of every program.

Measured on rtx with a candidate of tree `c4572c9cd630e0773033b1c7474eab266d2f3296`: corpus
`immortalConstStoredInHolders` and `immortalConstSharedAcrossThreads` (eight actors and a spawn,
stdout `8 104 true` / `done`) pass on C, danger, JS and ESM, and under ASan with the DRC ledger,
whose oracle aborts on any plain count op on an immortal header; guard
`immortalConstSharedRaceFree` is clean under TSan. Cost, measured when the Ro flavor first landed
on this arc (an earlier tree, `MS_DRC_STAT`): msc compiling itself flavors 1.07M of 3,099.8M RC
ops (0.035%). Not verified: Windows, and an awaited actor CALL that hands the const to a receiver
which keeps it. Known red: on the Raiser target a spawn whose result is a
value reached from the const is over-released at exit (`object cell … is not a live cell`, about
one run in two), because the thunk returns the view uncounted while the task protocol treats a
result as owned.

#### Atomic&lt;T&gt; — an atomic cell (`std/atomic`)

```typescript
import { Atomic, MemoryOrder } from "std/atomic";

let hits = Atomic.create<int32>(0);
hits.fetchAdd(1 as int32);
let seen = 1 as int32;
const won = hits.compareExchange(seen, 9 as int32, MemoryOrder.AcquireRelease);
console.log(hits.load(), won, seen); // 9 true 1
```

`Atomic<T>` is a struct with one private field, `value` (`hits.value` and the literal `{ value: 0 }` outside `std/atomic` are `'value' is a private field of 'Atomic'`), built with the static extension `Atomic.create<T>(value)`. The field is the C11 `_Atomic` type of `T`'s width on
C and a plain `T` on JS and the Raiser (one thread). Operations are extension functions, each with a
memory order that defaults to `MemoryOrder.SequentiallyConsistent`: `load`, `store`, `exchange`, `compareExchange`
and `compareExchangeWeak` for every `T`, and `fetchAdd`, `fetchSub`, `fetchAnd`, `fetchOr`, `fetchXor`
for the integers. A compare-exchange takes either a success and a failure order or one order whose
failure order is derived (`compareExchangeFailureOrder`: `Release` becomes `Relaxed`, `AcquireRelease`
becomes `Acquire`, any other stays). `T` is `int8` to `int64`, `uint8` to `uint64`, `boolean`, `Ptr<U>` or `Ptr<U> | null` for any `U`; a pointer cell is the field `void* _Atomic value;` and takes `load` (returning the typed `Ptr<U>`), `store`, `exchange`, `compareExchange` and `compareExchangeWeak` (no `fetch*`). A compare-exchange on C holds `expected` in a `Ptr<void>` slot for the call and converts the observed address back into `expected`. Any
other `T` is refused where `Atomic<T>` is written (`Type 'string' does not satisfy constraint
'"Atomic<T> takes an integer, a boolean or a raw address (a Ptr<U>, with or without null)"'`, and the same for `number`; an enum gets
`... not an enum`, because an enum would pick the `int32` cell and its compare-exchange would pass a
narrower `expected` pointer, which C refuses late). `MemoryOrder` is an ordinary enum (`Relaxed`, `Consume`, `Acquire`, `Release`, `AcquireRelease`,
`SequentiallyConsistent`); on C a private `@inline` routine maps each member to the C11 constant by
name, so a constant order reaches the C compiler as the bare `*_explicit` call (`--danger` emits
`return atomic_load_explicit(..., __call_N_)` fed by `lower(order)`; clang -O2 on that function
with `MemoryOrder.Acquire` assembles to `ldapr w0, [x8]`, measured on m1m arm64). On JS and the
Raiser the order is ignored. `fetchAdd` and `fetchSub` wrap at the width of `T` on every backend, as
C11 does: `int32` 2147483647 plus 1 is -2147483648, `uint8` 255 plus 1 is 0, `uint64` 2^64-1 plus 2
is 1, and the subtractions return to the start. A local cell needs an
initializer (`Atomic.create<int32>(0)`, `Atomic.create<boolean>(false)`), because a `ref` receiver counts as a read.

A cell is not copyable: its `onCopy` is declared `@error("…")`, a std-only decorator that marks the copy unavailable, so the analyzer refuses each copy that is not a last use and prints the declared reason (`cannot copy 'a': 'Atomic<int32>' cannot be copied — an Atomic<T> is one cell that threads share …`). A struct holding a cell is refused the same way (`'Holder' holds a value of 'Atomic<int32>', and …`). A `ref` parameter, `Atomic.create` in a literal and a last use stay accepted. The JS backend runs no analyzer, so it accepts the copy.

A module `let` of `Atomic<T>` is shared across threads without a lock when it is used only as the receiver of its operations, from a `spawn` thunk, a routine a thunk calls, an actor handler or a `Sendable` function. The cell type is the struct marked `@builtin("AtomicCell")`; the exemption is the receiver of a routine declared in `std/atomic` whose first parameter is the cell, and nothing else. Every other use from code another thread runs is refused with `module state crosses threads only as a const value, a Locked<T> or an Arc<T>, or an Atomic<T> used through its operations`: a whole-cell write, a copy, a field read, a cell inside a struct (`w.c.fetchAdd(1)`), and a plain `let n: int32`, which stays refused like every other mutable module `let`. Measured 2026-12-07 on a rtx Linux candidate: `src/test/c/atomicCellGate.ms` 3 pass (the old compiler 0 of 3), corpus `atomicCellAcrossThreads` (4 threads of 100000 `fetchAdd` print `400000|true`) 6 pass on c, danger, js, esm, raiser and parity, the same program built `--sanitize=thread --cc=clang` printed `400000|true` three times with no ThreadSanitizer report, and `hcrAtomicCell` keeps the count across a reload (`401`, then `402` after reload, then `802` after 400 more from four threads). A pointer cell, measured 2026-12-09 on a rtx Linux candidate (self-host g2 == g3): `src/test/lang/atomicCell.ms` 15 pass on C and on `--target=js`, `src/test/c/atomicCellEmit.ms` 4 pass (the old compiler 3 of 4: `void* value;`, no `_Atomic`), `src/test/c/atomicCellGate.ms` 4 pass (a pointer cell used from a spawn was refused as `Readonly<Atomic<Ptr<void> | null>>` until `createReadonlyView` left a cell alone), corpus `atomicCellPointerSwap` with `atomicCellAcrossThreads` 8 pass and 3 on the raiser and 1 under SAN, the same program built `--sanitize=thread --cc=clang` printed `400000|true` three times with no ThreadSanitizer report, and `hcrAtomicCell` ok. A typed `Ptr<U>` cell, measured 2026-12-09 on the same host: `src/test/lang/atomicCell.ms` 16 pass on C and on `--target=js` (a `Ptr<PtrNode> | null` cell and a `Ptr<PtrNode>` cell load, store, exchange and compare-exchange with `expected` written back typed on a failure); on C before the slot the compare-exchange was `incompatible pointer types passing 'PtrNode ** ' to parameter of type 'void **'`. Not measured: macOS, an enum `T`.

Measured 2026-12-06 on m1m (macOS arm64) with a tree whose std holds the module: lang tests
`atomicCell` (12 pass: every operation on `int32`, `uint64`, `boolean`, a failing and a succeeding
compare-exchange, the derived failure order, the other widths), `src/test/c/atomicCellEmit.ms` (3
pass: `--danger` emits `_Atomic int32_t value;`, `return atomic_load_explicit((&((*a_p0).value)),
__call_6_1_);` and a `static inline memory_order lower__…`), and corpus `atomicCellOperations` (c, danger, js, esm,
raiser identical, with the wrap lines `2147483647|-2147483648|-2147483648|2147483647`, `255|0|0|255` and `18446744073709551615|1|1|18446744073709551615`; the SAN lane, ASan with the DRC ledger, passes). The private cell, `create` and the unavailable copy were measured 2026-12-07 on a rtx Linux candidate: lang `atomicCell` 12 pass on C and `--target=js`, `atomicCellEmit` 3 pass, corpus `atomicCellOperations` 6 pass (c, danger, js, esm, raiser, parity), and `src/test/c/atomicCopyRefused.ms` 8 pass (a plain `let`, a holder literal, a holder copy and a module `let` refused on C and the Raiser; the old compiler passed 2 of 8). Not covered, each measured to fail
or not tried:

- **A raw `_Atomic` field of an `extern struct`.** `atomic_load_explicit<int32>(view.n, order)` with
  `n: Cell<int32>` is `Argument type mismatch in 'atomic_load_explicit' arg 0: got AtomicInt32,
  expected ref <kind:Conditional>`; the operations take only `Atomic<T>`.
- `AtomicFlag` and the fences are not ported.

#### Spawn Inside Actors

Actors can spawn parallel work internally. Safety rules prevent data races:

```ms
actor Worker {
    private data: number[] = [];

    compute(): number {
        // OK: read-only field borrow in spawn thunk
        const h = spawn(() => {
            let sum: number = 0;
            for (const v of this.data) sum = sum + v;
            return sum;
        });
        return await h;
    }
}
```

The compiler enforces two safety rules (PARALOCK S1/S3):

```ms
actor Unsafe {
    private state: number = 0;

    bad(): void {
        spawn(() => {
            this.state = 42;     // COMPILE ERROR (S3): cannot mutate actor field in spawn
        });
        spawn(() => {
            const ref = this;    // COMPILE ERROR (S1): cannot capture bare 'this'
        });
    }
}
```

Actors also support cooperative suspension — async actor methods (`CALL` pattern) suspend the actor while awaiting an internal future, freeing the scheduler to process other actors' mailboxes.

The suspended actor's own mailbox waits: a send or CALL that reaches it while one of its methods awaits runs after that method has finished, so the actor's fields stay as the method left them across its await (measured 2026-10-20 on C and JS: an awaited CALL and a timer in corpus `actorCallsIntoASuspendedActorWaitForIt`, a spawn in corpus 1113). A mailbox is unbounded and a send never pauses its sender; a sender that awaits a CALL to its receiver after each burst has at most one burst queued there (measured 2026-10-20 on C: 1M sends to a busy actor peaked at 33.7 MB, and at 2.2 MB with a CALL after every 200).

#### Supervision (Erlang OTP)

Supervisors monitor child actors and restart them on failure:

```typescript
import { Supervisor, RestartStrategy, RestartType, ShutdownKind } from "std/actor/supervisor";

const sup = new Supervisor(RestartStrategy.OneForOne, 3, 5);

sup.addChild({
    name: "database",
    start: () => new DatabaseActor(connectionString),
    restart: RestartType.Permanent,
    shutdown: ShutdownKind.Timeout,
    shutdownMs: 5000,
});

sup.start();
```

Three restart strategies: `OneForOne` (only crashed child), `OneForAll` (all restart), `RestForOne` (crashed + later children).

Per-child shutdown protocol: `BrutalKill` (immediate), `Timeout` (graceful then force), `Infinity` (wait forever).

Dynamic child management at runtime: `startChild`, `terminateChild`, `deleteChild`, `restartChild`, `countChildren`.

`DynSupervisor` is the pool variant (all children use the same spec, dynamic add/remove).

#### Links and Monitors

```typescript
import { link, unlink, monitor, demonitor } from "std/actor";

// Link: bidirectional — if either dies, both die
link(actorA.pid, actorB.pid);

// Monitor: unidirectional — watcher receives DOWN message when target dies
const ref = monitor(watcher.pid, target.pid);
```

Actors can trap exit signals by defining an `onExit` handler:

```typescript
actor Watcher {
    onExit(childPid: int64, reason: ExitReason): void {
        console.log(`child ${childPid} died: ${reason}`);
    }
}
```

#### Lifecycle Hooks

```typescript
actor MyActor {
    onTerminate(reason: ExitReason): void { }    // called before destruction
    onExit(pid: int64, reason: ExitReason): void { }  // linked actor died
    onDown(ref: number, pid: int64, reason: ExitReason): void { }  // monitored actor died
    onIdle(): void { }                            // no messages for N ms
}
```

Enable idle timeout: `setIdleTimeout(this.pid, 5000)` — fires `onIdle` after 5 seconds without a received message, repeatedly until `setIdleTimeout(this.pid, 0)`. An actor with `onExit` traps exits by default.

`onTerminate` runs while the actor is destroyed, so it may not `await`, `spawn` or call a function value (a compile error naming the call). `onExit`, `onDown` and `onIdle` are visits of the actor's own mailbox and follow an actor method's rules: they may `await` (the actor stays frozen through it and a message sent meanwhile runs after it), `spawn` and call a function value. Measured on C, `--danger` and JS/esm (corpus `actorHooksRunAsMailboxVisits`: `exit hook awaited and restarted: restarts=1 replaced=true`, `down hook called a function value: last=killed downs=1`, `idle hook awaited: ticks=1`, `idle while messages kept coming: 0`, `idle after they stopped: 1`); the Raiser VM keeps links, traps, monitors and idle inert. JS polls the idle time at a quarter of the timeout, so `onIdle` there comes up to a quarter later than on C. Not measured: Windows and macOS, a hook that throws.

Program exit stops every actor still alive with `ExitReason.Shutdown`, so its `onTerminate` runs after the entry module's last line; a method suspended at that moment finishes first. When a suspended method waits on something nothing can settle, it never finishes: if its actor has an `onTerminate`, the program prints a warning naming the actor and exits 13, and if it has none, the program ends with its own exit code, as an unsettled promise does on Node. `process.exit()` skips these stops. `ExitReason` is `Normal`, `Shutdown`, `Killed` or `Abnormal` on every backend; `Killed` skips `onTerminate`. Measured on C, `--danger` and JS (corpus `actorExitStop*`); the Raiser VM has no actors.

#### Name Registry

```typescript
import { registerName, whereis, unregister } from "std/actor";

registerName(actor.pid, "database");    // returns true on success
const pid = whereis("database");        // returns pid or 0
unregister("database");                 // auto-unregisters on actor death
```

#### Constructor

A constructor argument crosses to the actor like a method argument and passes the same send check: a plain function inside it, or a plain reference the creator keeps, is refused at `new`, while a moved reference and a scalar cross (guard `actorCtorArgRejects`, measured 2026-10-31 with msc c9670868a).

Actor constructors run after the actor's pid is wired, so `this.pid` is available:

```typescript
actor Worker {
    constructor(name: string) {
        registerName(this.pid, name);   // OK: pid is valid here
    }
}
```

### Decorators & Directives

Both use `@` syntax. Semicolon disambiguates:
- **Decorator** = `@name(...) decl` — attaches to next declaration
- **Directive** = `@name(...);` — standalone statement (ends with `;`)

#### Decorators (attach to declarations)

```typescript
// Compiler intrinsic — builtinLower rewrites AST inline
// Can emit anything: field access, operators, multi-statement patterns
@builtin("LengthStr")
export function len(s: string): number;
// len(s) → ms_string_length(s)  (or future: s->len)

// Decorators can be used on extern declarations to trigger compiler magic
@builtin("msResultOk")
extern function ok<T>(val: T): Result<T, any>;
```

| Decorator | Applies To | Purpose | Status |
|-----------|-----------|---------|--------|
| `@builtin("Name")` | function, method | Compiler intrinsic (inline codegen, no function call) | DONE (stub) |
| `@compilerFunc` | extern function, or a std function with a body | The compiler may synthesize calls to this routine; its declaration is where they read their signature. With a body and `@inline`, each unit that holds a synthesized call gets its own `static inline` copy under a module-qualified C name, so no C name is exported (`msCheckRangeExactI32` in `std/core/system/index.ms`) | extern: DONE (2026-09-18); with body and `@inline`: Verified on C (macOS arm64, Linux x86-64), JS and the Raiser for `msCheckRangeExactI32`, 2026-12-01 |
| `@throws` | extern function | The routine raises by setting the runtime error flag instead of returning | DONE (2026-09-18) |
| `@delegate` | body-less function, distinct type | Reuse the base function's implementation or expose the base's fields; see [Delegating a distinct](#delegating-a-distinct) | Verified on C and JS (2026-09-30) |
| `@beforeReload` / `@afterReload` | module-level `(): void` function | Hot-reload lifecycle handler, run by `std/hcr` around a reload under `--hcr` ("Hot Code Reload" below) | DONE on Windows x64 and Linux x64 (`hcrEngine`, 2026-09-27) |
| `@comptime` | block, function | Evaluate a block, or every call of the function, while compiling; see [docs/LANG-METAPROGRAMMING.md](LANG-METAPROGRAMMING.md) "`@comptime` functions" | Verified on C and JS (2026-10-03) |
| `@emit("...")` | statement | Inline raw C/JS code into output | PLANNED |
| `@inline` | module-level function, extension, operator, or a method, accessor, constructor or static method of a class | C gives every module that calls the routine its own `static inline` copy, so the C compiler can inline it without LTO; see [`@inline`](#inline) | Verified on C, JS and Raiser (2026-10-05; constructor and static method 2026-11-06; of a generic class 2026-11-08; instance method and accessor 2026-11-28) |
| `@exportName("cName")` | module-level function with a body, module-level `let` (a `@threadLocal` one included), module-level `const` of static data, module-level non-generic `struct` | The C definition takes that name instead of the module-qualified one, with external linkage, and every reference in another module uses it; the bare form keeps the declared name; in a library build (`--app=lib`) a project module's symbol is exported; on a struct the C type takes that name verbatim, with its fields named as written, see [An exported C name](#an-exported-c-name) | let: Verified on C (Linux, macOS, Windows), JS, ESM and the Raiser (2026-11-28); struct: Verified on C (corpus `exportedStruct` c, danger and SAN on macOS arm64; emit pin on Linux x86-64 and macOS) and JS emit, 2026-11-30; not Windows; const: Verified on C (corpus `exportedConst` c and danger, emit pins) on Linux x86-64, 2026-12-01 |
| `@noinline` | function, or a method, accessor, constructor or static method of a class | Keep the routine out of line on the C backend (`__attribute__((noinline))` on its prototype and definition, on every instance of a generic one); the JS backend emits it unchanged; anything else is an error ("@noinline applies to a function, not to 'x'", on a class member the `@inline` refusals below), and so is a routine marked both `@inline` and `@noinline` | Verified on C and JS (2026-10-05; class members and generic instances 2026-11-28) |
| `@threadLocal` | module-level `let` without an initializer, or an `extern let` | Every thread has its own copy, zero when the thread starts; on JS, which has one thread, it is a module `let`; see [A thread-local module let](#a-thread-local-module-let) | Verified on C (Linux, macOS), JS, ESM and the Raiser (2026-11-19) |

##### Which of the three a declaration wants

The three marks above answer three different questions about one call. A routine
can need any combination; they do not substitute for one another.

| Question about the call | Mark | Consequence |
|---|---|---|
| Does the call **disappear**, replaced by emitted code? | `@builtin("Name")` | `builtinLower` rewrites the AST by tag; no function call survives |
| Is the call **synthesized** by a lowering rather than written by hand? | `@compilerFunc` | the name a lowering emits resolves to this symbol, so later phases read a declared signature instead of guessing from the name |
| Can the routine **raise**? | `@throws` | DRC keeps the scope's cleanup on the error path (`callCanThrow`, `analyzer/inject.ms`) |

`msAssertFail` carries both `@compilerFunc` (the `assert` lowering emits the call)
and `@throws` (it sets the error flag). `nonisolated` carries neither — it is
`@builtin`-tagged because that is currently the only way to declare a decorator
that has a symbol; see the note below.

```typescript
// std/core/system/index.ms
@compilerFunc @throws
extern function msAssertFail(msg: cstring, file: cstring, line: int32): void from "msAssertFail";
```

A `@compilerFunc` declaration lives in the prelude so every module a synthesized
call lands in can reach it, and it needs no `export` — the table travels with the
prelude scope, not through the export registry. The C name still comes from the
`from "..."` clause, not from the mark.

##### `@inline`

The C backend defines an `@inline` routine as `static inline` in each module that calls it, from the
body its own module checked and lowered; a call keeps call semantics (each argument evaluated once, a
raise propagates). JS and the Raiser call it as before. Measured 2026-10-05 (`wt/solana-inline`):
corpus `inlineAcrossModules` prints the same on C (DRC, ORC, `--danger`), JS, ESM and the Raiser and
passes SAN; on SBF `--release` without LTO (platform-tools v1.57, LiteSVM), an int32 `a / 4` through
`std/solana/arithmetic` costs 0.6 CU per operation instead of 25.6, and `a / b` 19.7 instead of 29.6.

A constructor implementation or a static method of a class takes the mark too, and `new`,
`super(...)` and the static call each copy it into the calling module. Measured 2026-11-06
(`wt/std-ms-string`): corpus `inlineConstructorAcrossModules` (overload signatures over one union
implementation, an `@inline` parent constructor reached through `super`, a raise in the constructor)
prints the same on C, `--danger`, JS, ESM and the Raiser and passes SAN; 2M `new View(n)` across a
module boundary on rtx, `--release` with thin LTO, took 27 ms instead of 33. On a generic class each instance's
constructor is copied the way a generic `@inline` function's instance is. Measured 2026-11-08
(`wt/std-ms-string`, rtx): corpus `inlineGenericConstructorAcrossModules` (a managed type argument, a
non-generic subclass reaching the generic constructor through `super`, a static method, a raise)
prints the same on C, `--danger`, JS, ESM and the Raiser and passes SAN, and `TypedArray<uint8>`'s
constructor is emitted `static inline` in the module that builds a `Uint8Array`.

An instance method, a getter and a setter of a class take the mark as well, with the meaning it has on
an extension function (the method is a function taking `this` first). A method that overrides
another or is overridden takes it too: a call through the base goes to the calling module's
dispatcher, an ordinary routine, which calls each override's copy, and a direct or `super` call copies
the body it names. Measured 2026-11-28
(`wt/std-ms-string-inline`): corpus `inlineMethodAcrossModules` (method, getter, setter, a generic class
over `string` and `number`, a raise inside, an overridden method and getter called through the base,
directly and through `super`, from two modules) prints the same on C, `--danger`, JS, ESM and the
Raiser and passes SAN, as do the 135 corpus programs that declare a subclass (745 cells, 19 recorded
xfails), and `hcrInlineFunctions` (rtx) keeps an `@inline` method of a
reloaded module one routine. An `@inline` base `fill` whose override calls `super.fill` is pinned
there too, through the base type, the subclass type and `super`.

Refused at compile time: the mark on a member of an actor, a method with its own type parameters, an
abstract method, a method or constructor overload signature, a nested function or a non-function; an `extern` or
body-less routine; an argument; `@exportName` or a reload handler next to it (there is no single
C symbol); a `static` slot inside it; and the routine as a value, a callback included — call it from a
lambda (`(n) => addOne(n)`). Under `--hcr`, a routine of a reloadable module is an ordinary routine,
so a reload never leaves a stale copy behind (`hcrInlineFunctions`, macOS; not run on Linux or
Windows).

**Two known rough edges, so nobody copies them as patterns.** `@builtin` currently
carries one declaration that is not an intrinsic at all (`nonisolated`, an actor
field property), because declaring a decorator with a symbol has no mark of its
own. And the `@include`/`@passC` family of directives is matched as plain strings
in the checker, so unlike `@builtin`/`@compilerFunc`/`@throws` they have no
declaration to jump to.

#### Directives (standalone, module-level)

```typescript
@include("openssl/ssl.h");     // Include C header (emit #include)
@compile("bridge.c");          // Compile C source file into build
@link("libssl.a");             // Link pre-built archive
@passC("-I/usr/local/include");// Raw C compiler flag
@passL("-lssl");               // Raw linker flag
```

| Directive | Purpose | Status |
|-----------|---------|--------|
| `@include("file.h");` | Include C header (emits `#include` in generated C) | DONE |
| `@compile("file.c");` | Compile C source file, link into output binary | DONE |
| `import from "*.h"` | Auto-compiles companion `.c` if it exists at same path | DONE |
| `@link("lib.a");` | Link pre-built archive | DONE |
| `@passC("flag");` | Raw C compiler flag | DONE |
| `@passL("flag");` | Raw linker flag | DONE |

Relative `@link` archive paths resolve from the declaring module; absolute paths
remain absolute. Equivalent `@compile` paths and an imported header's companion
source are compiled once. Measured 2026-10-03 with
`src/test/nativeBuildBoundary.ms ... directive-paths`: the direct companion,
subdirectory companion and absolute archive probes print `53`, `59` and `61`.

#### 3-Tier Builtin System

| Tier | Mapping | Output | Adding New Ones |
|------|-----------|--------|-----------------|
| **FFI** | `extern function` | Plain C function call | Edit user code (no compiler rebuild) |
| **Intrinsic** | `@builtin("Name")` | Inline C (any pattern) | Edit `builtinLower.ms` (compiler rebuild) |
| **Operator** | `sizeof T` | Native C operator | Lexer/Parser change (compiler rebuild) |

## Conditional Compilation

`when` selects code at compile time from build flags. The first true branch is
spliced into the enclosing statement list; every other branch is dropped at parse
and **never type-checked**, so a dropped branch may name symbols that do not exist
on the current target.

```typescript
when (js) {
    function now(): number { return Date.now(); }
} else when (c && !debug) {
    function now(): number { return msClockMonotonic(); }
} else {
    function now(): number { return 0; }
}
```

`when` splices — it does not open a scope, so declarations inside a taken branch
belong to the enclosing module or function. It is available wherever a statement
list is (module level, function body, macro body), and it gates directives as well
as code:

```typescript
when (macos) {
    @passL("-framework Metal");
    @compile("./bridgeEmbed.m");
}
```

### Condition grammar

A closed grammar — flag names, literals, `!`, `&&`, `||`, comparisons
(`==` `===` `!=` `!==` `<` `<=` `>` `>=`), parentheses, and a type trait called
with its type argument (`isPlainData<T>()`, below). Other calls and arbitrary
expressions are rejected: flags are resolved before any symbol table exists, so an
identifier there is always a flag name, never a variable. Comparison is numeric when
both sides are numeric, string otherwise.

### Type traits

`std/typetraits` answers questions about a type while compiling. Each is a call with
one type argument and no value: it folds to `true` or `false`, so it can stand in
any expression, and in a `when` it picks a branch.

| Trait | `true` for |
|---|---|
| `isPlainData<T>()` | a `T` that owns no managed memory (string, array, `Vec`, class, interface, closure) and declares no lifecycle hook, so its bytes can be copied or mapped as they are: numbers, booleans, enums, `Ptr<T>`, and structs, tuples and fixed arrays of those |
| `needsCopy<T>()` | a `T` that every slot must hold its own copy of, because it can change in place: a value struct, tuple, `Vec` or fixed array; `false` for numbers, booleans, enums, strings and references (`T[]`, class, interface) |

Inside a generic function a `when` that asks a trait is decided for each instance,
with that instance's types; only the picked branch is type-checked and emitted for it.
Flags in the same chain still decide at parse. A trait `when` belongs in a function
body: at module level, where `when` selects declarations, it is an error.

```typescript
import { isPlainData } from "std/typetraits";

function byteSize<T>(x: T): int32 {
    when (isPlainData<T>()) {
        return sizeof(T);       // int32 instance: 4
    } else {
        return x.length;        // string instance: never checked for int32
    }
}
```

Measured 2026-10-05 (`wt/solana-type-traits`, stage-2 candidate): corpus
`typeTraitsPerInstance` (one generic instantiated with `int32`, a struct, a struct
with a string, a `Vec`, a class and a string; a generic class method; a closure
inside a generic) prints the same line on C (DRC, ORC, `--danger`), JS, ESM and
the Raiser. A trait `when` builds under `--os=solana` (linked, not run).

### The comptime branch: `when (raiser)`

A function a native or JS build checks can also run at compile time, inside the
comptime engine, which is the Raiser. In a function body, `when (raiser) { … } else
{ … }` keeps both blocks: both are type-checked with the build's types, the engine
runs the first block when it runs the body, and every other backend runs the else.
So a routine whose native code the engine cannot run carries its engine path beside
it, and a helper gives the same answer at `@comptime` whichever module declares it.

The form is fixed: `raiser` alone in the condition, exactly one `else`, no
`else when`; anything else that names `raiser` in a body is an error. A native or
JS build checks each block as a scope, so nothing declared inside is visible after
it. On a Raiser
build, and at module level on any build, `raiser` is an ordinary flag.

```typescript
function where(): string {
    when (raiser) {
        return "vm";
    } else {
        return "native";
    }
}
const atCompile = @comptime { return where(); };
console.log(`${atCompile} ${where()}`);   // C and JS: "vm native"; Raiser: "vm vm"
```

Measured 2026-11-06 (`wt/std-unix-socket` candidate on rtx): corpus `whenRaiserBranch`
(same-module, imported and generic helpers at `@comptime` and at run time) passes on
C, `--danger`, JS, ESM and the Raiser with identical output.

### Flags

| Source | Example |
|--------|---------|
| Backend | `c`, `js`, `raiser`, plus `backend=c` |
| Target OS | `macos`, `ios`, `android`, `linux`, `windows`, plus `os=macos` |
| Target CPU | the CPU's name (`arm64`, `amd64`), plus `cpu=arm64`; `aarch64` and `arm64`, `x86_64` and `amd64` answer for each other. A JS build names no machine CPU: `cpu=js` and every arch flag is false, whichever machine compiles it |
| Pointer width (computed) | `cpu32` or `cpu64`, from the target CPU's pointer size; `js` is a 32-bit CPU, so a JS build answers `cpu32` and `sizeof` folds a pointer to 4 bytes |
| OS family (computed) | `posix`, `unix`, `bsd` |
| Memory mode | `drc`, `none`, `manual`, plus `mm=drc` |
| Build mode | `debug`, `release`, `danger`, plus `mode=release` |
| Hot code reload | `hcr` under `--hcr` |
| Sanitizer | `asan`, `tsan`, `ubsan` for each of `address`, `thread`, `undefined` in `--sanitize=` on a C build; no name on JS or the Raiser, which link none |
| JS runs under node | `nodejs` when `msc run` or `msc test` builds JS, which node runs; a JS build for node by other means (`msc build --target=js` then `node`) passes `-d:nodejs` |
| Command line | `-d:myFlag`, `-d:tier=3`, `--define:name=value` |
| Project `build.ms` | `defines: { programId: "Fg6P…", tier: 2, fast: true }` |
| Project directory (computed) | `projectDir`, the directory of the project's `build.ms` |

A flag with no value is `"true"`. The `defines` of the `build.ms` the entry file sits under (the first one found walking up from it) go in before the source is parsed, and a `-d:` of the same name wins, as Nim reads its project config before the command line; a string, a number or a boolean is stored as its text, any other value is an error, and so is a name msc sets itself (`os`, `backend`, `solana`, `projectDir`, …). Measured 2026-10-06 on C, JS and the Raiser: corpus `buildDefines` reads a string, a number, `true` and `false` through `define()`, a `true` flag through `when`, and `-d:tier=9` overrides the file's `tier: 2`. A bare `when (name)` asks whether `name` is defined, not what it holds, as in the reference: `-d:flagX=false` takes the true branch, and only a name that is not defined takes the else branch; a flag meant to be switched off is left undefined on that build, or read by value (`when (flagX == "true")`). Measured 2026-12-18 with the installed msc 03ec9592c1a1 on macOS, `when (flagX) { ON } else { OFF }`: `-d:flagX=false`, `-d:flagX=true` and `-d:flagX` print `ON` on C, and `-d:flagX=false` prints `ON` on `--target=js` and `--target=raiser`; no define prints `OFF`; `when (flagX == "true")` prints `OFF` for `-d:flagX=false` and no define, `ON` for `-d:flagX=true` and `-d:flagX`. Not measured: Linux, Windows, a `build.ms` define of `false` read through `when`. `build.ms` is read in the `const config = { … }; export default config;` form; `export default { … }` is not recognised. A name that is not defined is **false, never an
error** — the namespace is open, so a typo cannot be distinguished from a flag the
user has not set. `msc --help-defines` lists everything currently defined.

The CPU of a JS build follows Nim, whose JS backend sets its target CPU to `js`. Measured 2026-12-15 on candidates of arc fix-js-arch-when (rtx x86_64 and an arm64 Mac) with corpus `archFlagIsFalseOnJs`, which imports a C-only module under `when (arm64 || amd64 || x86_64)`: C, danger, JS, ESM and the Raiser print `lanes 4`; before, the JS and ESM builds took the arch branch and stopped at `Cannot resolve module './native'`. A C header imported by a JS build is now refused (`C header '…': no C target model for --os=linux --cpu=js`) where it was read with the compiling machine's C ABI.

The width of a JS build follows Nim too, whose `js` CPU is 32-bit, so `cpu32` and the pointer size come from that one CPU. Measured 2026-12-15 on a d87 candidate of arc fix-js-pointer-width with `when (cpu32)`/`when (cpu64)` and `sizeof` of `Ptr<uint8>`, of `struct { a: uint8; p: Ptr<uint8> }`, of a class and of `struct { a: uint8; r: Box }`: `msc run` prints `flag cpu64`, `8`, `16`, `8`, `16`, and `msc run --target=js` prints `flag cpu32`, `4`, `8`, `4`, `8`; `string` stays 16 and `int64` 8 on both, and an int64 sum past 2^53 prints the same. Before, a JS build folded the 64-bit sizes and answered neither flag. Corpus `jsCpuIs32Bit` prints the same lines on C, danger, JS, ESM and the Raiser; the parity programs that print a size held by reference print it in pointers (`2p`).

`nodejs` follows Nim, which defines it when `-r` runs a JS build (`commands.nim` `run`, `backend`): std takes node's own APIs under it and stays portable (browser, WebCrypto) without it. Measured 2026-11-10 on an rtx candidate with `when (nodejs) { console.log("node build"); } else { console.log("portable build"); }`: `msc run --target=js` prints `node build`, `msc build --target=js` then `node` prints `portable build`, the same with `-d:nodejs` prints `node build`, and `msc run` on C prints `portable build`.

Measured 2026-12-07 on an rtx candidate with `when (asan) { console.log("asan"); } when (tsan) { console.log("tsan"); } when (ubsan) { console.log("ubsan"); } console.log("end");`: `msc run --cc=clang` prints `end`, and `--sanitize=address`, `--sanitize=thread`, `--sanitize=undefined`, `--sanitize=address,undefined` print `asan end`, `tsan end`, `ubsan end`, `asan ubsan end`; the installed compiler printed `end` on all. The default debug build's own undefined-behaviour checks are not `--sanitize` and define no name. The heap variant, the DRC ledger and the DRC stat are not options of msc; a program reads them as `-d:` defines (`-d:drcLedger`, `-d:drcStat`, `-d:MS_HEAP_USE_MALLOC` print true on C; JS and the Raiser not run with them), and the C runtime still reads `--passC=-D…`, which a `when` does not see.

`-d:my-flag` is normalized to `my_flag`, since `my-flag` lexes as a subtraction.

A comparison in a `when` (`level < 0`, `tier == 3`) compares the define as the integer it holds when both sides read as one, by the `@intDefine` rule below (a sign, decimal digits, `_` between them) into an int64, and otherwise compares the texts byte by byte, so `mode == "danger"` keeps working. The number on the right may carry a `-`. Against a number, a defined value that is no int64 (`abc`, `1.5`, empty, a valueless `-d:level`, which is `true`, or 9223372036854775808) is an error naming the define and its value, and a number that is no decimal integer (`0x10`, `1.5`) is an error naming it; a define that is not set compares as the empty text, so `when (N == 6)` stays false. Measured 2026-12-13 on a d87 candidate of arc fix-define-sign with `when (level < 0)`, `(level == 5)`, `(level > 2147483647)`, `(level < 3)`: `-d:level=-5` prints `lt0 ne5 leI32 lt3` and `-d:level=4294967296` prints `ge0 ne5 gtI32 ge3`, where the installed compiler read -5 as 5 (`ge0 eq5 leI32 ge3`) and wrapped the other (`ge0 ne5 leI32 lt3`); `-d:level=abc` is refused where it compared as text; `when (level == 0x10)` gives `A 'when' condition compares a define with a decimal integer, not '0x10'`. Pinned by `src/test/lang/whenStmt.ms` and corpus `whenComparesDefineAsWritten` (identical on C, danger, JS, ESM and the Raiser). Not measured: the matrix on macOS and Linux. Open: `msc run`/`msc build` print the cascade `Unexpected token: }` after a refused module-level `when` instead of the refusal, which `msc check` prints first.

A `when` reads a name the module declares only when it is an `@intDefine` const declared above the `when` (§`@intDefine`). Any other name the module declares or imports (a plain `const`, a `let`, a function, an import, or an `@intDefine` const declared below the `when`) is an error at the `when` that names the name and its declaration line and offers `if (K == 4)` or `@intDefine` above the `when`, because it would otherwise be read as the flag `K`, silently false. A name nothing declares stays a false flag. Measured 2026-12-09 on an rtx candidate: `const K: int32 = 4; when (K == 4) { … }` is refused on C, JS and the Raiser with `a 'when' condition names 'K', and this module declares K at line 1`; `when (noSuchName == 4)` still takes the else branch. A `when` that reads an `@intDefine` const declared above it whose initializer is neither an integer literal nor a negated one is refused as `an @intDefine const whose initializer is not an integer literal`. Not checked: module-level destructuring bindings, which stay unchecked.

> `@target(...)` and `@platform(...)` were retired 2026-08-09 in favour of `when`.
> `@target` never gated anything (the name was accepted, the filter was never
> written); `@platform` gated directives only. Both now raise an error pointing here.

### `@intDefine` — a const that takes a define

```typescript
@intDefine const drcLedgerSetSize: uint64 = 1048576;
let set: uint8[drcLedgerSetSize];
```

`-d:drcLedgerSetSize=65536`, or `drcLedgerSetSize: 65536` in the `defines` of `build.ms`, gives the const that value; with no define of that name it keeps its initializer. The define is the const's own name and the value is an ordinary compile-time integer constant, so it folds wherever a const with a literal initializer folds (a fixed array's dimension, arithmetic). It is a port of the reference's `{.intdefine.}` const; a `when` is cut at parse from the define table (§Flags), so `when (drcLedgerSetSize == 65536)` reads the define's text, or the initializer's text when no define is given, for a const declared above the `when`.

Only a module-level `const` with an integer type (`int8` to `uint64`) and an integer literal initializer, negated or not (`4`, `-4`), takes it; any other place is an error naming the case (`@intDefine applies to a module-level const`, `takes an integer type`, `takes an integer literal initializer`, `takes no arguments`). A define that is not a decimal integer (`abc`, `0x10`, `1.5`, empty, or a valueless `-d:N`, which is `true`) is an error naming the const and the text, as in the reference. A value outside the declared type is an error too, where the reference keeps it (its `int8` const printed 200 for `-d:N=200`); a sign and `_` between digits are accepted as the reference's `parseInt` does.

Measured 2026-12-07 on an rtx candidate (tree of this change), `@intDefine const N: uint64 = 4; const buf: uint8[N] = [0, 0, 0, 0]; console.log(`len ${buf.length}`);`: `msc run` prints `len 4`, and `len 6` with `-d:N=6`, on C, `--target=js` and `--target=raiser` alike; the installed compiler refuses it on all three with `Decorators are not valid here`. Corpus `intDefineSizesAnArray` (a `build.ms` define of 6) prints `6 9 12 defined` and `intDefineKeepsItsInitializer` prints `4 9 8 default` on the same three backends. `src/test/lang/intDefine.ms` asserts `msSizedArray_uint8_t_4` and `msSizedArray_uint8_t_6` in the emitted C, the refusals above (`was set to 256, outside uint8`, `was set to an invalid integer: 'abc'`), and was red on the old checker sources (7 of 7 failed) and green on the new (5952 of 5952 tests in the run). Measured 2026-12-09 on an rtx candidate, `@intDefine const N: int32 = 4;` then `when (N == 4)`, `when (N == 6)`, `when (N > 3 && N < 5)`, at module level and in a function body: with no define they take `eq4`, `not6`, `range` and `eq4` (the installed compiler took `not4`, `not6`, `norange`, `not4`); with `-d:N=6` they take `not4`, `eq6`, `norange`, `not4`, equal to the reference on C and JS. Corpus `intDefineReadByWhen` is identical on C, `--danger`, JS, ESM and the Raiser. Comparisons are on the integer text (`-0` is `0`), and `@intDefine const N: int32 = -3;` reads `N < 0` as true and, with `-d:N=4`, false; so `@intDefine const U: uint64 = 18446744073709551615; when (U == 18446744073709551615)` takes the true branch with no define, and a negative define (`-d:N=-3`, `N < 0`) is less than zero. A `when` below the const in a function body reads it too; a const declared below the `when` is the refusal in §Flags.

Not measured: `strdefine` and `booldefine` (not ported), a `--hcr` build, macOS and Windows.

## Hot Code Reload (`--hcr`)

`msc run --hcr app.ms` builds the program as one native image per module, starts it under
the host from `std/hcr`, and on every save rebuilds the module that changed while the
program keeps running. New code takes effect where the program calls `reload()`, which it
imports from `std/hcr` where it wants reloads to happen, once per pass of its main loop:

```typescript
import { reload, ReloadKind } from "std/hcr";
import { tick, message } from "./logic";

while (true) {
	tick();
	if (reload() == ReloadKind.Reloaded) console.log(message());
	await sleepAsync(16);
}
```

Edit the body of `message` in `logic.ms` and save: the next `reload()` answers `Reloaded`,
and the next `message()` runs the new code. `examples/hcrApp/` is this program.

| `reload()` | When |
|---|---|
| `NoChange` | no image changed since the last call |
| `Reloaded` | the changed images are loaded, initialized and published |
| `Pending` | an image cannot be loaded yet (the linker is still writing it); retried when it changes |
| `Rejected` | an incompatible binding, initializer failure or handler failure prevented publication; old code remains callable |
| `RestartRequired` | the change cannot apply to live state (below); `lastReload().reason` names what changed |
| `RolledBack` | only from `step()`: the newest code crashed and the previous generation runs again (below) |

What a reload keeps and what it refuses:

- **Module-level state is per variable.** Same-name, same-type values survive reload, so
  editing `let count = 0` to `let count = 5` does not overwrite the running counter. New
  variables initialize; removed values are retained until restart; reintroduced names start
  fresh. A changed variable type initializes that variable alone and names the reset in
  `lastReload().reason`. An unchanged image still bound to the old type makes the reload
  `Rejected` and must be rebuilt.
- **Literal const aliases update.** Numeric and string const edits were checked across an
  unchanged caller image. Ordinary effectful `const` initialization remains state: its
  initializer does not run again merely because the image reloaded.
- **Types keep their layout.** Method bodies reload and live objects run the new methods; a
  field added, removed or retyped in a class, interface or struct, a base class included,
  answers `RestartRequired`. So does an edit that makes the program use a runtime or
  standard-library routine it did not use before.
- **A call to a named function runs its newest code.** That holds for a direct call, for a
  call through a function value taken before the reload (`onFrame(update)`, a handler stored
  in a table), and for a call made by code of an older generation. A function already
  running finishes on the code it started with, so a loop that never returns stays on its
  generation; reloadable logic belongs in the functions it calls.
- **A closure keeps its own body.** An arrow function or lambda created before the reload
  runs the code it was created with, over the environment it captured; the named functions it
  calls are still the newest. Create it again in an `@afterReload` handler to pick up an edit
  of its own body. A changed variable type resets that variable, and code of the old
  generation still writing it directly writes the retired storage.
- **Project exports can cross images.** Exported state and concrete generic instances are
  supported, including private helpers/state that an instance needs from its home module.
  Compatibility is checked per used symbol; adding an unused export does not reject callers.
- **Dependencies reload like the project.** A module of a `file:` dependency
  (`deps: { "neon": "file:../neon" }` in `build.ms`) or of a locked package is its own image,
  and `msc run --hcr` watches each `file:` dependency's folder, so saving a file there reloads
  it into the running app. std and the runtime stay in the core image: an edit there answers
  `RestartRequired`. Two modules whose paths map to one image name (`a/b.ms` and `a.b.ms`)
  stop the build with an error naming both.
- **`@beforeReload` / `@afterReload`** mark module-level `(): void` functions that run around
  a reload, leaf module first: before-handlers on the old code, after-handlers on the new
  code. A throwing initializer or after-handler restores function publication and TypeInfo and
  answers `Rejected`; mutations to already shared state are not undone. Closures handed to
  native code or other threads still need explicit re-registration in these handlers.
- **`step(body)` keeps a crash from ending the program.** It calls `reload()`, then runs
  `body`. A crash inside `body` — a segmentation fault or access violation, a stack overflow,
  a fatal runtime error such as an index out of bounds, or an exception nobody caught — rolls
  the last accepted reload back to the previous generation, runs its after-reload handlers,
  and returns `RolledBack`; `lastReload().reason` names the crash. The crashed image is not
  loaded again until the next save produces a new one. Work the crashed pass did before the
  fault (heap changes, values it owned) is neither undone nor released. A crash with no
  earlier generation to return to ends the program as it would without `step`.

  ```typescript
  while (true) {
  	if (step(() => frame()) == ReloadKind.RolledBack) console.log(lastReload().reason);
  	await sleepAsync(16);
  }
  ```
- **Nothing is ever unloaded.** Every accepted reload keeps every earlier generation's images
  mapped, so a long session accumulates them. `lastReload().generations` counts the reloads the
  run has accepted and `lastReload().retainedBytes` the bytes of module image copies it holds
  under its HCR copy directory. Both only grow; restart the program to release them.
- **A program that never imports `std/hcr` is refused by `msc run --hcr`**: nothing would call
  `reload()`, so `error: app.ms never imports std/hcr, …` stops the build and the watch waits
  for the save that adds the import.
- **Without `--hcr` none of this exists**: no cells, no lifted state, no host. `reload` is a
  macro, and without `--hcr` it expands to `ReloadKind.NoChange` at compile time: the same
  source builds for production, and the loop's `reload()` costs no call there. `--hcr` defines
  `hcr` for `when`.

On 2026-10-04 the whole `src/test/hcr/run.ms` passed on Linux x64 (WSL Ubuntu, 30 cases,
`hcrRetainReport` included) and on Windows x64 (30 ok + 1 skip: `hcrCoreLinkClang`, whose
clang targets msvc, which `--hcr` does not build). Linux watch timing, macOS watch and iOS
remain unverified/unimplemented respectively. Architecture, measurements and limits: [`HCR.md`](HCR.md).

## JS and wasm in one program (`@wasm`)

A `--target=js` build runs each exported function marked `@wasm`, and every function it calls, as
WebAssembly, and the rest of the program as JS. The caller writes an ordinary call: the compiler
generates both sides of the boundary, so there is no bridge to write. The same program built for C,
or with `--wasm-placement=off`, runs in one place and prints the same output.

```typescript
// shapesWasm.ms
@wasm
export function ramp(n: int32): Float32Array {
	const out = new Float32Array(n);
	const xs: Span<float32> = out;
	for (let i = 0; i < n; i += 1) xs[i] = (i as float32) + 0.5;
	return out;
}

@wasm
export function scale(xs: Span<float32>, k: float32): void {
	for (let i = 0; i < xs.length; i += 1) xs[i] = xs[i] * k;
}

@wasm
export function evaluate(value: int32, callback: (value: int32) => int32): int32 {
	return callback(value) + 1;
}
```

```typescript
// main.ms
import { ramp, scale, evaluate } from "./shapesWasm";

function run(): void {
	const a = ramp(4);           // a Float32Array on the JS side: 0.5,1.5,2.5,3.5
	scale(a, 2);                 // written through the Span, seen in a: 1,3,5,7
	console.log(a.join(","));
	console.log(`${evaluate(20, (x: int32): int32 => x * 2)}`); // 41
}
run();
```

`msc build main.ms --target=js` writes the bundle and, beside it, `<stem>.wasm.mjs` and
`<stem>.wasm`; the wasm half is built by Emscripten, found the way `findEmcc` in
`src/compiler/cc.ms` looks for it. `msc run --target=js` places the same way.

**What crosses.** A value crosses as a copy unless the row says it is lent or held:

| Parameter or result | What the other side gets |
|---|---|
| numbers, `boolean` | the value; `int64`/`uint64` as an exact BigInt on the JS side |
| an enum the module exports, also as a struct field, nullable, or a callback's parameter or result | the same member; a foreign JS caller passing a number outside it gets `RangeError: name: parameter 'c' expected Color, got 3` |
| `string` | a copy, as WTF-8 both ways: lone surrogates, a BOM and NUL survive |
| a struct, `Vec<T>` of scalars, `Vec<string>`, a `Vec` of a struct the module exports, `T \| null` of these | a copy, nested fields included; a `Vec` of strings or structs reaches the other side as a plain array of strings or of the struct's objects |
| a typed array result (`Float32Array`, `Int32Array`, … the nine TS classes), nullable | a new array of the same class over a copy of the whole buffer, `byteOffset` and `length` kept |
| `Span<T>` parameter (a `Vec<T>`, a slice `xs[1..3]` or a typed array passes to it) | lent for the call; a writable Span's writes are copied back; two views of one array share one copy |
| a callback parameter | lent for the call, returning void, a number, a `boolean`, an exported enum or a `string`, each but void also nullable; re-entrant (a callback may call wasm again, except while it holds a `Span` it was handed: a `Span<T>` of numbers is a typed array over wasm memory for the call, written in place, and a `Span<boolean>` a copy written back); one the wasm side keeps (stores it, captures it, or passes it on to anything but a direct call of it) stays callable until the wasm side drops its last reference, and a dev build names at exit each one never dropped: `msb leak: callback 'visit' kept by listen at core.ms:4 never released` |
| a `ref` or `out` parameter of a number, `boolean`, an exported enum, `string` or a struct of those, nullable too | a copy of the caller's variable (a local, a module variable, a field or an element), written back to it after the call and also when the call throws, so a write before a `throw` reaches the caller as in the all-C program; an unassigned `out` variable crosses as its zero value |
| a `sink` parameter (`string`, a struct, `Vec<T>`) | the copy, moved into the parameter, so a callee that stores or returns it makes no second copy |
| `Handle<C>` of an exported class `C` (`std/ffi`) | wasm owns the object, JS holds a counted reference: `release()`, `retain()`, `[Symbol.dispose]`; `h.value().bump(7)`, `h.value().n`, `h.value().n = 3` and a getter or setter act on the object in wasm, and `h.value()` is refused anywhere else, since JS cannot hold the object itself; `Handle.retain(new C(…))` on the JS side builds the object in wasm, and another way of making a `Handle<C>` there is refused |
| `Handle<VecBox<T>>` with `h.view(f)` and `h.set(i, x)` | `f` takes a `Readonly<Span<T>>` over wasm memory inside `f` only, with no copy; a store is `h.set(i, x)`, which, in a program with wasm-placed code, throws inside `f` like any boundary call |

**Errors cross as themselves.** A JS throw inside a callback reaches the JS caller as the same
object; an exported `Error` subclass thrown in wasm reaches the JS catcher as that class with
`message`, `name` and its public fields, so `instanceof` agrees with all-JS, and any other wasm
throw reaches it as an `Error` with its `name` and message; an exported `Error` subclass with a
field of another class type, an enum field, a private field or a hook is refused where it is
declared ([`WASM.md`](WASM.md), "An error crosses the boundary as itself"). A trap cannot be unwound: it ends
the wasm instance, and every later call to it throws saying so. A kept callback called while a
`Span` parameter's copy is live throws `a kept callback was called while 'bump' holds a copy of its
Span, so a JS write to the array would be lost`, because the copy back would overwrite the write;
called during a call with a `ref` or `out` parameter it throws `a kept callback was called while
'bump' holds a copy of its ref parameter 'total', so JS would see the variable as it was before the
call and a write to it would be lost`, for the same reason.

**Top-level code and initializers run once, in the all-C order.** A module's top-level statements
run on the JS side. An initializer of a module variable, a static field or a destructuring
declaration that calls, constructs or reads a variable runs once, where the declaration stands:
in wasm when wasm-placed code reads what it declares (directly or through another initializer),
in JS otherwise. When JS-side code reads the same value, JS gets a copy, so
`export const stamp = Math.random()` is one value on both sides. An initializer of literals is
computed by both halves, which gives the same value and has no effect. Refused, because each
half would keep its own copy or the value cannot be copied:

- a value both halves read that is mutable (`let`, a static field that is not `readonly`): `'total'
  in 'k.ms' cannot cross the JS/wasm boundary: its value, which JS-side code reads while
  wasm-placed code reads it too, so its initializer runs once in wasm and JS gets a copy, is
  mutable, …; reach it only through @wasm functions, or make it a const`;
- a value both halves read whose type has no copy form (the result types below);
- a destructuring with a default value or a rest property whose names wasm-placed code reads:
  `declare the value as one variable and read its parts`.

**An `async` `@wasm` function, or one returning `Promise<T>`, is awaited from JS** and resolves
with the value the all-JS program gets, through the same copy forms as a synchronous result; a
throw in its body rejects the promise with an `Error` carrying the message. Its body runs in
wasm up to its first suspension during the call, and the rest on the wasm half's event loop,
which the JS side runs (timers and promise callbacks in the all-C order). A callback it takes is
kept until its promise settles.

**Wasm-placed code calls a JS function by name.** An `extern function` that a `when` declares for
JS only is called on the JS side, through its `from` name or pattern, exactly as the all-JS
program calls it:

```ms
when (js) {
	extern function jsHypot(a: float64, b: float64): float64 from "Math.hypot(#, #)";
}

@wasm
export function measure(a: float64, b: float64): float64 {
	return jsHypot(a, b);
}
```

Its parameters and result cross as a callback's do: a bool, an integer, a float, a string or an
enum its module exports, each also nullable, a `Span` of numbers as a view of wasm memory for the
call, and a void, bool, integer, float, string or exported enum result, each but void also
nullable: a JS `null` or `undefined` arrives as null. A JS throw inside it is an `Error` with the same message that
the wasm code can catch; uncaught, it reaches the JS caller as the same object. When the `when`
chain also declares the name for the wasm half (`} else { function jsHypot… }`), wasm-placed code
calls that declaration, as the all-C program does. A module that is JS-only by its file (`dom.jms`) is read
the same way: an `extern function` it declares, reached by wasm-placed code, is called on the JS
side, and when a sibling the wasm half resolves (`dom.wms`, `dom.cms` or `dom.ms`) declares the
name, wasm-placed code calls the sibling's declaration. A dev build checks the JS result
against the declared type (`jsHalf: result expected int32, got 1.5`). Called while a wasm
function holds the copy of a `Span` or of a `ref` or `out` variable, it throws like a kept
callback, because the JS code could read or write the original: `a JS function was called while
'bump' holds a copy of its Span, so a JS write to the array would be lost: take a Vec in 'bump',
or call it from a function without a Span`. An awaited `Promise` of an enum, nullable too, gives
the same member on C and JS (`msc run` of `await` on `Promise<Color>` and `Promise<Color | null>`
printed `1` and `true true` on both, installed compiler `d1989d484d0`, 2026-12-05); across the
boundary, wasm-placed code awaiting a JS function's `Promise` of an exported enum is
`wasmmix/programs/jsCallEnum`.

JS-side code of a module that holds `@wasm` functions, or that one imports, directly or through
other imports, may call a JS-only extern function too, at the top level, in a function or in a
module variable's initializer. One whose parameters and result are among the copies above is bound
through the glue; one that takes a closure, returns a `Promise`, passes a JS class or has overloads
is declared in the wasm half by a function that throws by name, which only the JS-side code naming
it can reach and which the wasm half's dead-code elimination drops, so the mixed build prints what
all-JS prints (`wasmmix/programs/jsOnlyStubClosure`: a closure and a `Promise` extern from a
function, an initializer and an imported helper print `each 0`, `each 1`, `loaded hi k`, `init 5`,
`helper 0`, `helper 1`; `jsOnlyStubObject`, `jsOnlyStubOverload`; rtx, 2026-12-07). Wasm-placed
code calling one stays refused by name. An extern whose signature names a JS-only alias, enum or
interface gets no such declaration, so a JS-side function naming it still stops the mixed build
with the wasm half's `Undefined variable`; call it from code under the same `when (js)`.


**A JS function that returns a `Promise<T>` is awaited in wasm.** Declared `extern function
jsLoad(key: string): Promise<string>` under `when (js)`, `await jsLoad(k)` in wasm-placed code
suspends that function until the JS promise settles, with `T` any result a JS function returns to
wasm, void and nullable included; `Promise.all` over several such calls waits for all of them. A
rejection is an `Error` with the rejection's message that the wasm code can catch; uncaught, it
rejects the `@wasm` function's promise with the object the JS promise was rejected with. A JS
function declared `Promise<T>` that returns a plain value resolves with it, as `await` does on JS,
and one that throws before it returns throws at the call, not at the `await`. A callback
parameter of an `async` `@wasm` function that returns a `Promise<T>` is awaited the same way:
`await cb(n)` suspends the wasm function until the promise the JS callback returned settles, with
`T` any result a callback returns, void and nullable included; `Promise.all` over several calls of
it waits for all of them, and a rejection is an `Error` with its message that the wasm code can
catch.

**A JS object stays on the JS side and wasm-placed code holds it.** An `extern class` that a `when`
declares for JS only is a parameter or a result of a JS function wasm-placed code calls, also
nullable and as the value of a `Promise`:

```ms
when (js) {
	extern class Bag {}
	extern function jsBag(label: string): Bag from "({ label: #, hits: 0 })";
	extern function jsHit(b: Bag): int32 from "(++(#).hits)";
}

@wasm
export function twice(label: string): int32 {
	const bag = jsBag(label);
	jsHit(bag);
	return jsHit(bag);
}
```

Wasm-placed code keeps it in a variable, a module variable, an array or a `Map` and passes it back
to a JS function; `a == b`, a `Map` key and `includes` mean the JS object's identity, as in the
all-JS program. The JS side keeps the object alive until wasm-placed code drops its last
reference. Wasm-placed code uses it as the all-JS program does: it calls its declared methods,
reads and writes its declared fields, writes `new URL(s)` and calls static methods such as
`URL.canParse(s)`, awaits a `Promise` one returns, passes an `AbortSignal` where an `EventTarget` is
declared (`extern class AbortSignal extends EventTarget`), and tests `instanceof` or casts with `as`
between declared JS classes, a failed `as` being the `invalid object conversion` defect. A wasm class
extending a JS class, a static field, an accessor declared on a JS class and a method used as a
value are refused by name. It is also a parameter
or a result of an exported `@wasm` function, its `Promise` result and its callbacks, nullable too,
and crosses as the object itself: JS gets back the object it passed. A `ref` or `out` of it is
refused (`drop 'ref' and return the object`), and so is a struct field of it at the boundary
(`pass it as a separate parameter`).

**A closure passed to a JS function is lent for the call.** A function-typed parameter of a JS
function wasm-placed code calls, a method of a held JS class included, takes a closure of the wasm
side:

```ms
when (js) {
	extern function jsEach(n: int32, f: (i: int32) => void): void
		from "((n, f) => { for (let i = 0; i < n; i++) f(i); })(#, #)";
}

@wasm
export function sumTo(n: int32): int32 {
	let total = 0;
	jsEach(n, (i: int32): void => { total += i; });
	return total;
}
```

The JS function calls it any number of times, recursively too, until it returns or throws, and the
closure may call JS functions and wasm functions again. The closure's parameters arrive from JS and
its result returns to JS as a JS function's result and parameters do: a bool, an integer, a float,
a string, an exported enum or a JS object, each also nullable, and a void result. Its environment
is released when the call ends, so the `onDestroy` of an object only the closure holds runs then.
A throw inside the closure reaches the JS function as an `Error` with the message; uncaught there,
the wasm caller catches it as an `Error` with the same message, and uncaught there too it reaches
the outer JS caller. A JS function that keeps the closure and calls it after it returned gets a
thrown `Error`, and wasm is not entered: `'jsStash' used the closure it was given after the call
returned: a closure is lent to a JS function for the call only`. Outside `--danger` a JS value of
the wrong type handed to the closure throws before wasm runs (`TypeError: jsMisuse: argument 1 of
closure 'f' expected string, found number`, `RangeError: jsMisuse: argument 2 of closure 'f'
expected Color, got 9`); `--danger` hands it over unchecked.

**A function JS keeps is a `JsFunction<F>`, and the wasm side owns it.** A lent closure is for a JS
function that calls it before returning. When JS stores the function and calls it later (a
listener, a timer, a handler kept in a JS object), the declaration says `JsFunction<F>` (`std/ffi`)
and the caller passes `JsFunction.from(f)`:

```ms
import { JsFunction } from "std/ffi";

when (js) {
	extern function jsListen(f: JsFunction<(n: int32) => void>): void
		from "(globalThis.onTick = #)";
}

let listener: JsFunction<(n: int32) => void> | null = null;

@wasm
export function install(): void {
	let total = 0;
	const h = JsFunction.from((n: int32): void => {
		total += n;
		console.log(`total ${total}`);
	});
	listener = h;
	jsListen(h);
}

@wasm
export function uninstall(): void {
	listener = null;
}
```

`JsFunction.from(f)` returns an owner, and JS may call the function for as long as wasm-placed code
holds a reference to that owner: here `listener`, so `onTick` works until `uninstall()`. When the
last reference goes (the variable or field is set to null or replaced, or the scope holding it
ends), the closure's environment is released, so the `onDestroy` of an object only the closure
holds runs then, and a later call from JS throws without entering wasm: `'jsListen' used a function
after wasm dropped its last reference to it`, naming the JS function that first received the owner.
Without the `listener = h` line the owner would go when `install` returns and the first `onTick`
would throw. An owner dropped inside its own running call goes when that call ends. `--release` and
`--danger` keep the check.

JS receives one function per owner: the same owner passed again, to any JS function, arrives as the
function JS already has (`===`), so JS can find and remove a listener by it, and two `from` of one
closure are two owners and two functions. The function takes a bool, an integer, a float, a
string or an exported enum, each also nullable, or a JS object, and returns void or a bool, an
integer, a float, a string or an exported enum, each also nullable. It may call JS functions and wasm functions, itself included; a throw
inside it reaches the JS caller as an `Error` with the message; outside `--danger` a JS value of the
wrong type throws before wasm runs, as for a lent closure (`TypeError: jsKeepMisuse: argument 1 of
closure 'f' expected string, found number`). A method, a constructor and a static method of a held
JS class take one too, so does a JS function that returns a `Promise`, and one declaration may take
a lent closure and a kept function. A `JsFunction` still held at exit is not reported as a leak.

The type is opaque on every backend: `.ms` code cannot call a `JsFunction`, cast it to or from `F`,
or compare two of them (only against `null`), and a plain function where one is declared is refused
with the fix: `'jsTake' parameter 'f' is a JsFunction, which JS keeps beyond this call: pass
JsFunction.from(…) of it and keep that owner for as long as JS may call it`. A program that also
calls the closure keeps it in a variable of its own. Built for C, a `JsFunction<F>` holds its
closure as a value of `F` does and releases what it captured when the last owner goes.

Two results to know:

- **The all-JS build has no ownership.** With `--wasm-placement=off`, or in a program without
  `@wasm`, `from` returns a new function that forwards to `f` and nothing is ever dropped, so a call
  after the drop runs: the example's `onTick(4)` after `uninstall()` prints `total 9` there and
  throws in the mixed build. It is the one difference between the two builds, and only a program
  that calls a function it has dropped sees it.
- **An owner that only its own closure references is dropped by the cycle collector.** A closure
  that captures the variable holding its owner, with no other holder, is unreachable on the wasm
  side: the function works until the collector finds the cycle, then throws as above; on the all-JS
  build it keeps working. Keep the owner in a place the closure does not own.

How it is built, what was not taken from the reference's owned closure and the measurements:
[`WASM.md`](WASM.md), "A function JS keeps has an owner on the wasm side".

**Refused at compile time, with the reason and the fix in the message:**

- a `view` kept past `f`;
- a module variable or a static field (not `readonly`, or holding a reference) used by both halves: `the module variable 'total' is used by wasm-placed
  function 'bump' and also by 'peek' at 9:9, which runs on the JS side: JS and wasm each keep their
  own copy of module state, so neither sees the other's changes`; a module `const` holding an
  arrow or function expression counts as a function here, so wasm-placed code may call it or pass
  it on, and a JS-side call or an export of one that reaches such state is refused with the
  function's texts (`'add' uses module state that only wasm-placed code may use, and 'jsAdd' at
  14:12 calls it on the JS side`; `wasmmix/programs/closureConstWasmOnly`, `closureConstJsCall`,
  `closureConstExported`), while a `let` holding a closure stays module state (`closureConstLet`);
  wasm-placed code reaches state through every routine it runs: a construction's constructor,
  field initializers and parent chain, a method's overriders, a user operator and a generic
  function, method or class, so `the module variable 'count' is used by wasm-placed function 'make'
  through 'C.constructor' and also by 'peek'` (`refusedSharedStateConstruct` and its siblings,
  [`WASM.md`](WASM.md) "The module-state refusal follows every way wasm-placed code runs other code");
  a member travels with its instance, so a touching member of an unexported class is exposed when
  an exported class inherits it without overriding it (`'bump' uses module state that only
  wasm-placed code may use, and 'B', which inherits it from 'A', is exported`) or JS-side code of
  the module builds its class (`… and 'mk' at <line>:<column> builds a 'A' on the JS side`;
  `refusedSharedStateInherited`, `refusedSharedStateEscape` and their siblings, [`WASM.md`](WASM.md)
  "The module-state refusal follows a member to every instance JS-side code can hold");
- a type with no copy form, as a parameter or result; each message names what crosses instead:
  a class instance (`crosses as Handle<Counter>`, or return its values as a struct), an array
  reference `T[]` (a `Vec` of bool, integer or float elements), a `Map` or `Set` (its keys and
  values as `Vec` parameters), an enum the module does not export (`Color must be exported by this
  module to cross`), an enum member type such as `Color.Red` (`declare it as Color`), a union (a tag integer and the payload, or one `@wasm` function per variant), and a function
  as a result or a struct field (a function crosses only as a parameter);
- a `Vec` of a type with no copy form, each message naming the fix: a `Vec` of `Vec` or of
  nullable elements, a `Vec` of a struct the module does not export or that has a hook or a field
  with no copy form, a `Vec` of a struct with no fields, a `Promise` of a `Vec` of strings or
  structs, and a `Vec` of strings or structs as a parameter of a callback or of a JS function
  wasm calls;
- a JS-only declaration wasm-placed code uses that is not an extern function (`'jsSide' in … cannot
  cross the JS/wasm boundary: wasm-placed code uses it, and its 'when' declares it for JS only,
  where wasm calls only an extern function`; a function with a body in a `.jms` module likewise,
  the fix naming a `.cms` or `.ms` sibling), and a JS function called from wasm whose parameter
  or result has no callback form (`the result of this JS function, which wasm-placed code calls,
  has type 'Vec<int32>'`);
- a closure parameter of a JS function that cannot be lent, each message naming the JS function and
  the parameter: a nullable one (`a closure lent to a JS function cannot be null`), one whose own
  parameter has a mode (`cannot write a variable`), one that takes or returns a function, a `Span`,
  a `Vec`, a struct or a `Handle`, or returns a `Promise`, a closure parameter of a JS function
  that itself returns a `Promise` (`a JS function that returns a Promise takes no closure
  parameter`), and a function stored in a field of a JS object (`'Button.onclick' cannot cross the
  JS/wasm boundary: it stores a function in a JS field, and a closure is lent to a JS function for
  the call only`);
- a `JsFunction` anywhere but as a parameter of a JS function, each message naming the function: a
  nullable one (`a function wasm owns for JS cannot be null: pass the owner, or declare a second
  extern function without it`), one a JS function returns or a field read gives (`a JsFunction is
  handed to a JS function and never comes back`), one written to a field of a JS object (`it stores
  a JsFunction in a JS field, which is not supported yet: declare an extern method that takes it
  until field writes are designed`), one in the signature of a lent closure or of another
  `JsFunction`, an `async` closure inside one (`the owner returns before the Promise settles`), and
  a parameter or result of an exported `@wasm` function (`a JsFunction is made by wasm code and
  handed to a JS function; it is not a parameter or result of an exported function`);
- a parameter mode with no copy form, each message naming the mode: a `ref` or `out` `Vec`
  (`parameter 'xs' is 'ref Vec<int32>', and a Vec crosses the boundary only as a copy for the
  call: take a Span to write its elements in place, or return the new Vec`), a `Span`, `Handle` or
  callback with any mode, a `ref` or `out` struct the module does not export, and a callback's own
  `ref`, `out` or `sink` parameter (`parameter 1 of parameter 'visit' is 'ref int32', and a callback
  crossing the boundary cannot write a variable of its wasm caller`);
- a `ref` or `out` parameter beside a callback parameter, because the callback would run JS while
  wasm holds the variable's copy: `it takes the ref parameter 'n' and a callback, and the callback
  runs JS while wasm holds the copy of 'n'`.

**Refused at the call, as a thrown `Error`:**

- a typed array result the wasm side still holds, whose `ArrayBuffer` another view holds, or whose
  class extends the declared one, because the copy would stop seeing the original's writes: `the
  Float32Array it returns is still held on the wasm side, so the copy JS receives would stop seeing
  its writes: return Float32Array.from(x), a copy nothing else holds`;
- a boundary call while a `view` is open, because the call could grow wasm memory: `boundary call
  while a view of Handle<VecBox<float32>> created at handleViewOpenWasm.ms:4 is open: the call
  could grow wasm memory`;
- a `Handle` used or released after its last release: `use of Handle<Counter> created at
  handleMisuseWasm.ms:8 after release`. A release while a call lends the handle waits for that call
  to end;
- two `ref` or `out` arguments that reach the same variable, one inside the other included, or one
  that names an element a `Span` argument views, because wasm writes a separate copy of each where
  the all-C program writes one variable: `both: parameter 'a' and parameter 'b' reach the same
  variable, and wasm works on a separate copy of each, so a write through one would be lost to the
  other: pass separate variables`;
- a `Handle` release inside a callback holding a `Span`, or inside `view(f)`, whose destroy grows
  wasm memory, because the open view would stop seeing it: `wasm memory grew while a Span view was
  open, so the view stopped seeing it`. A release that does not grow memory runs its destroy at once,
  as in the all-C program.

**Default (dev) builds check more.** They check argument types on the functions the entry
re-exports (a foreign JS caller passes a `ref` or `out` argument as the pair `[object, key]` the JS
backend passes, holding a value of its type), name the creation site in handle messages, and at exit print `msb leak: Handle<Counter>
created at handleLeakWasm.ms:8 never released` for each handle still held and `msb leak: callback
'visit' kept by listen at core.ms:4 never released` for each kept callback the wasm side never
dropped; `MSB_LEAKS=error` makes
that exit 1, and an exit code the program set is kept. `--release` and `--danger` keep the three
handle checks and drop the site.

The example, run as written on m1m 2026-11-08 (main `d8910b23c70`, Node 24.1.0, emcc 5.0.5), prints
`1,3,5,7` and `41` built mixed, with `--wasm-placement=off` and for C. Each other statement is a
wasmmix program under `src/test/wasmmix/programs/` (the example's parts `typedArrayResults` and
`callback`, the refusals `refused*`, `typedArrayMisuse`, `handleMisuse`, `handleViewOpen`,
`handleLeak`, the errors `callbackThrow*` and `trapPoison`). `src/test/wasmmix/check.sh` runs them
on C, JS, mixed JS + wasm and headless Chrome 149. Kept callbacks are `keptCallback*` and
`closureEnvDestroy`; a closure lent to a JS function is `closureLent*`, its refusals `refusedClosure`
and `refusedClosureField`; a function JS keeps is `jsFunctionKept`, `jsFunctionKeptDrop`,
`jsFunctionKeptSelfDrop`, `jsFunctionKeptIdentity`, `jsFunctionKeptCollector`, `jsFunctionKeptKinds`,
`jsFunctionKeptEnum`, `jsFunctionKeptWrong`, `jsFunctionKeptThrow`, `jsFunctionKeptSites`,
`jsFunctionKeptLeak` and `jsFunctionKeptRecursion`, its refusals `refusedJsFunction` and `refusedJsFunctionChecker`, and
its example, with a driver that calls `onTick` with 2, 3 and, after `uninstall()`, 4, printed
`total 2`, `total 5` and the throw built mixed (also `--release` and `--danger`), and `total 2`,
`total 5`, `total 9` with `--wasm-placement=off` (m1m, 2026-12-03, tree `dbd0221f9212`, the driver
in a second module; with the driver's calls at the top of the same file it is `topLevelJsOnlyKept`, mixed column only, its driver also printing `called`); JS-side code naming a JS-only extern beside `@wasm` functions is `topLevelJsOnly` and `jsOnlyNamedJsSide`; a callback's `Span` view is `callbackSpanViews` and `callbackSpanGrowth`; the
`ref`, `out` and `sink` rows and their refusals are `refOutScalars`, `refOutStructs`, `sinkCopies`,
`refusedModes`, `refAliased`, `keptCallbackDuringRef` and `refForeign`. On m1m 2026-11-09, main
`379c2cb440b`: all 93 programs and the units, 188/188, pass. Not run:
Windows and Linux hosts, other browsers. Design, rejected paths and
measurements, including the bench against wasm-bindgen: [`WASM.md`](WASM.md).

## Strings and Characters

Strings are immutable text values. Primitive characters and read-only byte views serve
systems work without making text storage a writable byte array.

### 0. The Index-Space Contract (normative)

Strings are **UTF-8 byte buffers on both backends** (C: `msString`; JS: byte array, the standard reference's JS model) with a cached is-ASCII flag. Over that single representation the API exposes exactly **two index spaces, separated by name** — an offset produced in one space must never be consumed by the other:

| Tier | Names | Index space | Semantics |
|------|-------|-------------|-----------|
| **TS tier** (default) | `length`, `s[i]`, `charAt`, `charCodeAt`, `indexOf`, `lastIndexOf`, `slice`, `substring`, `split`, `replace`, `replaceAll`, `padStart`, `padEnd`, `startsWith`, `endsWith`, `repeat`, … | UTF-16 code units | **TypeScript-exact.** What a TS developer reads is what they get. |
| **Byte tier** (explicit) | `byteLength`, `byteAt`, `byteSlice`, `byteIndexOf`, `asBytes`, `asString` | Raw UTF-8 bytes | The standard reference's string surface. Lexers, parsers, and binary protocols live here. |

- **`s[i]` behaves like TypeScript**: it is equivalent to `charAt(i)` and yields the i-th UTF-16 code unit as a `string`. Sole documented deviation: out-of-range yields `""`, not `undefined`.
- **ASCII fast path**: when the is-ASCII flag holds, byte index == code-unit index and both tiers run at byte speed. Non-ASCII TS-tier calls pay a UTF-8 decode walk.
- **Bridge**: `asBytes()` is a zero-copy borrow of the buffer (C: Cursor bit-cast; JS: identity). `asString()` on a `uint8[]` or a `Readonly<Span<uint8>>` decodes WTF-8 into a fresh owned string: an ill-formed sequence becomes one U+FFFD per maximal subpart, as `TextDecoder` reads it, while an encoded surrogate stays and a split surrogate pair joins, so `s.asBytes().asString()` gives back `s` even with a lone surrogate. `[0x61, 0xE2, 0x62, 0xFF, 0xC3].asString()` has the code units `61 fffd 62 fffd fffd` on C and JS (measured 2026-10-28; corpus `bytesAsStringDecodesWtf8` covers C, JS and the Raiser).
- Index assignment is not a byte-tier mutation API: strings are immutable. Use a mutable byte array when the algorithm needs writes, then decode it with `asString()`.

### 1. The `char` Primitive
MetaScript introduces `char` as a first-class primitive for **byte-tier** work: an unsigned 8-bit value (0–255).

- **Access**: `byteAt(i)` reads raw bytes; `s[i]` is TS-tier and returns a `string` (see §0). A for-of over a string yields each code point as a `string`, as TypeScript does, so `for (const c of "héllo\u{1F600}!")` runs seven times on C, JS and the Raiser; its UTF-8 bytes are `for (const b of s.asBytes())`, each a `uint8` (corpus `forOfStringCodePoints`, measured 2026-12-11).
- **Literals**: there is no char literal: `'A'` is a one-character `string`, as in TypeScript, and `const c: char = 'A'` is `Type 'string' is not assignable to type 'char'`. Write the code and convert it: `const c: char = "A".code as char` prints `A` in a template on C, JS and the Raiser (measured 2026-10-16).
- **Numeric**: `char` compares with a char or a number (`c == 65`, `c < d`) and converts with `as`, but takes no part in arithmetic: `c + 1`, `i + c` (any int, float or `number` width), `c + d`, `total += c` and `-c` are `operator '+' cannot be applied to 'char' and 'int32': a char is not a number — convert it with an explicit 'as int32'`; write `(c as int32) + 1`, and `((c as int32) + 1) as char` to get a char back (measured 2026-10-16, candidate of `wt/type-refusals`, the same refusal on C, JS and the Raiser; pinned by `checker3pass/scenarios/charArithmetic.ms`). No implicit conversion crosses between `char` and another number either: `const c: char = 65` and `const n: int32 = c` are `implicit int32 → char conversion crosses between char and a number — write an explicit 'as char'` (and its mirror) on C, JS and the Raiser. Pinned by `checker3pass/scenarios/charAcceptsOnlyChar.ms`.
- **No `as` between text and numbers**: `s[i] as int32`, `s as char`, `s as boolean` and `n as string` are checker errors (`cannot convert string to int32 — …`) on C, JS and the Raiser, as in TypeScript and Nim; read `s.charCodeAt(i)` or `s.byteAt(i)`, or format with `String(n)`. `"0xff" as bigint` still parses. Measured 2026-10-06, pinned by `checker3pass/scenarios/textConversions.ms`.
- **Codepoints use `int32`, not `char` or `uint32`**: `char` is 8-bit (only U+0000–U+00FF). A full Unicode codepoint is 21-bit, so hold it in `int32` — the type `.code`, `s.charCodeAt(i)`, and `fromCodePoint()` all speak, matching Go's `rune`. Prefer `int32` over `uint32` here: signed stays cast-free with those APIs and leaves `-1` free as an "invalid/absent" sentinel, whereas `uint32` buys only a compile-time non-negativity guarantee at the cost of an `as uint32` cast at every codepoint boundary.

```typescript
const c: char = "A".code as char;   // A
const s = "héllo";
const first = s[0];        // "h" — string, TS semantics
const b: int32 = s.byteAt(1); // 0xC3 — first byte of é, byte tier
```

### 2. Length and byte length
A `let` binding may be rebound; that does not make the string's contents mutable. String
operations such as `slice` and `replace` return strings rather than granting writable access.

- **`.length`**: Returns the number of characters (UTF-16 code units), matching TypeScript behavior.
- **`.byteLength`**: Returns the raw number of bytes in the UTF-8 buffer (Systems-optimized).
  A `Buffer` is Node's: `class Buffer extends Uint8Array` (`std/core/buffer/type.ms`), a view over an
  `ArrayBuffer`, so `buf.length` and `buf.byteLength` are numbers that count its bytes:
  `Buffer.fromArray([0xE2, 0x82, 0xAC, 0x41]).length` is 4. It is not a `uint8[]`: `const a: uint8[] = buf`
  is `Type 'Buffer' is not assignable to type 'uint8[]'` and `arr as Buffer` is `cannot convert uint8[] to
  Buffer — an array is not a Buffer; read an element or its length`. It passes where a
  `Readonly<Span<uint8>>` is expected without a copy. Like Node's Buffer it prints as text, serializes as
  `{ "type": "Buffer", "data": [...] }` and inspects as `<Buffer 61 62 63>`:

  | Use of `buf` | Result |
  |---|---|
  | `${buf}`, `String(buf)`, `"" + buf`, `buf.toString()` | the bytes decoded as UTF-8, an ill-formed byte as U+FFFD (Raiser: WTF-8, an encoded surrogate stays) |
  | `JSON.stringify(buf)`, a field of type `Buffer` | `{"type":"Buffer","data":[97,98]}` |
  | `console.log(buf)`, a field or array element | `<Buffer 61 62 63>`: lowercase hex, at most 50 bytes, then ` ... N more bytes` (`1 more byte`) |
  | `buf.slice(a, b)`, `buf.subarray(a, b)` | a `Buffer` over the same bytes, as Node's (writes through either show in both) |
  | `Buffer.from(buf)` | a copy |

  Measured 2026-11-24 with the installed `msc` (`~/.metascript/BUILD` binary `5bacb4cbbd6`), one program on C and `--target=js`, same output on both: `b = Buffer.from([97,98,99,100]); s = b.slice(1,3); s[0] = 120` printed `b[1]` 120, `s.buffer === b.buffer` true, `s.byteOffset` 1, `${b}` `axcd`, `JSON.stringify(b)` `{"type":"Buffer","data":[97,120,99,100]}`, `console.log(b)` `<Buffer 61 78 63 64>`, `b instanceof Uint8Array` true, and a `Buffer.from(b)` copy written at 0 left `b[0]` 97. Not measured: the Raiser, `JSON.stringify` of a `Buffer[]` (refused by `jsonValueOf` when last measured 2026-10-31), the integer view fields of lane `std-ms-string-buffer2`, which is not on `main`.
- **`.unicodeLength`**: Returns the number of actual Unicode code points.

```typescript
let buf = "🚀";
console.log(buf.length);        // 2 (TS compatibility)
console.log(buf.byteLength);    // 4 (UTF-8 bytes)
```

### 3. Zero-Copy String Views (`Readonly<Span<char>>`)
To avoid heap allocations when parsing or processing strings, MetaScript allows viewing a `string` as a read-only `Span<char>`.

- **Zero-Copy Slicing**: Slicing a string with `..` (exclusive) or `...` (inclusive) performs pointer arithmetic instead of a heap copy; the slice is a `Readonly<Span<char>>`.
- **Unified Params**: Functions taking `Readonly<Span<char>>` accept a `string`, a string slice and a `Span<char>` zero-copy.
- **Read-only**: a string is immutable, so it never reaches a writable `Span<char>` — an argument, a local, an assignment, a `this` receiver or a generic `Span<T>` refuses it (`cannot view 'lit' as a writable Span — a string is immutable; a view that only reads is Readonly<Span<T>>`), and a write through a string slice is E24.
- **Storage**: read-only does not make a borrowed view owning. `Span<char>` and `Readonly<Span<char>>` are fields only of a struct, and that struct is then a view itself (NIM-REF CK-140): it cannot be a class field or a type argument of a class, a module-level `let`, an array or tuple element, or held in an async result; a function returns it only when every view in it comes from its first parameter (NIM-REF CK-184), and not when that parameter belongs to the call (`sink`, `Owned`, a by-value `T[N]`, or a fixed array inside a struct passed by value, which C copies when the struct is small: `'a' is owned by the call, so it is freed at the return`); a view call whose first argument is a temporary that owns storage (a literal, a cast, a ternary or a call result holding an array, a string or a class) borrows from that temporary, so its result lives only in the block that made it (`'w' borrows from a temporary that ends with its block`, `cannot borrow from a temporary`); a view taken from a temporary built inside one arm of `?:`, `match`, `??`, `||` or `&&` ends with its statement (`'r' borrows from a temporary made in a branch`), while an arm that is itself the temporary (`k > 0 ? a : fill(64, 9)` into a bare view) keeps its block; and a value that holds a view is never written through a `ref` or `out` parameter (`'r' is a ref or out parameter, so a view cannot be written through it`), while a `this ref` method still changes the struct's other fields (an in-place change for the caller when every field is a number, boolean, char, enum or a view of those), and the address of such a parameter cannot be taken (`r as Ptr<W>`: `'r' is a ref or out parameter that holds a view, so its address cannot be taken`). Elsewhere use a parameter or a local whose source outlives the view. The cases live in `handoff/viewStructStorage.ms`, `viewStructBorrows.ms`, `viewStructWrites.ms` and `viewStructTemporaries.ms` (C and JS, candidate of `wt/fix-view-field-escape`, 2026-11-01): `function mk(): Tok { const s = "ab".repeat(40); const t: Tok = { text: s }; return t; }` is `'s' escapes its stack frame: 'mk' returns Tok, a struct that holds a view, so what it views must come from its first parameter`, and so are a field write `c.bytes = xs` and `return { ...t }`; `class Keep { c: Chunk; … }` is `field 'c' of 'Keep' cannot hold Chunk, a struct that holds Readonly<Span<uint8>>`; an unannotated `async` function returning one is `a return value of type Promise<Chunk> cannot hold Chunk, a struct that holds Readonly<Span<uint8>> inside it`; reassigning `o.data` while a view `o.view()` returned is read is `cannot borrow 'c': what it borrows from ('o')`. A view struct local built from a temporary and returned (`const c = wrapC([7, 7]); return c;`) is `'c' borrows from a temporary: 'mk' returns Chunk`; a `finally` or `defer` that changes the first parameter after a return that views it is `'a' is changed at … by a finally or defer that runs after the return`; `class Sub extends Holder<Chunk>` is `type argument 'Chunk' of 'Holder' cannot hold Chunk, …`; a generic struct that holds a view struct (`Pair<Chunk>`) is a view, so changing its source while it is read is `cannot borrow 'p'`, and so is reassigning a class field reached through a struct argument (`s.o.data`) while a view `s.view()` returned is read; a field taken by destructuring (`const { c } = p`) or a `match` arm stays a borrow of its source, so changing `xs` while it is read is `cannot borrow 'c': what it borrows from ('xs') is potentially changed`. Corpus `viewStructFromFirstParam` runs the legal forms (a struct built from the first parameter, a `this` slice of it, a spread copy, a `this ref` method that advances a field, a class method's view of `this`) and prints `buf 3 1 6`, `info 2 7`, `tag 4 c`, `refs 9 5 5`, `box 8 owner 7` on every lane.

```typescript
function parseIdent(view: Readonly<Span<char>>): int32 {
    return view.length as int32;   // process characters without allocating tiny strings
}

const source = "function main()";
parseIdent(source[0...7]); // Zero-copy view of "function": 8
parseIdent(source);        // 15
```

Measured 2026-10-05 on C and JS (handoff `storageMutability` "a string reaches only a read-only Span, its slices too"). Before, a write through such a view hit the literal's read-only bytes (SIGBUS) or changed a built string on C only.

Rechecked 2026-10-06 on Windows x64, compiler core `bca7f3e6`: the corrected
`storageMutability` file passes 16/16, checking C and JS acceptance/refusal. A native
and JavaScript caller reading a literal, a built string, slices, a local view, a generic
reader and a read-only receiver prints `104 120 101 3 5 104 114 e` on both.
The former accepted fixture declared a view field and was itself invalid; that case is
now tested as a storage refusal, without weakening the compiler. Other backends were
not rerun for this fixture correction.

### 4. Borrowed References (`Borrow<T>`)
To achieve peak performance with large structs, MetaScript provides the `Borrow<T>` type (similar to the standard reference `lent T` pattern).

- **Purpose**: Avoid memory copies when accessing large objects or array elements.
- **Behavior**: A `Borrow<T>` local or parameter holds the address of a variable, field or element; every read goes through it, so `b.field`, `b[i]`, `b.length`, `b + 1`, `b == x` and `${b}` read the place as it is now. Copying it out (`const c = b`) copies the `T`. A `Borrow` of a class or array is that reference itself, so a `Borrow` returned through a parameter (`self(): Borrow<this>`, `head(xs)`) and forwarded again stays valid after the callee returns, on C and the Raiser VM alike (corpus `1231-borrowReturnOfReferenceParam`).
- **Returned views**: `sort()` and `reverse()` return a `Borrow` of the array they reorder, so `a.sort() === a`. On a `Vec<T>` receiver the view has the type `Vec<T>`; storing it where a `T[]` is owned (a field, a return, a `push`) is refused with "Type 'Vec<number>' is not assignable to type 'number[]' — memory layout differs". Copy it (`[...v.sort()]`) or keep it as a `Vec<T>` (`let k: Vec<number> = v.sort()`). Measured 2026-10-31 on C and JS with msc c9670868a.
- **Safety**: read-only: `b = …`, `b.x = …`, `b[0] = 5` (also on a `Borrow<int32[]>` or a class), `b.push(…)` and passing `b[0]` to a `ref` parameter are refused; write through the source or a `ref` parameter. The initializer must be a variable, field or element: a call result or literal is refused. While the local is in use, a change of its place (`n = 2`, `n++`, `s.x = 5`, `xs[0] = 7`, a `ref` argument) or of the storage it lies in (`xs.push`, rule 4 of Span below) is refused; capturing it in a closure is refused.

```typescript
struct LargeData { a: int32; /* many fields */ }
const data: LargeData[] = [...];

// No copy: 'item' is the address of the element
const item: Borrow<LargeData> = data[0];
```

The readonly/lifetime rules above describe the intended Borrow contract, not complete
coverage: on installed binary/support `56ad1fdf80f`, Borrow-returning calls accepted writes/ref
uses that Borrow locals/parameters rejected. See the [bounded enforcement finding](CONTRACTS.md#bounded-findings-not-new-features).

Measured 2026-10-08, C, JS and the Raiser alike: corpus `borrowLocalReadsThroughAddress` prints `card=3/2 scalar=8/true/7 text=5/hello!/true struct=6/10 class=5 field=5/12 element=3 param=16 generic=4/x copy=7 alias=9/7 temp=5/8/4 nested=2` on each, covering scalar, string, struct, array and class `T`, local, field, element and parameter sources, a generic instance, a change through an alias or a callee (`alias=9/7`) and a temporary argument to a `Borrow<T>` parameter.

### 5. Reference Types (`Ref<T>` and `Ptr<T>`)

`Ref<T>` boxes a value in managed storage. `Ptr<T>` is a raw address; it does not imply
heap allocation, retention or a checked lifetime. Do not confuse either with the `ref`
parameter mode. Boundary/proof limits are in [Advanced contracts](CONTRACTS.md#pointerview-tools-which-side-which-proof).

| Type | Semantics | Lifecycle | C Mapping |
|------|-----------|-----------|-----------|
| `Ref<T>` | Heap-allocated, reference-counted | Automatic (DRC) | `T*` to a counted cell |
| `Ptr<T>` | Raw address; allocation is independent | Does not own/retain the target | `T*` (raw) |

- **`Ref<T>`**: A managed heap pointer. The DRC system automatically inserts `=destroy`, `=copy`, and `=sink` operations. `T` is a value type (a struct, a number, a string); a class or interface `C` is refused, because its value is already a counted reference: write `C` (§Class = `Ref<Object>`).
- **`Ptr<T>`**: A raw address whose target must remain valid for every use. Type checking does not establish allocation extent, retention or arbitrary foreign effects. Do not choose it merely to suppress managed ownership.

```typescript
// Explicit Ref — heap-allocated with automatic RC
const node: Ref<ASTNode> = { kind: "binary", left: a, right: b };

// Ptr for C interop — the @include'd header declares the C symbols
@include("stdlib.h")
extern function malloc(size: uint64): Ptr<void>;
extern function free(p: Ptr<void>): void;
```

Without the `@include`, a call to either extern fails the C compile with
`call to undeclared function` — an extern binds a C symbol, it does not
declare one. Match the parameter type to the header too: `size: uint64`
(`size_t` on a 64-bit target only; wasm32's is 32 bits, so import `size_t` from a `.h` where the
code must build there), not `number` (a `double` the C prototype rejects). Verified
2026-09-30 with `msc run` on exactly this shape (malloc, two byte writes
through `buf as Ptr<uint8>`, free): prints `42|7`. C backend only — extern
C functions have no JS linkage.

#### Taking an address: `x as Ptr<T>`

`x as Ptr<T>` keeps the two meanings the reference spells `addr x` and `cast[ptr T](x)`: a value stored
inline (a struct, a sized array, a tuple) or a Span element is addressed; an integer is the address it
holds, read as before (`address as Ptr<Pubkey>`, `(address + 96) as Ptr<T>` in std/solana). The rules
live in `checkPointerAddress` (`src/checker/pointerAddress.ms`); the JS and Raiser VM refusals in
`byteViewRefusal` / `pointerOpRefusal` (`src/checker/byteViews.ms`).

| Written | Native (C) | JS | Raiser VM |
|---|---|---|---|
| `s as Ptr<S>`, `xs[i] as Ptr<S>`, `s.f as Ptr<F>` for a struct, sized array or tuple | address of the location | `[base, index]` location | the object |
| `view as Ptr<T>` (`Span<T>`) | `&view[0]`; an empty span raises the bound error | same, raises the same | a VM location of element 0; raises the same |
| `view as Ptr<void>` | the data pointer, `null` for an empty array | refused | refused |
| `s as Ptr<U>`, `U` not the type of `s` | `cast[ptr U](addr s)`: a struct `{ a: 258 }` reads `2 1` | refused at compile time | refused, traps |
| `n as Ptr<T>` for an `int64` or `uint64` (an imported scalar over one, such as `size_t`, included), or an integer literal or constant expression of untyped literals (`0x1000 as Ptr<uint8>`, `(base + 8) as Ptr<uint32>` for `const base = 0x1000`), which converts as a 64-bit integer | the address `n` holds (`cast[ptr T](n)`), unchanged | refused at compile time | refused, traps |
| `n as Ptr<T>` for a typed value of a narrower integer (`const n = 16 as int32`, `int32`, `uint32`, `int16`, `uint8`, …, an imported scalar over one such as `extern type AtomicInt32: int32 from "_Atomic int"`) | refused at compile time: ``an address does not fit in int32; widen an integer that holds one first (`x as uint64 as Ptr<int32>`), or pass a `let` variable to a `ref` parameter to give its address``; before 2026-12-01 a cast of the value (`((_Atomic int*)ctr)`) | the same checker rule | the same checker rule |
| `p as Ptr<U>` for a pointer `p` | a pointer cast; `Ptr<Ptr<T>>` is `T**` | same pointee only | same pointee only |
| `x as Ptr<void>` for a float or a boolean | refused at compile time: only an integer holds an address | the same checker rule (not run) | the same checker rule (not run) |
| `p as int64` / `p as uint64` for a pointer | the address as an integer (`null` reads 0) | refused (measured for `int32`) | not measured |
| `p as int32` (or any narrower integer, a float, a boolean) | refused at compile time: the address does not fit; before 2026-11-07 a C compile error | refused | the same checker rule (not run) |
| `b as Ptr<void>` for a `B \| null` | the pointer, `null` for null (before 2026-11-07 an internal error on C; corpus `nullableClassAddress`) | same | same (corpus `nullableClassAddress`) |
| `return b as Ptr<void>` for a class parameter `b` | the pointer, but the object leaks one count (ledger `alloc=1 destroy=0`): inbox `2026-11-07-returned-class-to-ptr-cast-leaks-object` | not measured | leaks the same way |
| a `const` binding or value-type parameter of a struct | `Readonly<Ptr<S>>`: reads compile, a write is refused | same | same |
| a call or a literal of a struct (`mk() as Ptr<S>`) | refused: no address | refused | refused |
| `xs as Ptr<U>` for `T[]` / `string`, `U` not the handle type and not `void` | refused, as the reference refuses casting a `seq` (`isCastable`); write `xs as Span<T> as Ptr<…>` | refused | refused |
| `view as Span<U>`, `U ≠ T` | refused, as the reference refuses `cast[openArray[U]]` | refused | refused |
| `p + n`, `q - p`, `p < q`, `p[i]` with `i ≠ 0`, `p += n` | pointer arithmetic | refused: no address arithmetic | refused, traps |
| `p[a..b]`, `p[a...b]` for `Ptr<T>`, `T` not `void`; bounds of any integer type | a `Span<T>` of the `b - a` elements at `p + a`, no copy (`Readonly<Span<T>>` from a `Readonly<Ptr<T>>`). The end is trusted as the length; `a < 0`, `b < a` or a `uint64` end past `int64` raises `slice a..b out of bounds (length b)` | refused: `cannot slice a pointer` | refused, traps |
| `p == q`, `p[]`, `p[0]`, `p.f` | as C | location identity and access | location identity and access |

A pointer slice is how a C `(const uint8_t* bytes, size_t n)` pair becomes a view: `bytes[0..n]`. It borrows
like any Span (§Spans): it must not outlive the memory behind the pointer. Measured 2026-10-28 on Linux
(oci-u), C and `--danger`: corpus `pointerSliceViewsLibcBytes` (libc `malloc`/`memset`/`strlen`; `size_t`,
`int32`, inclusive and computed ends, a write C reads back, a read-only view) prints `6 hhXhh 5|hX|Xhh|504`;
`pointerSliceLengthNegative` and `pointerSliceLengthOutOfRange` stop with `slice 0..-2 out of bounds (length -2)`
and `slice 0..-1 out of bounds (length -1)` on C. Not run: `--os=emcc`, macOS, Windows.

A `ref` / `out` argument of any type reaches the caller's location on the Raiser VM too (`RegAddr`,
`ElemAddr`, `FieldAddr`, `GlobalAddr`; `src/codegen/raiser/CLAUDE.md`).

The plain-struct pointer arrays exercised here hold uncounted addresses: before,
`const slots: Ptr<Pet>[] = [a as Ptr<Pet>]` aborted at scope exit by decrementing
a stack address. This is not a blanket rule for every `Ptr<T>`; follow the counted-pointee materialization
owner named below rather than inferring a rule from these plain-struct cases.

Measured 2026-10-03 on tree `ee6fccbb` with `msc run` (C, `--gc=orc`, `--target=js`,
`--target=raiser`): corpus `679-typedPointerLocations` (every lane) and
`691-nativePointerAddresses` (native lanes) print their oracles; `src/test/c/pointerAddress.ms`,
`src/test/js/byteViews.ms` and the raiser engine tests in `src/codegen/raiser/eval.ms` hold the
refusals. Before, on installed `e5e932d0`: `uint8[] as Ptr<uint8>` read the array header
(`2 0`), and on JS a byte view printed `[object Object]` and `p + 1` gave `NaN`. The integer forms
of std/solana and Hibernal (`address as Ptr<Pubkey>`, `records[seat] as Ptr<PetAccount>`,
`(address + 24) as Ptr<uint64>`) print the same as installed `e5e932d0` (`i1 9 6 8 7 6`).

The narrow-integer refusal, measured 2026-12-01 on a candidate of `wt/fix-scalar-as-ptr` (rtx, Linux): `ctr as Ptr<AtomicInt32>` on an `extern const ctr: AtomicInt32`, `x as Ptr<int32>` on an `extern const x: int32` and on a `let y: int32` each give the message above, where the installed build compiled them to a cast of the value; `extern let ctr: AtomicInt32` passed to a `ref p: AtomicInt32` parameter emits `atomic_fetch_add_explicit((&(ctr)), 1, 5)` (`src/test/c/importedScalarSpelling.ms`). A literal or constant address still converts on that candidate: `0x1000 as Ptr<uint8>`, `4096 as Ptr<void>`, `(0x1000 + 8) as Ptr<uint32>` and `(base + 8) as Ptr<uint32>` for `const base = 0x1000` check and emit `((uint8_t*)4096)`, `((void*)4096)`, `((uint32_t*)4104)`, while `const n = 16 as int32; n as Ptr<void>` is refused. A candidate `msc check` of the 137 std, corpus and compiler files that write `as Ptr<` raised it nowhere. Not covered: a `distinct int32` (`d as Ptr<int32>` still casts), and an imported scalar over a 64-bit base (`AtomicInt64: int64`), whose `as Ptr<T>` is the integer cast above; an `extern const` scalar has no address spelling (`ref` refuses a const), so declare it `extern let`.

Checked again on 2026-10-04, source tree
`de24e7b64206d38fb57f76d36cf1a3c3086b3b9a`: a same-element
`Span<Ptr<T>> as Ptr<Ptr<T>>` addresses the pointer slot, not its pointee.
Corpus `679-typedPointerLocations` prints its `slots 5 66` oracle on C, JS and
the Raiser VM after replacing a slot and writing through the selected pointer.
An empty pointer span stops at that conversion with `index 0 out of bounds
(length 0)` on checked C and JS, and the corresponding array-bound error on
the Raiser VM. Native `--danger` retains its deliberate unchecked-index mode.
`pointerLocationTransfer` also matches on C/DRC, C/ORC, JS and the Raiser VM;
see [Raiser's measured location matrix](RAISER.md#memory-model). Raw-pointer
escape and invalidation by storage growth are checked separately (below).

The suspension result above is not a general lifetime-safety claim. A nested
`function` or `const` arrow inside an `async` function or a generator is rebuilt
at each resume and never stored in the frame (NIM-REF TR-35). Measured
2026-10-05 with `--gc=drc`, ASan and `-DMS_DRC_LEDGER`, generator and `async`
alike: a routine made before a suspension, between two, still in scope when the
caller stops early, inside a suspending loop, called by a sibling routine,
capturing a string, capturing a local of its own state, or yielded out balances
its frame and closure environment; before, each left the frame and one
environment undestroyed, on `0f1ecc06` as well. Corpus
`928-stateMachineClosureShares` pins these under SAN.

Not covered by the frame's own release, so only the cycle collector frees them (measured under
`--gc=orc` on 2026-10-05, not re-measured in the one memory mode): a
closure held in a `let` that is alive at a suspension, and a routine that
captures a per-iteration binding of a suspending loop. Both are values the frame
stores; the standard reference leaks the `let` case under ARC as well.

Rejected: a refusal of only the direct `Span<T> as Ptr<U>` cast on JS — an intermediate typed
pointer (`span as Ptr<T> as Ptr<void> as Ptr<uint8>`) bypassed it, and the Raiser VM (including
`@comptime`) read the element object as the byte (`r1 [object]`, a comptime fold of `258`'s first
byte to `1`). A runtime pointer offset on JS (throw when the storage is not an array) was dropped
too: the reference's JS backend has no pointer arithmetic, so it was a mechanism of our own. Rejected too: reading an integer variable's own address for `n as Ptr<T>` (a draft of
this arc). It silently turned std/solana's `load(123456)` from reading memory at `123456` into
returning `123456`, so the integer keeps the reference's `cast` meaning.

Checked since 2026-10-06, alike on C, JS and the Raiser VM (the checker refuses before any backend):

- **A local's address stays in its frame.** The address of a local or value parameter (or of a
  struct field or sized-array element inside one), and any local or struct value holding it, may not
  reach a `return`, a module-level variable, a `ref`/`out` parameter, a field or element of heap
  storage, or a `sink` argument such as `push`:
  `'s' escapes its stack frame: the address taken at 2:57 reaches the return value, which outlives the call`.
  Passing it to a call (`bump(s as Ptr<S>)`, an FFI `extern`) stays legal. The address of a `T[]`
  element or of a `ref` parameter's location is not frame storage and may be returned.
- **An address into array storage is refused while that storage can move.** A `Ptr<T>` local taken
  with `xs[i] as Ptr<T>` or `view as Ptr<T>` follows the view rule of §Spans (rule 4): a `push`, a
  reassignment of `xs` or a `ref`/`move` hand-off while the pointer is still read is refused (`pointer 'p' addresses storage of 'xs', which is potentially changed at 2:111 while 'p' is in
  use`). Writes into the slot (`xs[0].n = 3`, `s = { … }`, `s.name = "c"`) and growth after the last
  read stay legal. The arena pattern below is unaffected: an `interface` element converts to `Ptr<T>`
  without `as`, points at the object rather than the slot, and survives growth (ASan clean).

Before, on `b4c92597`: returning a local's address printed `q11 0 143` on C and `q11 5 143` on JS
and the Raiser VM (ASan: stack-use-after-return); a pointer into a `T[]` that grew printed garbage
on C and `9` on JS (ASan: heap-use-after-free). Still not checked: an address handed to a closure,
or returned through a call (`identity(s as Ptr<S>)`).

#### Non-owning links need a teardown proof

A stored back edge and a temporary data view have different lifetime requirements. An arena
owning all nodes does not by itself establish that every stored edge is cleared before its
target dies, or that traversal/destruction may dereference it in any order. The former raw-
Ptr linked-list example is retired, not a checked recipe to replace mechanically with Cursor.
Current non-ownership and proposed checked back-edge designs must remain distinct; see
[the internal proof boundary](CONTRACTS.md#internal-proof-boundary-both-ends-are-metascript).

Ownership materialization is a separate question: `sinkClassify` in
`src/analyzer/classify.ms` owns counted-pointee treatment at sink/return boundaries. That
operation does not prove arbitrary raw-address validity or stored-edge teardown.

#### Class = `Ref<Object>` (Sugar)

The `class` keyword is syntactic sugar. Internally, a class declaration produces a `Ref<Object>` type — a reference-counted heap pointer wrapping a value-type struct.

```typescript
// What you write:
class Point {
    x: number;
    y: number;
}

// What the compiler sees internally:
//   Point = Ref<{ x: number; y: number }>
//
// - The inner struct is a value type (like a struct)
// - The Ref wrapper adds heap allocation + RC
// - `new Point(1, 2)` allocates via msAllocTyped and returns a Ref
```

This means:
- **`interface`** declares a **reference type** — heap-allocated, passed by pointer, reference-counted (like class)
- **`class`** declares a **reference type** — heap-allocated, passed by pointer, reference-counted, with methods
- **`struct`** declares a **value type**; passing/ABI optimization does not grant write-back. Use the explicit [parameter modes](#parameter-modifiers).
- Users can write `Ref<T>` to box a value type and `Ptr<T>` for memory they manage. `Ref<C>` for a class or interface `C` would box a reference, so the checker refuses it at the type. Measured 2026-11-01 on C and JS (candidate of `wt/fix-ref-of-class` over main `98676df2eb8`): with `class P`, `const r: Ref<P> = a` and a `Ref<P>` parameter give `error: Ref<T> takes a value type, got 'P': a class value is already a counted reference, so write 'P'`; with `interface I`, a `Ref<I>` parameter gives `... got 'I': an interface value is already a counted reference, so write 'I'`. The build before the fix compiled all three, printed `class alias 3 3 same true` on JS and panicked on C (`member access within misaligned address`). A generic that builds such a Ref is refused where it is instantiated, measured the same way: `struct Box<T> { r: Ref<T>; }` used as `Box<P>` gives `Ref<T> takes a value type, but 'Box<P>' binds T = 'P': a class value is already a counted reference` (before: C panicked with `member access within null pointer`, JS printed `gs 3`); `set<P>(a, a)` for `function set<T>(r: Ref<T>, v: T)` gives `... but 'set<P>' binds T = 'P' ...` (before: `gx 0` on both); `new H(new P())` for a class `H<T>` with a `Ref<T> | null` field gives `... but 'H<P>' binds T = 'P' ...`; and `mk(new P())` for `function mk<T>(v: T): T { let r: Ref<T> | null = null; return v; }` gives `... but 'mk<P>' instantiated at 3:13 binds T = 'P' ...` while `mk(1)` and `Box<S>` for a struct `S` still run (`values 1 1 5`). An inferred `set(a, a)` still compiles and prints `gf 0` on both builds: inference binds `T` to the body of `P`, so `Ref<T>` there is `P` itself and no Ref is stacked; writing through it (`r[] = v`) is refused with `this operand is P, which is already a reference: use it without '[]'`.

| Declaration | Internal Type | Allocation | Passed As |
|-------------|--------------|------------|-----------|
| `interface Foo { ... }` | `Ref<Struct>` | Heap (RC) | `Foo*` (pointer) |
| `class Foo { ... }` | `Ref<Struct>` | Heap (RC) | `Foo*` (pointer) |
| `struct Foo { ... }` | `Struct` | Value storage; ABI is not write-back permission | See parameter modes |
| `const x: Ptr<Foo> = ...` | Raw address | No allocation implied | `Foo*` (pointer) |

#### Nullable Pointers

A bare `Ref<T>` or `Ptr<T>` does not accept `null`; nullability is opted into with `| null`, and
the result needs no `Maybe<T>` wrapper (here `TreeNode` is a struct, so `Ref<TreeNode>` boxes it):

```typescript
const node: Ref<TreeNode> | null = findNode(tree, key);
if (node !== null) {
    // node is non-null here
    process(node);
}
```

`Ref<T> | null` and `Ptr<T> | null` are laid out as a bare `T*`, with null as the zero pointer, but
the checker keeps them apart from the bare types. Measured 2026-09-24 (wt/c-ffi build over main
`1b21109c`), with `struct P` and `class N`; the `Ref<N>` column re-measured 2026-11-01 with `struct N`, since a class is refused inside `Ref<T>` (C and JS: `Type 'null' is not assignable to type 'Ref<N>'`, `got null, expected Ref<N>`, and `nullable true true` for both `| null` forms):

| form | bare `Ptr<P>` / `Ref<N>` | `Ptr<P> \| null` / `Ref<N> \| null` |
|---|---|---|
| `const q: T = null;` | error | ok |
| `f(null)` for `function f(p: T)` | error | ok |

An uninitialized `let q: Ptr<P>;` was accepted in that measurement. Cursor nullability was
not measured there; do not infer its rule from the Ref/Ptr matrix.

A struct value passed to a `Ptr<S> | null` parameter of an `extern` C function (hand-written or
imported from a header) is passed by address, valid for the call, as a `Borrow<S>` argument is
(corpus 805, 807). Every other place refuses it: a MetaScript function, method or closure with
that parameter ("… its address is taken implicitly only for an extern C function; declare the
parameter 'ref x: S' or 'x: S'"), a struct of another type, and the initializer of a
`Ptr<S> | null` variable ("… its address is never taken implicitly"). Measured 2026-09-25.

#### Lifecycle hooks of a type

A struct, a distinct type or a class takes over a lifecycle operation by declaring a hook, as a
method of the class or as an extension function in the module that declares the type
(`function onDestroy(this x: T)`). The six names are `onDestroy`, `onCopy`, `onMove`, `onMoved`,
`onTrace` and `onClone`; user hooks run where the DRC runs, so on C and never on JS. A hook is
bound to its type where it is declared (reference `bindHookToType`, semstmts 2182-2198) and an
error at the declaration names the rule it breaks, so a hook the compiler accepts is a hook that
runs. A declaration outside the module of its type is refused: `type bound operation 'onDestroy'
can be defined only in the same module with its type (S)`.

Every hook declares one of these parameter lists and returns nothing, except `onClone`. Measured
2026-10-04 on tree `40b074a9ac6ea91aee90c93caa8a9411a72138f7`, C and JS, with `struct S`:

| hook | parameters after the receiver | returns | runs when |
|---|---|---|---|
| `onDestroy`, `onMoved` | none | nothing | the value dies; the moved-from side of a move |
| `onCopy`, `onMove` | `y: T`, the receiver's own type | nothing | a copy; a move into a destination |
| `onTrace` | `env: Ptr<void>` | nothing | the cycle collector, for a type that can form a cycle |
| `onClone` | none | `T` | a copy into a sink position (below) |

Anything else is `signature for 'onDestroy' is wrong: it takes the receiver only, 2 parameters
declared`, `… its second parameter is 'int32', the source value is the receiver's own type`, `… it
returns 'int32', a hook returns nothing` or `… a clone is a new value of the receiver's own type`
(`bindTypeHook` semstmts 2219-2258, `bindDupHook` 2200-2217). A return type left to inference is
checked after the body, and for a generic hook where it is instantiated. Before the check a
second `onDestroy` parameter failed in the C compiler (`too few arguments to function call,
expected 2, have 1`), a wrong `onCopy` source type failed there or compiled, and a value returned
from `onDestroy` was accepted and ran (control `./msc`).

A value still in a garbage cycle when the program exits is not collected, as in the reference, so
its `onDestroy` and `onTrace` do not run. A program that needs them calls `collectCycles()` from
`std/runtime` before it ends; on JS and the Raiser it does nothing. Measured on C by train t10zw
(2026-10-26, main d58d26aaa): corpus `cycleHookNotRunAtExit` prints no hook line, and
`collectCyclesRunsCycleHook` prints it once, both also after an `await`. A build with the DRC
ledger still collects at exit, so the SAN lane can tell a leaked cell from a floating cycle.

The receiver names the type the hook belongs to, and the checker refuses a hook whose receiver
cannot be that type, with an error that names the hook and the shapes it takes. A class or an
interface is held by reference, so it is never copied, moved or cloned by value: `onCopy`,
`onMove`, `onMoved` and `onClone` on one are refused (`'C' is a class, its values are shared by
reference …`), and `onDestroy` and `onTrace` are the hooks it takes. A distinct type follows the
struct column (`distinct int32` and `distinct string` with `onDestroy`; `onCopy`, `onMove` and
`onMoved` through `this ref x: Fd`; `onClone` through `this x: Fd`).

| receiver | on a struct or distinct type | on a class or interface |
|---|---|---|
| `this x: S` | `onDestroy`, `onClone` | `onDestroy`, `onTrace` |
| `this ref x: S` | every hook but `onClone` | refused |
| `this x: Readonly<T>` | `onDestroy`, `onClone` | `onDestroy` |
| `Ptr<T>`, `Ref<T>`, `Cursor<T>`, `Borrow<T>`, `T[]`, `T \| null`, a primitive, an enum, an alias of the type | refused | refused |

A bare generic parameter is refused too. A hook that writes its receiver (`onCopy`, `onMove`,
`onMoved`, `onTrace`) takes a struct by reference, because `this x: S` would be a copy of the
destination; a class receiver already is the reference, so `this ref x: C` would point
at that reference (`onDestroy` read its own parameter through a misaligned address and crashed at
scope exit, measured before the check, `--gc=drc`).

A type with a hook is a managed type even when it holds nothing managed (reference
`normalizeTypeHook` marks `tfHasAsgn`, semstmts 2163-2180): its scope exit calls the hook for a
struct with only `int32` fields, a generic instance of one and a `distinct int32`. Before, those
declarations compiled and the hook never ran, and a struct or class holding a string lost its hook
whenever a generic from another module (`Map<string, T>`) lifted the type first, because the
per-module extension registry hides a hook from every module but the one that declares it. The
hook is now found through the declaration of the type (`bindLifecycleHook`, `checker/resolvePass.ms`).
Corpus `userHookReachesEveryLift` prints the hooks that ran, `fd fdArray fdField handle mapClass
mapShared mapStruct name slot` on C under `--gc=drc` and `--gc=orc`, and nothing on the control
built from `99d28088c`. A hook on a distinct type replaces the base type's operation for that
type, as the reference's `tyDistinct` arm does (liftdestructors 1193-1199).

`onClone` is the reference's `=dup`: a copy into a sink position calls it instead of `onCopy`
(injectdestructors `passCopyToSink` 479-520). Measured on both compilers with a struct of an
`int32` and a string, the number of `onClone` calls per shape, the reference being Nim 2.2.2
`--mm:orc`: `[a, a]` with `a` read afterwards 2 and 2, an object literal field 1 and 1,
`xs.push(a)` 1 and 1 (`add`), `Map.set` 1 and 1 (`Table.[]=`), a tuple literal 1 and 1, `[a, a]`
returned from a function 2 and 2, and none in `const b = a`, `b = a`, a call argument and returning
a parameter. Corpus `userCloneHook` pins `[a, a]`, an object literal field, `const b = a`, `b = a` and returning a
parameter; 300,000 rounds of the
clone path hold RSS at 2 MB under both GC modes. A std generic that copies elements with `push` calls `onClone`
once per element: `slice<T>` (`std/core/array`) does, where the reference's slice assigns and so calls
`=copy` (the `clone.ms` card repro with `xs.slice(0)` printed `clone S` for each of two elements). A
type without `onClone` still gets a generated `<T>Dup` that nothing calls (`emitDup`,
`destructorLifting.ms`).

On C, corpus `hookReceiverSpellings` counts `onCopy`, `onMove` and `onMoved` once each for a struct
with a `this ref x: S` receiver (`ref copy=1 move=1 moved=1`, 2026-11-01; the installed build
`97e4f6ca592` prints the same). `Var<T>` is no longer a spelling: `this x: Var<S>` is refused with
`'Var<S>' was removed: write 'ref name: S' on the parameter`.

Limits, measured on the same tree:

- An array of a distinct type that has a hook is refused on C (`an array of the distinct type 'Fd'
  would never run its lifecycle hooks …`), because `Fd[]` is the `int32` array and its destroy
  never reaches the elements; the reference's `seq[Fd]` destroys each one. Binding it needs an array
  identity per distinct type, which the C backend does not have. A struct that holds the `Fd`
  (`FdCell[]`), a `Map<string, Fd>` and a struct field of type `Fd` run the hook. JS accepts the array.

The earlier limit "a value that was moved from keeps its plain fields and its hook runs twice" is gone:
on a candidate of `21f91dd6c66` (2026-11-02) `const h: Holder = { r: mk(8), tag: "t" }` prints
`destroy R 8` once on C and the Raiser, and reading `a` after `const b = move a` is refused on every
backend (`cannot move 'a': variable is still used after this point`).

Not measured: `--hcr` and incremental builds with the new hook table; a hook of a std type restored
from the prelude pack (the pack rebuilds the extension registry without the collect pass that binds
hooks, so by reading it keeps the earlier registry lookup, which the std class hooks still go through
with byte-identical C for `std/crypto`); a generic distinct type; an unannotated class method that
returns a value (it stops in codegen with `unresolved type`, as any unannotated method return does).

### 5a. Non-owning treatment (`Cursor<T>`)

A cursor is a non-owning view: it does not keep its source alive and takes no reference-count
operation. This does not itself grant write access, establish nullability or prove that the
source survives. Cursor inference is copy elision; an explicit `Cursor<T>` annotation is not
permission to bypass the owner/lifetime obligation.

**Approved target, not a claim that today's checker enforces every case:** prefer ordinary
bindings and inferred cursors where the analysis proves the source survives every use. An
explicit no-count view must satisfy that proof, not override it. Parameters/results need a
lender contract; current read-only `Borrow<T>` is not a replacement for every mutable AST/VM
view. A worker view additionally requires its own source owners to stay pinned through the
join, with no worker-side RC/root operations. Merely pinning an object containing a non-owning
edge does not pin that edge's target.

The current representation follows the inner type (`getTypeDesc` in `src/codegen/c/types.ms`),
and lifecycle classification is in `src/analyzer/classify.ms`. This treatment alone is not a
liveness check; a primitive value target does not acquire a managed header. Known enforcement
holes and the distinction from foreign trust are in
[Advanced contracts](CONTRACTS.md#internal-proof-boundary-both-ends-are-metascript).

#### Stores the checker refuses (NIM-REF CK-191)

A store into a `Cursor<T>` whose object is certain to die before the slot is refused:

| Written | Result |
|---|---|
| `s.decl = t` in `mk(s)`, `t` a local of `mk`, `s` a parameter | error `'t' is local to 'mk', so storing it in 's.decl' (a Cursor reached from parameter 's') leaves a Cursor to a destroyed object; store an owning reference, or keep the object alive in an owner that outlives 's'` |
| the same store with a module variable `g` as the root | error `… storing it in 'g.decl' (a Cursor reached from module variable 'g') …` |
| `s.decl = make()`, `s.decls[0] = new T()` | error `the result of 'make()' is a temporary of 'mk', …`, `the new 'T' is a temporary of 'mk', …` |
| `return t` from a function returning `Cursor<T>`, `t` local | error `'t' is local to 'mk', so returning it as 'Cursor<T>' leaves a Cursor to a destroyed object; …` |
| `const c: Cursor<T> = t`, then `t = new T()` while `c` is still read | error `'t' is reassigned while 'c' (a Cursor to it) is still read, so 'c' would read a destroyed object; …` |
| `k.up = p` with `p` a parameter or the owner of `k`; an `Owned<T>` stored into a `Cursor`; `const c: Cursor<T> = t` with `t` left alone | accepted |
| `keep.push(t); s.decl = t`, or `t` read from a field or returned by a call that may hand back an existing object | accepted: the rule refuses only a value certain to die with the routine, a construction or a local holding one that reaches no other owner |
| `const c: Cursor<N> = n; n = n.next;` then a read of `c`; a read of `c` before the reassignment or in the branch without it; `s.decl = t` cleared or written again before the routine ends; a class whose constructor hands `this` on | accepted |

A lifetime only the heap decides (a kid kept after its parent is dropped) is not this rule's; such a back edge is
`Unowned<T>`, below. Measured 2026-12-16 with `msc` built from this tree on rtx: `src/test/handoff/cursorStore.ms`
9 passed, the corpus programs naming `Cursor<` 52 cells pass (C, danger, JS, ESM, Raiser), the compiler's own source checks clean, and the
first four rows compile on the installed msc 879587aec8d0. Not measured: a `Cursor<T>` on a generic parameter, threads.

#### Stored back edges: `Unowned<T>`

`Unowned<T>` is a back edge an object stores without keeping its target alive: a class or struct field
(`parent: Unowned<Node> | null`) or the element of an array (`ups: Unowned<Node>[]`). It counts on the target's
second count, not its strong count, so a class whose other references are `Owned<T>` stays acyclic (5b). It reads
as a plain `T`; nullability stays explicit.

| Written | Result on C and Raiser |
|---|---|
| `h.at = n`, `{ at: n }`, `h.ups.push(n)`, an array literal | the edge counts on `n`'s Unowned count |
| `const p = h.at`, `h.ups[0].id`, `for (const n of h.ups)` | a checked read: a strong `T` while it is used |
| the last strong reference to the target goes while edges remain | the target is destroyed then (`onDestroy` runs); its memory stays until the last edge goes |
| a read of an edge whose target was destroyed | the program stops: `Error: an Unowned<N> edge was read after its N was destroyed` |
| an edge made during the target's destroy (its `onDestroy` storing `this` into an `Unowned` slot) | the target is already dead to it: a read stops, inside the hook and from an object destroyed with it |
| `a.at = b.at`, `a.ups.push(b.ups[0])` | a copy of the edge, no read: nothing stops |
| `h.ups.splice(i, k)`, `h.ups.shrink(n)`, `h.ups.reverse()`, `h.ups.length = 0` | the edges are dropped or moved, no read: nothing stops |
| `h.ups.pop()`, `h.ups.shift()` | the element comes out as a strong `T`: a checked read, also when the result is not used |
| `const xs: Unowned<N>[]`, a parameter, a return, `Unowned<N>[] \| null`, `Unowned<N>[][]`, `filter`/`slice`/`sort`/`concat` | accepted: an array of Unowned elements counts its own elements wherever it is held |
| `const p: Unowned<N> = n`, a parameter or return `Unowned<N>`, a `static` field | error `Unowned<T> is the type of a class or struct field` |
| `Unowned<string>`, `Unowned<S>` with `S` a struct | error `Unowned<T> takes a class type, got 'string': it points at an object without owning it` |
| `Unowned<Readonly<N>>` as a field or an element | accepted: an edge to a read-only view, read checked like the others |
| `const x = move h.at` | error `cannot move 'h.at': an Unowned<T> field holds no ownership of its target, so there is nothing to move out — read it without 'move', and assign null to the field when the edge should go` |
| `h.ups = xs` with `xs: N[]`, or `f(h.ups)` with `f(a: N[])` or `f(a: Readonly<N[]>)` | error `an array of N holds its elements strongly and an array of Unowned<N> on their Unowned count, so one array cannot stand for the other` |
| `f(xs)` with `xs: N[]` and `f(a: Readonly<Unowned<N>[]>)` | accepted: a read-only parameter of Unowned elements takes a strong array too, and reads it checked |
| a holder of an edge sent to another thread: `spawn(…, { move: [h] })`, an actor argument `move h`, an actor reply or a spawn result | error `… crosses to another thread, but H holds Unowned<N>: its count belongs to the thread that owns the target, so a value holding an Unowned edge is not sendable` |
| the same holder lent to an awaited actor call or to a spawn that only reads it | accepted: the worker's read is checked like the owner's, and stops on a target destroyed before the lend |
| `Map<string, Unowned<N>>`, `Set<Unowned<N>>`, `(Unowned<N> \| string)[]`, `[Unowned<N>, int32] \| null` | error `a union member, a tuple, a function type or a type argument cannot hold one — store the back edge in a struct field and hold the struct, as in 'struct Up { at: Unowned<N> }' and 'Map<string, Up>'` |
| `struct Up { at: Unowned<N>; }` held as `Map<string, Up>` or `Up \| null` | accepted: the struct field counts the edge and reads it checked, as Swift holds an `unowned` reference in a container |

On JS every edge is a plain reference, so a read never stops (the programs that pin the stop skip JS). A 32-bit target (wasm32, i386, arm) counts as a 64-bit
one does: the reference count is 64 bits everywhere and the object header 24 bytes. A read costs a compare and a
count pair: on the scene-graph benchmark of `paper/udrcp/step6bench` (200 000 leaf-to-root walks through `parent` per
round), +8.0% instructions and +3.5% time against an unchecked read (rtx, 2026-11-09). Design the teardown order of
a structure so that a back edge is not read after its target goes.

A local keeps its object while an edge to it can still be read. A local or parameter that refers to an object (an
instance of a class, generic or not, or a record typed by an interface, a `type` alias or its literal alone), or one
that is an array, a tuple, a value struct or a closure, that is handed over at its last use (stored into a holder, passed to a `sink` parameter or
to a constructor that takes it) moves into that receiver only when nothing that runs later in the local's scope can
read an `Unowned` edge reaching the object, an element of the array, or an object they own. When something can (a read of such an edge, a call that may run one, where an
unknown callee or a function value counts, or a destroy hook that does), the hand-over is a copy and the local holds
the object to the end of its scope, as it does on JS, whatever the receiver does with it:

```typescript
const h = new H();
const p = new P("a");
h.up = p;                            // an Unowned edge to p's object
{ const b = new Box(); b.own = p; }  // p's last use: the box takes it and dies here
console.log(h.up!.name);             // a
```

A written `move p` ends the life at the move, except into a holder of the value's own graph (the paragraph after this block). Before 2026-11-13 the last use always moved, the object died with the
box, and the read stopped on C and the Raiser with `Error: an Unowned<P> edge was read after its P was destroyed`
while JS printed `a`. Measured 2026-11-13 on a candidate of `wt/unified-drc` against a control of main
`d695beb5ee02` (rtx): corpus `localKeepsItsObjectWhileAnEdgeToItCanStillBeRead` (a holder in an inner scope, a
binding or a field overwritten, a constructor's object that dies or that throws after its store, a `sink` parameter
only read, the read in a callee, through a closure, in a catch, in a finally, in the statement that hands over, an
object the local owns, a `sink` parameter of the callee) prints on C, danger, JS, ESM, the Raiser and under SAN and
stops on the control's C, danger, Raiser and SAN; `localKeepsItsObjectForADestroyHookThatReadsAnEdgeToIt` the same
without JS. The cost is one count pair per hand-over kept as a copy: emitting the compiler's own C runs 0.15% more
`rc.inc` (`MS_DRC_STAT`, 1,367,908,553 to 1,369,984,716, three runs of each within 0.002%), allocations equal; a
program that reads no `Unowned` edge of a type pays nothing for locals of that type, and a bench of 48 call shapes
counts the same on every shape. An array local was measured the same day on oci-u, a candidate against a control of
one tree: corpus `arrayLocalKeepsItsObjectsWhileAnEdgeToOneCanStillBeRead` (`const list: P[] = [new P("a")]` with an
edge to `list[0]`, the array handed to a holder in an inner scope, a binding or a field overwritten, a `sink`
parameter only read, a constructor's object that dies, the read in a callee, a nullable array, an array of arrays,
an array of objects that own the target, a `sink` array parameter) prints on C, danger, JS, ESM, the Raiser and
under SAN and stops on the control's C, danger, Raiser and SAN. The kept copy is one count pair on the array and
copies no element: emitting the compiler's own C runs 0.005% more `rc.inc` (1,395,208,410 to 1,395,281,989, and
1,395,233,904 to 1,395,307,510 in the runs that allocate 12,000 more), allocations within 300 of 405 million. An
instance of a generic class and a record typed by a `type` alias or by its literal were first missed, because the
rule asked for the symbol of a class or an interface: corpus `objectLocalKeepsItsObjectWhateverDeclaresItsType` (a
generic class with one and with two parameters, a subclass of one, a record typed by an alias, a generic alias, a
generic interface, its literal) stops on that control's C, danger, Raiser and SAN and prints on the candidate's C,
danger, JS, ESM, Raiser and SAN, with `rc.inc` of the compiler's own emit within 2,000 of 1,398 million. A `Map` or
a `Set` local handed over the same way printed before either change and is clean under SAN (why was not traced).
A tuple, a value struct and a closure local were added later the same day (rtx, a candidate of main
`4a9e3de55090` with the change against one without it): corpus `tupleStructOrClosureLocalKeepsItsObject` (a tuple
handed to a holder that dies and to a `sink` parameter, a nested tuple, a value struct handed to a holder and to a
`sink` parameter, a struct holding an array, a closure capturing the object handed to a holder and to a `sink`
parameter, a closure that is the object's only owner, a closure capturing two objects) stops on C, danger and the
Raiser without the change and prints on C, danger, JS, ESM, the Raiser and SAN with it. A closure keeps its
captured objects through the environment the compiler builds for them, which is kept as the locals it holds.
The kept copy costs nothing measurable in the compiled program (the compiler's own emitted C differs by 29 bytes of
176.5 MB); the analysis costs the compile 0.50% more allocations and 2.4% more cyclic count increments when the
compiler emits its own C (`MS_DRC_STAT`, rtx, two and three runs of each compiler), measured with two analysis speedups landed with
it that cut allocations 0.79% and 1.39% on their own with identical output. Not reached: an edge read after every binding and owner is gone is the stop of the table above; a destroy hook of the object's own class is not a
reader, so with no edge read left in the scope the object still dies at its last receiver. A watch or HCR session
and the Raiser do not see the whole program and keep the local wherever a call they cannot read follows. Not
measured: wall time and instructions (the host was loaded and has no counters), threads.

A value that can form a cycle and is handed into a holder of its own graph (a push into an array whose element
reaches it, a field or element store into an object that reaches it, a `sink` parameter or constructor that stores it,
a struct or array literal) is kept to the end of its scope as a copy, whether the hand-over is its last use or a
written `move p`, so that the scope-end decrement registers the cycle for the collector. Without the copy a cycle
whose last outside reference is the one handed over has no counted reference from outside and no decrement ever
registers it: C kept it for good and the Raiser stopped at exit with `items live after program end held only by a
cycle no root reaches`, as the reference's collector does, while JS reclaimed it. A push into an array its element
cannot reach, a value struct and a temporary keep the move. A written `move p` keeps no copy in a routine that sends
to another thread (a call through an actor proxy, a spawn, `new` of an actor), because a moved graph crosses only
when it is fresh and a kept copy would count a cell the receiver owns: such a cycle still leaks, as before. A constructor's
arguments are judged at the `new`, with the built object as their holder, and a parameter the constructor stores
into a field of the new object or passes to `super` is no hand-over inside it: so `new Node(make(), make())` moves its
temporaries (pinned by `src/test/c/ctorOwnership.ms`, not rerun), and `graft(p, p)` with `function graft(x: Pool, sink y: Pool) { x.leaves.push(new Leaf(y)); }` keeps
`y` and the cycle is collected (run 2026-12-15 with the installed compiler `864310add1fe`, rtx, 1000 calls then
`collectCycles()`: `graft freed 1000 of 1000` and, through a `super(o)` subclass, `super freed 1000 of 1000` on C,
danger and the Raiser). NIM-REF AN-47. Measured 2026-12-09 on rtx, a candidate of `wt/udrc-cyclekeep` (src of `3e0b352c45c7`) against the installed
compiler `e3c1f01c8c6e`, `paper/udrcp/q4/shapes.ms` (each shape run 100 times, then `collectCycles()`, the line is
`freed N of M`), C: `b.items.push(b)`, `b.items.push(move b)`, `adopt(b)` with a `sink` parameter that pushes itself,
`link(b, b)`, a three-node chain, `Vec<Bag>.push(b)` and two nodes built from returned values print `freed 0 of 100`,
`0 of 100`, `0 of 100`, `0 of 100`, `0 of 300`, `0 of 100` and `0 of 200` on the installed compiler and `100 of 100`,
`100 of 100`, `100 of 100`, `100 of 100`, `300 of 300`, `100 of 100` and `200 of 200` on the candidate; the same file
on the Raiser ends with the installed compiler's `Error: internal: 10500 items live after program end held only by a
cycle no root reaches` and with no error on the candidate; corpus `cycleClosedByALastUseHandOverIsCollected` runs in
110 MB on the installed compiler's C and in 3.5 MB on the candidate's, and prints on C, danger, JS, ESM, the Raiser and
SAN. The crossing exception: corpus `writtenMoveIntoAGraphSentToAnotherThreadKeepsNoCopy` (a spawn, an actor method
and an actor constructor each receive a graph that holds a written-moved child) stops on C and danger with `M1 owner
violation at free` on a candidate without the exception and prints on the candidate with it, and a TSan run of the same
shapes reports a data race in `msOrcDecRefIsLastKeepRoot` without it and none with it. Not verified: a program that
sends to another thread through a function value of unknown origin (the exception looks only at the routine's own
body), the cost of the exception beyond the program above, thread-crossing under the Raiser, the guard's `new` arm
told apart from its `msActorCreatePid` arm, and any wall-time effect beyond the AN-47 measurements.

Measured on candidates of `wt/unified-drc` (rtx, 2026-11-09, C, danger and Raiser; JS where the program has no
`onDestroy`): corpus `unownedEdgeReadsItsTarget`, `unownedEdgeElements` and `unownedEdgeOutlivesItsTarget` (the stop),
`unownedLocalArrayReadAfterTargetDies` (the stop through a returned array), `unownedArrayHeldAnywhere`,
`unownedEdgeGlobalTargetDeclaredAfterHolder` (a global target destroyed before its holder exits cleanly),
`unownedEdgeInsideCollectedCycle`, `unownedHuskFreedByLastEdge` (a million husks in 2.2 MB; 95 MB with the husk
free disabled); `src/test/c/unownedEdge.ms` (18 tests, the refusals and the struct that holds an edge in a `Map`
included); guard `bareWasmUnownedEdges` (wasm32: the dead read traps, 16 384 husks fit 1 MiB). Not measured: HCR.

The rows added to the table on 2026-12-15 were run that day with the installed compiler `864310add1fe` (rtx, C and JS;
danger and the Raiser where named), one probe program per row: `Unowned<string>` and `Unowned<S>`, a `static` field,
`move h.at`, `f(h.ups)` into `Readonly<N[]>` and `spawn(…, { move: [h] })` each stop with the error quoted in the
table on C and JS; `sum(ns)` with `ns: N[]` into `Readonly<Unowned<N>[]>` prints `sum 3` on C and JS, and an
`Unowned<Readonly<N>>[]` element prints `readonly edge 4`; a spawn that reads `h.at.id` of a lent holder prints
`worker read 7` on C, danger, JS and the Raiser. Corpus `unownedEdgeReadByWorkersWhileTheParentCountsItsTarget`
printed `total 700000 parent 350000` and `unownedEdgeDeadBeforeTheLendStopsAWorkerRead` stopped with `Error: an
Unowned<P> edge was read after its P was destroyed`, both on C and the Raiser (the two do not build on JS, which has no
blocking wait); the race-freedom of those worker reads under TSan is recorded in
[CONTRACTS](CONTRACTS.md#approved-contract-transitions), not rerun. A dead read, rerun the same day: C, danger and
the Raiser stop with `Error: an Unowned<N> edge was read after its N was destroyed`, JS prints `read 7`. The refusals
of a value crossing to a thread by an actor argument, a reply or a spawn result, and the lend to an awaited actor
call, are pinned by `src/test/c/unownedEdge.ms` and were not rerun.

An edge made during its target's destroy, measured on a candidate of `wt/unified-drc-destroy` over main `ea6ead2b6394`
(rtx, 2026-11-13): corpus `unownedEdgeMadeDuringItsTargetsDestroyStopsAChildRead` (the target's own `onDestroy`
stores `this`, a child destroyed with it reads the edge) and `unownedEdgeMadeDuringItsTargetsDestroyStopsItsOwnRead`
(the hook reads its own new edge) stop on C, danger, the Raiser and SAN. Before, the target was dead to its edges from
the start of its destroy only when it already had one: the child's read printed `read p1a` on C and danger, the
object's `last` field already released, while the Raiser stopped, and the hook's own read printed on all three.
`unownedEdgeMadeDuringItsTargetsDestroyIsCounted` (an edge made in the destroy and given up in it, one kept past it
and given up later, 2000 objects each) prints and is clean under SAN on both. A loop destroying 40 million objects
(`--release`, five alternating runs, rtx, the same change on main `4a9e3de55090`) took 233-244 ms with it and 228-244 ms
without it, means 236.6 and 234.6 ms: inside the spread between runs.

Dropping or moving edges whose targets were destroyed, measured on a candidate of `wt/unified-drc` over main
`a52e4018016b` (rtx, 2026-11-13): corpus `unownedArrayCutOrReversedLeavesDeadEdgesUnread` (`splice` at the head, in
the middle and at the tail, `shrink(n)`, `reverse` of an odd and an even count, and the same three on live targets)
prints on C, danger, JS, ESM, Raiser and SAN; on the installed compiler `260e884307c5` it stops on C and danger at the
first `splice` and on the Raiser at the first `reverse`. A `pop()` or `shift()` whose result is not used still stops
on a destroyed target, on C, danger, Raiser and SAN alike (two probe programs of that run, no corpus program).

### 5b. Owned edges (`Owned<T>`)

`Owned<T>` marks a reference its holder owns: the author's statement that owned edges never close a cycle. Use
sites stay plain TypeScript: a plain value enters an owned slot, an owned slot reads as a plain `T`, and an object
may sit in several owned slots (a DAG). `Owned<T>` takes a class, a union of classes or records, or a closure type;
a `Vec`, a string and a struct are refused (`Owned<T> takes a class type, got 'string': a Vec or string is already
unique, and a struct is a value`), and so is a union with a member of another kind (`Owned<T> takes a class type or
a union of classes, got 'N | string': its member 'string' is not a class`).

A parameter typed `Owned<N>` takes a plain argument, which the caller keeps reading: with `adopt(h: H, x: Owned<N>)`
pushing `x` into `h.kids`, `adopt(h, p); adopt(h, p);` leaves `p` readable and prints `kids 2 p 3` on C and JS. A
callback that declares its parameter `Owned<K>` where the callee lends each element is refused:
`kids.some((k: Owned<K>): boolean => k.v > 1)` stops with `'(k: Owned<K>, …) => boolean' takes 'k' as its owner, but
the expected '(x: K, i: number) => boolean' passes it lent; declare 'k' the same way in both`; write `(k: K)` or
`(k)`.

An owned slot has no default value, so `move` out of one follows §Move Semantics: the slot is put back before
anything reads it or its holder, most simply in the same assignment.

```typescript
function bump(n: Owned<N>): Owned<N> { n.id += 10; return move n; }
function keep(n: Owned<N>, other: N): Owned<N> { return move n; }
function f(n: Owned<N>): Owned<N> { n.kids[0] = bump(move n.kids[0]); return move n; }   // ok: refilled 10
function g(n: Owned<N>): Owned<N> { n.kids[0] = keep(move n.kids[0], n); return move n; } // error: reads n while its slot is out
```

`g` stops with `cannot move 'n.kids[…]': type 'Owned<N>' has no default value, so the move would leave the element
without a value — read it without 'move' …, declare the element nullable ('Owned<N> | null'), put it back in the
same assignment ('n.kids[…] = f(move n.kids[…])'), or exchange it with …` on `kids: Owned<N>[]`; on
`kids: Vec<Owned<N>>` the same shape names the read, `cannot use 'n': 'n.kids[…]' was moved out`
(`src/test/c/ownedEdge.ms`). Corpus `ownedPathLockedUntilRefill` and `ownedSlotRefilledInPlace` pin the accepted
put-backs (a later statement, each branch, a call that takes the moved value, a slot two holders deep).

The parameter, callback and move examples of this section were run on 2026-12-15 with the installed compiler
`864310add1fe` (rtx): the refusals on C and JS with the messages quoted, `f` printing `refilled 10` on C, danger, JS
and the Raiser, and `ownedPathLockedUntilRefill` printing its five pinned lines on C and the first four (all the probe kept) on JS
and the Raiser.

```typescript
class Node {
	id: int32 = 0;
	kids: Owned<Node>[] = [];
	parent: Unowned<Node> | null = null;
}
```

A cycle needs a plain edge. A class every cycle of which must pass an owned edge is acyclic in a release build and
stays out of the cycle collector: no root registration, no collection. This holds through a nullable field,
`Owned<T>[]` and `Vec<Owned<T>>` (a shared array too: a cycle through an array cell continues through one of its
elements), nested arrays, nullable elements, an array of value structs whose references are owned, `Owned<A | B>` over
records, a class extended in the program (classified over every subclass, so a subclass with a plain back edge makes
the base cyclic), a `Map` or `Set` of owned values (`Map<string, Owned<N>>`, `Set<Owned<N>>`, nested, nullable, holding
arrays or structs of owned references: a `Map` or `Set` cell is part of its holder, as an array cell is, the way a value
table is in the design this follows), and an `Owned` container (`Owned<Map<string, Owned<N>>>`). A class of your own is
a node: a plain field `Box<Owned<N>>` is a plain edge into the box, so `N` stays cyclic unless the field is
`Owned<Box<Owned<N>>>`.

An owned closure, `Owned<(t: Texture) => void>`, is a leaf: its environment cannot take part in a cycle. A slot of it
takes a function expression, another owned closure or `null`; a closure formed elsewhere is refused
(`an Owned closure is formed from a function expression where it is stored`), and a function expression whose
environment can be part of a cycle is refused where it is formed (`cannot form an Owned closure: its environment
can be part of a cycle through the captured 'w'`). A function that forms the closure returns `Owned<…>`.

When owned edges do close a cycle, a release build leaks it, never unsafe; a debug or test
build keeps such classes under the collector and stops when the cycle becomes garbage:
`Error: an owned cycle became garbage: N objects own each other only through Owned<T> edges, so a release build would
leak them; make the edge back up the cycle Unowned<T>`. JS collects every cycle and reports nothing.

Cost, `paper/udrcp/step6bench` (a scene graph of 5.85 million nodes over 60 rounds, `--release`, rtx, 2026-11-09):

| Arm | Instructions | CPU median |
|---|---|---|
| `kids: Owned<Node>[]`, `parent: Unowned<Node> \| null` | 7 951 808 304 | 570 ms |
| `kids: Node[]` asserted acyclic by hand (an assertion the language no longer has), the same `parent` | 7 951 809 423 | 570 ms |
| `kids: Node[]`, the same `parent` (collector) | 10 220 797 954 | 620 ms |
| `kids: Node[]`, `parent: Node \| null` (plain TypeScript) | 15 832 640 853 | 1 070 ms |

Measured on candidates of `wt/unified-drc` (rtx, 2026-11-09): `src/test/c/ownedEdge.ms` (77 tests), corpus
`1167-ownedTreeDrop`, `1168-ownedTreeSum`, `ownedStructElementsDropWithTheirHolder`, `ownedMapValuesDropWithTheirHolder`
(C, danger, Raiser and SAN),
`ownedUnionOfRecordsThatOwnTheirHolder`, `ownedTreeWithSubclassesDrops`, `ownedClosureFieldLeavesTheCollector` and the
other `owned*` programs (C, danger, Raiser), guard `ownedCycleStopsDebugBuild`. Not measured: HCR.

Threads: corpus `ownedTreesCrossThreads` builds an owned tree in a worker, moves one into a worker with
`{ move: [t] }` and gets it back, lends one read-only to two workers, and pushes trees into an actor's `Owned<T>[]`
field. Rerun 2026-12-15 with the installed compiler `864310add1fe`, it is not reliable on C: on rtx the debug build
printed `188947 41844 6170` and `36674 2` and then aborted with `M1 owner violation at free: cell … has root entry 0
outside the running executor's root set (len 0)`; on d87 the whole program printed its four lines in 5 of 5 debug and
3 of 3 danger runs, while its moved-into-a-worker part alone (the tree with its `next: Owned<T> | null` field, emptied
by the worker) aborted the same way in 3 of 3 debug runs. The Raiser printed every line. Without the `next` field the
same move-and-return prints on C debug, danger and the Raiser. Not traced; until it is, an owned tree that crosses a
thread by move is not a supported claim here.

#### Which edge to use

A field that points at an object is one of four edges. Plain is the default; the other three are chosen for a
reason the program states.

| Field | Keeps its target alive | Read after the target was destroyed | Its class in the cycle collector | Use it for |
|---|---|---|---|---|
| `p: P \| null` | yes | cannot happen | yes, when the edge can close a cycle | anything; a cycle is collected |
| `kid: Owned<P>` | yes | cannot happen | no, when every cycle passes an owned edge; an owned cycle stops a debug build (above) | edges down a tree or a DAG |
| `up: Unowned<P> \| null` | no: memory stays as a husk until the last edge goes | stops on C, danger and the Raiser; JS reads it | no | the edge back up an owned tree |
| `cur: Cursor<P> \| null` | no, and no count at all | not checked (§5a: not a liveness check) | no | a view whose owner provably outlives it; prefer inference |

So a tree written as `kids: Owned<N>[]` with `parent: Unowned<N> | null` leaves the collector and has its back edge
checked; the same tree with plain fields is correct too, and pays the collector. `Cursor<T>` is the unchecked
no-count tool: when the target can die before the edge, use `Unowned<T>`, whose read stops instead of reading freed
memory.

Measured 2026-12-15 with the installed compiler `864310add1fe`: a class `P` with one `back` field emits
`.isCyclic = MS_TRUE` for `P | null` and `MS_FALSE` for `Cursor<P> | null` and `Unowned<P> | null` (`msc build
--emit=c`, macOS). A holder with one field of each of the first, third and fourth kinds, each set from a local of
`link()` that ends there, prints on C, danger and the Raiser (rtx, d87):

```
destroy cursor
destroy unowned
after link, plain plain
destroy plain
```

and on JS only `after link, plain plain`, since JS runs no `onDestroy`. The cost of the choice on one tree is in
`src/bench/drc/baseline.md` (`treeBack` against `treeBackOwned`) and in the table of this section.

### 6. Nullable Types and `Maybe<T>` (Deep Dive)

`T | null` adds absence to a payload type. Payload alternatives and presence are independent:
`T | E` selects a payload alternative, whereas `Maybe<T | E>` describes absence or a present
payload from that union. The presence contract is not redundant merely because its payload is
a union. `Maybe` here names a carrier/contract, not a newly introduced public constructor API.
For a payload that already includes null, or nested optional states, do not assume nullable
union flattening preserves an independent outer presence discriminator; that is a separate
representation question.

#### Nullable carrier choices

| Source Type | Internal Representation | C Layout | Null Sentinel |
|-------------|------------------------|----------|---------------|
| `interface \| null` | Bare `Ref<Struct>` (pointer) | `T*` | `NULL` (0x0) |
| `class \| null` | Bare `Ref<Struct>` (pointer) | `T*` | `NULL` (0x0) |
| `Ref<T> \| null` | Bare `Ref<T>` (pointer) | `T*` | `NULL` (0x0) |
| `Ptr<T> \| null` | Bare `Ptr<T>` (pointer) | `T*` | `NULL` (0x0) |
| `struct \| null` | `Maybe<Struct>` (wrapper struct) | `struct { T value; bool present; }` | `present == false` |

These are examples, not an exhaustive type classification. A pointer can use NULL for absence;
a non-pointer carrier needs a way to distinguish a present value from absence. Structs are not
the only payloads that can need a Maybe carrier. The choice belongs to `isMaybeWrappable`,
`createMaybeType` and nullable-union construction in `src/checker/types.ms`, not to an author
choosing a second spelling. The table describes native representation, not a JS memory-layout
or allocation guarantee.

#### `Maybe<Struct>` — Wrapper Struct for Value Types

When you write `MyStruct | null` where `MyStruct` is a `struct` (value type), the compiler creates a `Maybe<MyStruct>` type internally:

```typescript
struct Token {
    kind: TokenKind;
    value: string;
    line: number;
}

// What you write:
let current: Token | null = null;
current = nextToken(lexer);

// What the compiler generates (C backend):
//   struct Maybe_Token { Token value; bool present; };
//   Maybe_Token current = {0};           // present=false
//   current = (Maybe_Token){ .value = nextToken(lexer), .present = true };
```

**Null checks** rewrite to `.present` field access:
```typescript
if (current !== null) {       // → if (current.present)
    use(current.kind);        // → use(current.value.kind)
}
```

**Field access after narrowing is transparent.** Once the checker proves `current` is non-null inside a branch, you access fields directly — `current.kind`, not `current.value.kind`. The `nullableLower` transform inserts the `.value` indirection automatically:

```typescript
function process(tok: Token | null): string {
    if (tok === null) return "none";
    // tok is narrowed to Token here — just use it naturally
    return tok.value;           // compiler inserts: tok.value.value (the field)
}
```

`interface | null` and `class | null` use NULL on native. Do not generalize that representation
to a value payload or union, and do not use truthiness as a presence check: zero and the empty
string are present values. The measured union/struct example below distinguishes those cases.

**Optional chaining** works as expected:
```typescript
const name: string | null = node?.name;    // null if node is null, node.name otherwise
```

#### `Maybe<Ref<T>>` and `Maybe<Ptr<T>>` — Nullable Pointer Optimization

Pointer types are inherently nullable. The compiler recognizes this and skips the wrapper entirely:

```typescript
// All three are a bare pointer — no wrapper struct
const a: Ref<TreeNode> | null = findNode(tree, key);   // struct TreeNode, boxed by Ref
const b: Node | null = findChild(tree, key);           // class Node: already a counted reference
let   c: Ptr<Buffer> | null = null;

// Null checks compile to direct pointer comparison
if (a !== null) {       // → if (a != NULL)
    use(a.left);        // → use(a->left)  (no .value indirection)
}

// Assignment of null is just NULL
c = null;               // → c = NULL
c = allocBuffer();      // → c = allocBuffer()  (no wrapping)
```

`Ref<Node> | null` for a class `Node` is refused, because `Ref<T>` takes a value type. Measured 2026-11-01 on C and JS (candidate of `wt/fix-ref-of-class` over main `98676df2eb8`): `struct TreeNode` behind `Ref<TreeNode> | null` printed `struct box 20` and `missing true`; `class TreeNode` behind `TreeNode | null` printed `class 20`; the same class behind `Ref<TreeNode> | null` gives `error: Ref<T> takes a value type, got 'TreeNode': a class value is already a counted reference, so write 'TreeNode'`, where the build before the fix panicked on C (`member access within misaligned address`) and printed `class in Ref 20` on JS.

**No `{ value, present }` overhead.** The pointer *is* the option — `NULL` means absent, any other address means present. This follows the same optimization as the standard reference implementation's managed pointers.

#### How It All Fits Together

The compiler resolves `T | null` in the type checker's resolve pass:

1. **Is `T` a pointer type?** (`Ref<T>`, `Ptr<T>`, `interface`, or `class`) → Collapse to bare `T`. Done.
2. **Does the payload require an explicit presence carrier?** → Construct the appropriate Maybe type, including non-struct cases; use `isMaybeWrappable`/nullable-union construction for the actual classification.
3. Later passes handle the structural rewrites:
   - **operatorLower**: `x !== null` → `x.present` (for Maybe) or pass-through (for pointers)
   - **nullableLower**: Inserts `.value` on narrowed identifiers, wraps RHS in assignments

#### Summary

| You Write | Compiler Sees | Null Check | Field Access | Assignment |
|-----------|--------------|------------|--------------|------------|
| `v: MyStruct \| null` (struct) | `Maybe<MyStruct>` | `v.present` | `v.value.field` | `{value: x, present: true}` |
| `iface: IFoo \| null` (interface) | `Ref<IFoo>` | `iface != NULL` | `iface->field` | `iface = x` |
| `obj: MyClass \| null` | `Ref<Object>` | `obj != NULL` | `obj->field` | `obj = x` |
| `node: Ref<T> \| null` | `Ref<T>` | `node != NULL` | `node->field` | `node = x` |
| `buf: Ptr<T> \| null` | `Ptr<T>` | `buf != NULL` | `buf->field` | `buf = x` |

Write `T | null`, distinguish absence explicitly, and narrow the present payload before use.
Representation is the compiler's job; presence is part of the author's contract. On installed
binary/support `56ad1fdf80f`, the following complete module printed `absent`, `number 0`,
`text[]`, `text[E]`, `row absent`, `row 7` on C, JS and Raiser (2026-11-05). This verifies these
union/struct paths, not arbitrary nested optional states or a public `Maybe<T>` constructor.

```ms
type Payload = int32 | string;

function describe(input: Payload | null): string {
	if (input === null) return "absent";
	if (typeof input === "string") return "text[" + input + "]";
	return "number " + input.toString();
}

struct Row { n: int32; }

function describeRow(input: Row | null): string {
	if (input === null) return "row absent";
	return "row " + input.n.toString();
}

console.log(describe(null));
console.log(describe(0));
console.log(describe(""));
console.log(describe("E"));
console.log(describeRow(null));
console.log(describeRow({ n: 7 }));
```

[Measurement provenance and exclusions](CONTRACTS.md#bounded-findings-not-new-features).

### 7. Efficient Concatenation
The compiler automatically optimizes string concatenation chains (`a + b + c + d`).

- **Fusion**: Multiple `+` operations are fused into a single array-based call (`msStringConcatArr`).
- **Single Allocation**: The total length is pre-calculated, resulting in exactly one heap allocation for the entire chain.

### 8. String Formatting and Type-to-String Conversion

MetaScript provides three contexts where values are converted to strings, each with different automatic coercion rules.

#### `console.log` — Automatic Conversion for All Types

`console.log` automatically converts any value to a readable string representation. No `.toString()` call needed.

```ms
console.log(42);              // "42"
console.log(true);            // "true"
console.log(color);           // "Red" (enum variant name)
console.log(person);          // Person { name: "Alice", age: 30 } (colored debug format)
console.log(a, b, c);         // space-separated, each auto-converted
```

Structs and classes are printed in a **colored** JSON-like debug format with ANSI color prefixes (blue for structs, green for classes, cyan for anonymous objects, magenta for JsonValue). Enums print their variant name. This colored format is exclusive to `console.log` — it never appears in `.toString()`, `String()`, a template or string concatenation. It is printed for a struct or class value passed directly, with its fields written as `{ a: 1 }` inside; an array of such values passed to `console.log` prints the elements' text joined by commas, with no color (measured 2026-10-30 with the installed `msc` build 73e18a165a on C, `--danger`, JS and the Raiser, which print the same text: for `struct SP { a: int32 }`, `console.log(sp)` prints `SP { a: 3 }` in color and `console.log([sp])` prints `{"a":5}`).

##### Custom debug representation — `inspect`

`console.log` reads a declared `inspect(this x: T): string` (a class method or an extension, no parameter besides the receiver) before `toString`, and a printed struct, class, tuple or array reads it for each field and element, so a nested value shows its own `inspect`. A type with no `inspect` prints as before: its `toString` when passed directly, else the colored dump. `String(x)`, a template, `+`, `+=` and `.toString()` never read it.

```ms
class Money {
    cents: int32;
    inspect(): string { return "Money<" + this.cents.toString() + ">"; }
    toString(): string { return "$" + this.cents.toString(); }
}
console.log(money);         // Money<5>
console.log(`${money}`);    // $5
```

The name is Node's: `util.inspect` calls an object's `[util.inspect.custom]` method, and before Node 11 a method named `inspect`. MetaScript has no symbol-keyed members, so the method form with Node's own name is the closest TS-surface spelling that keeps Node's precedence (inspect hook, then `toString`, for the console only). The mechanism follows the reference's separate `repr` family (an overloadable debug representation distinct from its `$` text operation: a user's definition wins over the generic one, and the generic object, tuple and collection `repr` applies the same operation to each field and element, so a nested value uses its own).

Measured 2026-10-30 on a candidate of this slice (corpus `consoleInspectHonoured`: C, `--danger`, JS and ESM, not the Raiser; red on the installed `msc` build 73e18a165a, green on the candidate): for a class and a struct each declaring `inspect` and `toString`, `console.log(x)` prints `CI[2]` and `SI[3]` while `` `${x}` ``, `String(x)` and `"" + x` print `CI<2>` and `SI<3>`; a class declaring only `toString` prints `CT<7>` as before; `console.log([a, b])` prints `CI[2],CI[4]` (an array of `toString`-only values still prints `CT<7>,CT<8>`); and a struct holding such a class, such a struct and an array of them prints `Holder { c: CI[2], s: SI[3], cs: [CI[2], CI[4]], n: 5 }` (colored). Not measured: an `inspect` that does not return `string` (the code ignores it), a union member, a generic instance, `Map` or `Set` values, and an `inspect` on a read-only view receiver.

#### String Concatenation (`+`) — Auto-Coercion

The `+` operator and `+=` with a string coerce numbers, booleans, enums, structs and classes to text. A number, boolean or enum gives its text (an enum its member name); a struct or class gives its declared `toString` when it has one, else plain JSON:

```ms
const s1 = "value: " + 42;       // "value: 42"
const s2 = "flag: " + true;      // "flag: true"
const s3 = "color: " + color;    // "color: Home" (the member name)
const s4 = "person: " + person;  // plain JSON, or the declared toString
```

Measured 2026-10-30 with the installed `msc` (build 73e18a165a): a struct and a class, each with and without a declared `toString`, concatenated after `"plus "` and appended with `s += x` print `plus SC<1>`, `plus CC<2>`, `plus {"a":3}`, `plus {"a":4}` and `pe SC<1>CC<2>` on C, `--danger`, JS and the Raiser alike, with no error. `.toString()` called explicitly gives the same text.

#### `String()` — Universal Type Coercion Function

`String(x)` converts any value to its string representation. It is a prelude function (no import needed):

```ms
const s1 = String(42);           // "42"
const s2 = String(true);         // "true"
const s3 = String(Color.Red);    // "Red"
const s4 = String(person);       // plain JSON (or custom toString if defined)
```

For a struct and a class, with and without a declared `toString`, `String(x)`, `` `${x}` `` and `x.toString()` printed the same text on C, `--danger`, JS and the Raiser (`String SC SC<1>`, `String CP {"a":4}`). A struct holding a struct, a class and a plain struct prints `{"s":{"a":1},"c":{"a":2},"p":{"a":3}}` under `String(w)`, a template and `JSON.stringify` alike: a declared `toString` of a field is not read for the enclosing value. Not measured: `String(x)` for a union or a generic instance, and the split JS lane.

Inside template strings, numbers and booleans auto-convert — no `String()` needed:

```ms
const msg = `value: ${42}`;      // OK — auto-converted
const msg2 = `flag: ${true}`;    // OK — auto-converted
```

#### Explicit `.toString()` — Available on All Types

Every type has a `.toString()` method:

```ms
const n: number = 3.14;
n.toString()              // "3.14"

const b: boolean = true;
b.toString()              // "true"

const c: Color = Color.Red;
c.toString()              // "Red"

const p: Person = { name: "Alice", age: 30 };
p.toString()              // plain JSON (no colors)
```

Dynamic-array `.toString()` uses comma-separated element text. An empty array
becomes `""`; an empty nested array or `null` element leaves an empty field
between separators; a declared element `toString` takes precedence. The
portable declaration is `std/core/array/shared.ms` `toString`. On source tree
`80e7b14e66bc590e0a38b4ce1bbf181cc9d29977`, the three commands
`./msc-n2s-roots3 run --gc=orc src/test/corpus/programs/arrayText.ms`,
`./msc-n2s-roots3 run --target=js src/test/corpus/programs/arrayText.ms`, and
`./msc-n2s-roots3 run --target=raiser src/test/corpus/programs/arrayText.ms`
each printed `1,2,3|ab,c||1,2,,3|a,,b|label:x,label:y`.

`String(xs)` and `` `${xs}` `` use that same checked method. On tree
`4e18eddad4d988ba10db163a62ddd34142cdd369`,
`./msc-n2s-static-stage2 run --gc=orc src/test/corpus/programs/arrayText.ms`,
`./msc-n2s-static-stage2 run --target=js src/test/corpus/programs/arrayText.ms`, and
`./msc-n2s-static-stage2 run --target=raiser src/test/corpus/programs/arrayText.ms`
also printed `1,2,3 1,2,3 1,2,,3 1,2,,3 a,,b a,,b label:x,label:y label:x,label:y`.

#### Custom String Format via Extension Methods

Override the default format for any type by defining a `toString` extension method:

```ms
function toString(this p: Person): string {
    return p.name + " (age " + p.age.toString() + ")";
}

// Every context that prints the value itself uses your custom format:
console.log(person);                    // "Alice (age 30)"
String(person)                          // "Alice (age 30)"
const s = "hello " + person;            // "hello Alice (age 30)"
person.toString()                       // "Alice (age 30)"
```

A declared `toString` takes priority over the default format when the value is the operand itself: `console.log(x)`, `String(x)`, `` `${x}` ``, `"s" + x`, `s += x`, `x.toString()`, and each element of an array passed to `console.log` (`console.log([sc])` prints `SC<1>`). It is not read for a value that sits as a field of another struct or class: `console.log(w)` for `interface W { s: SC; c: CC; p: SP }` prints `W { s: { a: 1 }, c: { a: 2 }, p: { a: 3 } }` in color, and `String(w)` and `JSON.stringify(w)` print `{"s":{"a":1},"c":{"a":2},"p":{"a":3}}`. Measured 2026-10-30 on C, `--danger`, JS and the Raiser with the installed `msc` (build 73e18a165a).

#### Summary Table

| Type | `console.log(v)` | `"str" + v` | `v.toString()` | `String(v)` |
|------|-------------------|-------------|-----------------|-------------|
| number | auto | auto | yes | yes |
| boolean | auto | auto | yes | yes |
| string | identity | identity | identity | identity |
| enum | auto (variant name) | auto (variant name) | yes | yes |
| struct | auto (colored debug; the declared `toString` when there is one) | auto (declared `toString`, else plain JSON) | yes (declared `toString`, else plain JSON) | yes (same) |
| class | auto (colored debug; the declared `toString` when there is one) | auto (declared `toString`, else plain JSON) | yes (declared `toString`, else plain JSON) | yes (same) |

A template interpolation `${v}` is `String(v)`: an enum interpolates as its variant name, also with explicit values, as a struct field, inside a nested template and as an operand of `+` after a string, on C, `--danger`, JS and split JS (corpus `enumInTemplateTextsAsItsName`, measured 2026-10-30 on a candidate of this slice; before it JS printed the number). The Raiser VM still prints the ordinal (card `2026-09-25-raiser-enum-to-string-prints-the-number`), and `"str" + v` and `s += v` give the same name (corpus `enumCompoundAppendTextsAsItsName`; `"str" + k` measured 2026-10-30 on a candidate of this slice: `strHome` on C and JS, `str1` on the Raiser VM; `s += k` on a local, a field and in a loop, with `s += 7` and `s += true` unchanged: C, `--danger`, JS and split JS agree). Not measured: `s += k` on the Raiser, a union of enums. The language has no string enums.

#### Explicit `.toItems()` — Iterator Protocol for `for...of`

Any type with a `toItems()` method becomes iterable with `for...of`. The compiler resolves `toItems()` during type checking, not at runtime.

```ms
const names: Set<string> = new Set(["alice", "bob"]);
for (const name of names) {
    console.log(name);   // "alice", "bob"
}

const ages: Map<string, int32> = new Map();
ages.set("alice", 30);
for (const key of ages) {
    console.log(key);    // "alice"
}
```

The compiler rewrites `for (const x of set)` → `for (const x of set.toItems())` during checking. Generic instantiation happens naturally — no special runtime support.

**Built-in `toItems()`**: `Set<T>` yields each `T`; `Map<K, V>` and `HashMap<K, V>` yield each entry `[K, V]`, as TypeScript's Map iterator does. `keys()` and `values()` iterate one side lazily.

**Entries of a Map**: a for-of over a Map takes its entries, with an array pattern or with one name; the keys alone are
`map.keys()`. Measured 2026-12-11, C, JS and the Raiser print the same (corpus `mapForOfEntries`):

```ms
const ages = new Map<string, int32>();
ages.set("alice", 30);
ages.set("bob", 27);
for (const [name, age] of ages) {
    console.log(`${name} ${age}`);   // alice 30 / bob 27
}
for (const entry of ages) {
    console.log(entry[0]);            // alice / bob
}
for (const name of ages.keys()) {
    console.log(name);                // alice / bob
}
```

An array pattern needs a tuple or an array element: over a `Set<int32>` or an `int32[]` it is the error "an array
pattern needs each element to be a tuple or an array". The Raiser runs these loops as C does since 2026-10-06: the
iteration is a generator, lowered to the same state machine (corpus `mapForOfEntries`, `setAndHashForOf`).

**Custom iterables**: define a `toItems` extension method on any type:

```ms
function toItems(this self: TokenStream): Token[] {
    // return array of tokens
}

// Now works:
for (const tok of stream) { ... }
```

The extension may be a generator, `function* toItems(this b: Bag): Iterator<T>`, and a `toPairs` generator yielding
`[K, V]` ranges with `[k, v]`; measured 2026-10-06 on C, JS and the Raiser (corpus `extensionGeneratorIterable`;
before, JS emitted its `yield` inside a plain function).

#### Convention-based dispatch protocols (overview)

The `toItems` mechanism is one of a family of **convention-based dispatch protocols**: extension methods with reserved names that the compiler synthesizes calls to at well-defined syntax sites. Type opts in by declaring the extension; non-opt-in types remain strict.

| Protocol | Synthesizes | Triggered when |
|---|---|---|
| `toItems(this T): U[]` | `for (x of obj)` → `for (x of obj.toItems())` | non-array obj in `for..of` |
| `toPairs(this T): [K, V][]` | `for ([k, v] of obj)` → `for ([k, v] of obj.toPairs())` | non-array obj in `for..of` with an array pattern |
| `toString(this T): string` | implicit string context | `"s" + x`, `s += x`, `${x}`, `String(x)`, a value passed directly to `console.log` (not a field of one) |
| `getDynamicField(this T, key: string): U` | `obj.foo` → `obj.getDynamicField("foo")` | `foo` not a real field of T |
| `setDynamicField(this T, key: string, value: U): void` | `obj.foo = v` → `obj.setDynamicField("foo", v)` | `foo` not a real field of T, written |
| `converter f(v: T): U` (a routine, not a method — [Converter Declarations](#converter-declarations)) | `expr` → `f(expr)` | T meets a slot, argument, `as U` or operand of type U |
| `valueOf(this T): U` | `expr` → `expr.valueOf()` | a read of T fails: value slot, operand, condition, missing member, index, `switch`, `as` |
| `toJSON(this T): U` | `JSON.stringify(x)` serializes `x.toJSON()` in place of `x` | a value of static type T at the top level, as a field or as an array element of a `JSON.stringify` |
| `inspect(this T): string` | `console.log(x)` prints `x.inspect()` in place of `x`'s debug dump or `toString` | a value of static type T passed to `console.log`, an element of an array passed to it, or a field or element inside a struct or class it prints; never `String(x)`, a template, `+` or `.toString()` |
| `then(this T, onFulfilled: (v: U) => void, onRejected?: (e: Error) => void): void` | `x` → `promiseFromThenable(x, …)`, a `Promise<U>` | T meets a site where a promise adopts a value: `await`, an async function's return, `Promise.resolve`, an element of `Promise.all`/`race`/`any` |

**Order**: a position that needs one form tries the protocol for that form before `valueOf` — a converter
to `U` for a slot of type `U`, for `as U` and for an operand beside a `U`, `toItems` for `for..of` — and
reads through `valueOf` only when the type has none for it, or has one for another target (corpus
`782-protocolSiteBeforeValueOf`: a `Box` with a converter to `string` meeting an `int32` slot reads
`valueOf`, `fallback 100`). `+` with a string reads `valueOf` first, as JavaScript does (`concat v=100`), while a template interpolation `${v}` reads `toString` first and `valueOf` only when the type has no `toString` (corpus `templateTextsWithToStringBeforeValueOf`, a struct and a class with both give `100C` in the template and `at 100` after `"at " +`, measured 2026-10-30 on a candidate of this slice: C, `--danger`, JS, ESM and the Raiser VM agree). The choice is made while
checking, by the static type; the chosen call runs at run time.

**Mechanism**: in checker, after normal resolution fails, synthesize a `MemberExpr + CallExpr` matching the convention name, type-check it, rewrite the AST in-place if it succeeds. If the extension doesn't exist on `T`, fall through to the existing error path. **Zero overhead for non-opt-in types** — one O(1) extension registry lookup → fast skip.

##### `valueOf` — opt-in value read

A type that declares `valueOf` is read through it wherever the bare read would be an error:

```ms
type Accessor<T> = distinct (() => T);
export function valueOf<T>(this a: Accessor<T>): T { return a(); }

const [count, setCount] = createSignal(0);
setCount(count + 1);               // count.valueOf() + 1
if (count > 3) { ... }             // count.valueOf() > 3
const n: number = count;           // count.valueOf()
const f: () => number = count;     // the accessor itself: the slot takes it
const alias = count;               // the accessor itself: nothing failed
```

It fires only where the bare read is already an error, at that error: a typed slot (declaration,
assignment, return, non-overloaded or extension-method argument, `as U`; after a converter); an operand that the operator
check refuses (arithmetic, `===`/`!==`, relational, compound assignment) or a string concatenation, beside
`toString`; a function tested for truthiness (`if`/`while`/`for`/ternary, `!`, the left of `&&`/`||`);
unary `-`; an index or an indexed function; a spread; a `switch` whose case cannot equal it; `for..of`
(after `toItems`); a receiver that lacks the member (before `toString`). Each of those positions is an
error for a function value on its own — "a function is always truthy", "unary '-' needs a numeric
operand", "an array index must be a number" — so a type without `valueOf` gets that error. It never fires
at a callee, an assignment or `++` target, a formal that still has generic parameters, a slot that
already takes `T`, a position that accepts every type (JSX children and attributes, `console.log`,
`String(x)`, `typeof`), or inside overload resolution: like a converter, an overloaded call needs a candidate
that takes `T` itself, otherwise write `x()`.
One step only: the result of a `valueOf` is not read again. The receiver matches by type name, so another
distinct of the same shape does not borrow it, and the extension must be visible like any other (imported
from its module, or re-exported through a hub).

**Ordering**: `<` `<=` `>` `>=` order numbers, enums, strings, booleans against booleans, bigints, and
pointers against pointers. A class, interface, struct or array has no order of its own: two of them
are read through `valueOf` or refused, never compared by address. A union operand reads each member,
an ordered one as itself and any other through its `valueOf`, joins the reads (numbers and enums to
the wider number, text to `string`), and picks the member held with `typeof`/`instanceof`, a subclass
before its base. It is refused, naming the member, when a member neither orders nor has `valueOf`,
cannot compare with the other side, or cannot be told apart at run time from another member (two
plain objects, two enums); when the union holds `null`; and when the operand is not a name or a field
path (store it in a local first). Corpus `orderingThroughValueOf` runs every accepted shape on C and JS.

Consequences: `const c2 = count`, `id(count)`, `[count]`, `nn ?? count` and `() => count` in a
`() => Accessor<T>` slot keep the accessor; `console.log(count)` and `String(count)` print the handle
(write `${count}` or `count.toString()`); `typeof count` inspects the handle.

##### `then` — thenable adoption

A type with a `then` that takes a callback is a thenable, and every site where a promise adopts a
value adopts it as the `Promise<U>` its `then` describes, `U` being the parameter of `onFulfilled`:

```ms
class Deferred {
	then(onFulfilled: (v: int32) => void, onRejected: (e: Error) => void): void { ... }
}

const a = await new Deferred();                                     // int32
async function load(): Promise<int32> { return new Deferred(); }    // settles with what then delivers
const p = Promise.resolve(new Deferred());                          // Promise<int32>
const all = await Promise.all([new Deferred(), fetchCount()]);     // int32[]
```

The name is JavaScript's, as `toString` and `valueOf` keep theirs, because its sites are JavaScript's
thenable-adoption sites. A type opts in with a method, an inherited method, a function-typed field (an
interface member too), or an extension; an extension counts only on the type its receiver names, so a
generic `then<T>(this x: T, ...)` makes no type a thenable. Strings and primitives never are.

At every site `then` is called from a queued job, after the caller's next statement, never inside the
adopting expression; `onFulfilled` settles with its argument, `onRejected` and a throwing `then` reject
with the error, and only the first settlement counts. Corpus `awaitUserThenable`, `awaitThenableOrder`,
`thenableAdoptionSites`, `thenableCombinators` and `thenableAdoptionOrder` run the shapes on C and JS.

Refused, each at its site with the reason:

- a `then` whose `onFulfilled` receives something awaitable (a promise or another thenable): a promise
  never holds a promise; or receives a type parameter: declare the type its callback receives;
- a `then` whose first parameter is not a callback, or whose `onRejected` takes something other than
  `Error` or a subclass (`unknown`, `string`), since a rejection is an `Error` as in `Promise.reject`;
- `Promise<T>` with a thenable `T`, written or made by a call (`new Promise<Thenable>(…)`, a generic
  instantiated with one, a `.then` callback returning one): write `Promise<U>`;
- `return thenable` inside a `try` that has a catch or finally, since the catch would not see the
  rejection: write `return await`;
- an executor's `resolve(thenable)`: `resolve` takes a value of the promised type, as it refuses a
  promise; and a combinator over a `Thenable[]` variable: thenables are adopted from an array literal.

##### `getDynamicField` — opt-in dynamic member access

```ms
interface JsonValue { kind: JsonKind; ... }

export function getDynamicField(this v: JsonValue, key: string): JsonValue {
    if (v.kind === JsonKind.Object) { /* lookup */ }
    return jsonNull();
}

const j = parseJson("...");
const name = j.user.name;   // synthesized: j.getDynamicField("user").getDynamicField("name")
```

Self-referential return enables infinite chaining. Non-opt-in types (e.g. `User` interface with declared fields only) remain strict like TypeScript — `u.weirdField` errors at compile.

**Writes**: `obj.foo = x` goes to `setDynamicField(this T, key: string, value: U)` when `T` declares one, never to `getDynamicField`; without it the write is the usual missing-member error. Measured 2026-10-16 on C and JS with `type P = distinct Todo` declaring both: `p.title`, `p.whatever` and `p.title = "b"` reach the extensions with their keys and print the same on both backends. A compound write is refused: on a `distinct` of `{ n: number }`, `p.n += 2` is `compound assignment '+=' is not supported on dynamic field 'n'` on C and JS.

##### Runtime converters

The implicit conversion of a value into another type at a slot, an argument, `as U` or an operand is a
`converter`, declared beside the type — rules and measurements in
[Converter Declarations](#converter-declarations).

A condition is not a converter site: corpus `785-runtimeConverterOperand` declares
`converter boxToFlag(b: Box): boolean { return false; }` and `box ? "yes" : "no"` still prints `yes`.

##### Cross-protocol composition

`getDynamicField` and a converter can co-exist on the same type. Dynamic access result then flows into the converter:

```ms
interface Doc { tag: string; }

export function getDynamicField(this d: Doc, key: string): Doc { return { tag: d.tag + "." + key }; }
export converter docToText(d: Doc): string { return "[" + d.tag + "]"; }

const root: Doc = { tag: "root" };
const s: string = root.user.name;
// → root.getDynamicField("user").getDynamicField("name") → Doc { tag: "root.user.name" }
// → docToText(that Doc) → "[root.user.name]"
```

This is how `JsonValue` works: `getDynamicField` for members and the converters in `std/serialize/json/types.ms` for slots and operands (corpus `786-jsonConverter`).

##### Cross-module generic protocols (mixin)

A generic function can call convention extensions on its open type parameter `T` — including extensions defined in the **calling** module, not just the generic's own module (the extension is resolved at the instantiation site, so the calling module counts). This is how a library ships a generic walker and each consumer opts its own node type in:

```ms
// lib.ms — the walker never names concrete types
export function walkTree<T>(n: T, depth: float32): void {
    n.protoBump(depth);
    for (const c of n.protoKids()) {
        walkTree(c, depth + 1.0);
    }
}

// main.ms — opt-in via extensions, exported or not
import { walkTree } from "./lib";
interface Panel { name: string; children: Panel[]; depth: float32; }

function protoKids(this p: Panel): Panel[] { return p.children; }
function protoBump(this p: Panel, v: float32): void { p.depth = v; }

walkTree(panel, 1.0);   // monomorphized: direct static calls, zero dispatch cost
```

Rules:

- **Exported or not, the calling module's extensions are seen.** The instantiation looks up every extension of the calling module, private ones included. The same holds for a key's `hash` and `==` used by `Map`/`Set` (corpus `privateKeyOps`, `privateKeyOpsLib`, `privateMixinExtension`, measured 2026-10-29 on C, `--danger`, JS and ESM).
- **A key's `hash` and `==` take `Readonly<K>`.** A `Map` or `Set` probes its keys through a read-only view, so an operator declared over the mutable `K` is refused at `new` on every backend: "'Line' cannot be a Map key: the Map hashes a key through Readonly<Line>, a read-only view, and 'hash' is declared on the mutable 'Line' — declare 'function hash(this k: Readonly<Line>): int64'" (guard `paralockKeyOpsThroughViewRejects`, measured 2026-10-31 on C and JS with msc c9670868a).
- **Conflict is an error.** If the defining module and the calling module both provide an extension with the same name and receiver, instantiation fails with "Ambiguous call to overloaded extension method" — there is no silent preference.
- **Keep extensions next to the type or next to the walker** (orphan-rule-lite). Defining protocol extensions in an unrelated third module makes instantiation depend on which caller ran first.

##### Limitations (V1)

- **Bracket access** (`obj["foo"]`) NOT in protocol scope — only `MemberExpr` (dot access) triggers synthesis.
- **Optional chain** (`obj?.foo`) skips synthesis to preserve null-safety semantics — use direct calls or non-optional access.
- **Generic class** with extension method: blocked by pre-existing class-constructor monomorphization gap. Use generic `interface` instead, which works end-to-end.
- **No infinite chain**: single-step coercion only; explicit chains require explicit calls.

### 9. String ↔ byte bridge

`asBytes()` exposes a string as `Readonly<Span<uint8>>`: a borrow, not an owning byte array
or permission to write. `asString()` decodes bytes into a new string using the
[Index-Space Contract](#0-the-index-space-contract-normative). Layout resemblance is not
permission to exchange ownership, skip decoding or reinterpret a managed array as a string.

```typescript
const bytes: uint8[] = [65, 66];
const text = bytes.asString();
bytes[0] = 90;
console.log(`${text} ${bytes.asString()}`);
const view = text.asBytes();
console.log(`${view.length} ${view[0]} ${view[1]}`);
const alias = bytes;
alias.push(67);
console.log(`${bytes.length} ${alias.length}`);
```

C, JS and Raiser printed `AB ZB`, `2 65 66`, `3 3` using installed binary/support
`56ad1fdf80f`: decoding detached the string; two array bindings still shared an array.
A write through `text.asBytes()` was refused with
`cannot write through Readonly<Span<uint8>> — a read-only view never converts back to the mutable type`.
These checks cover ASCII detachment, view reads and array aliasing, not every malformed byte
sequence, retained foreign pointer or layout.

The existing WTF-8 corpus named in §0 owns encoding edge cases; this rewrite did not rerun it.
Decoding text is not schema, range or protocol validation. Check those independent obligations
at the data boundary. Full measurement provenance and exclusions are in
[Advanced contracts](CONTRACTS.md#bounded-findings-not-new-features).

---

### Comparison: String vs Span<char> vs uint8[]

| Feature | `string` | `Span<char>` | `uint8[]` |
| :--- | :--- | :--- | :--- |
| **Ownership** | Owned (Heap/RC) | Borrowed (View) | Owned (Heap/RC) |
| **Slicing** | Returns new `string` (Copy) | Returns `Span<char>` (Zero-copy) | Returns new `uint8[]` (Copy) |
| **Mutation** | Refused | Allowed on a `char` buffer; a string's view is `Readonly<Span<char>>` | Allowed (direct) |
| **Bridge** | `.asBytes()` → `Readonly<Span<uint8>>` | N/A | `.asString()` → a new `string` |
| **Use Case** | Text processing, standard TS | Parsing, high-perf views | Binary I/O, protocols, hashing |

## Collections and Compound Types

MetaScript provides a robust set of collection types that map to high-performance C implementations while maintaining TypeScript's ergonomic syntax.

### 1. Map<K, V>
`Map<K, V>` preserves insertion order; `HashMap<K, V>` does not promise an iteration order.
Both are reference containers: assigning a map shares its identity and mutations, rather than
copying its entries. Keys are generic, not limited to strings; integer-key maps are supported.

- **Methods**: `get()`, `set()`, `has()`, `delete()`, `clear()`, and `.size`.
- **Key arrays**: `Map.keys()` returns an array, not a live key iterator. Later insertions into
  the map do not add entries to an already returned key array.
- **Implementation**: container definitions and extensions live in
  [`std/core/struct.ms`](../std/core/struct.ms); the JS overlay is
  [`std/core/struct.jms`](../std/core/struct.jms).

```typescript
const symbols = new Map<string, Symbol>();
symbols.set("main", sym);
if (symbols.has("main")) {
    const s = symbols.get("main");
}
```

### 2. Set<T>
`Set<T>` and `HashSet<T>` are reference containers of unique values. Repeated insertion does
not add another equal value. `Set<T>` preserves insertion order; `HashSet<T>` does not promise
an iteration order.

- **Methods**: `add()`, `has()`, `delete()`, `clear()`, and `.size`.

```typescript
const visited = new Set<string>();
visited.add("module_a");
if (visited.has("module_a")) { /* ... */ }
```

### 3. Tuples
Fixed-size, heterogeneous value types. Copying a tuple copies its member values, not the
objects behind reference-typed members: changing a copied scalar member does not change the
original tuple, while a nested `T[]` remains shared.

- **Native representation**: a C struct with one field per element, not a heap-array representation.
  A tuple's value semantics do not require every instance to live on the stack.
- **Access**: Indexed access (`t[0]`) is rewritten to direct struct field access (`t._0`) in C.

```typescript
function getResponse(): [string, number] {
    return ["OK", 200];
}

const [msg, code] = getResponse();
console.log(msg); // msg is pair._0 in C
```

### 4. Record<K, V>
With `string` or `number` keys, `Record<K, V>` is `Map<K, V>`. With string literal keys
(`Record<"x" | "y", int32>`) it is an object type with those properties.

```typescript
const registry: Record<string, number> = new Map();
```

---

### Collection storage contracts

| Type | Assignment | Shape |
| :--- | :--- | :--- |
| `Map<K, V>` / `HashMap<K, V>` | Shared reference | Mutable key/value associations |
| `Set<T>` / `HashSet<T>` | Shared reference | Mutable unique values |
| Tuple | Member-value copy | Fixed arity and member types |
| `T[]` | Shared reference | Growable homogeneous array |

Two scoped consumers were run on C and JS with `msc 0.3.4`, binary/support `1e16a042e`, on
2026-10-27. Both targets printed the same results below: the first consumer checked an
integer-key Map, alias mutation, saved keys, a string-key HashMap, ordered Set deduplication,
HashSet membership/deduplication and scalar tuple copying; the second checked tuple members
containing a shared array and an independently copied string. This is not an exhaustive
key-type, iteration-mutation or concurrency check.

```text
map changed 7 2
keys 2 3
hashMap 11 true
set seven
set two
hashSet 1 true false
tuple 5 8 ok
nested 9 9
value first second
```

### 1. Dynamic Arrays (`T[]`)
The standard general-purpose array. It is a **reference type** — heap-allocated, DRC-managed, and shared on assignment exactly like a TypeScript array.

- **Allocation**: Heap (Reference Counted).
- **Size**: Growable.
- **Behavior**: Reference semantics — `const b = a` makes `b` an alias of `a`; a mutation through any alias is visible to all. Passed to functions by reference (no copy).
- **Value counterpart**: use `Vec<T>` when you need copy-on-assignment value semantics.
- **Usage**:
  ```typescript
  const items: number[] = [1, 2, 3];
  items.push(4);        // Growable
  const alias = items;  // shares the same underlying array
  alias.push(5);        // items is now [1, 2, 3, 4, 5]
  ```
- **Elements are invariant** (differs from TypeScript, which lets `Dog[]` stand in for `Animal[]`). An array is shared by pointer, so a view with a wider element type would let `push(new Animal())` land in a `Dog[]` and the next `dogs[i].breed` read past the object (measured as an ASan heap-buffer-overflow, 2026-09-10). Every route is closed: argument, `Span<T>`, `T[N]`, declaration, field, return, a generic `T[]` whose `T` another argument would widen, and `as`: `dogs as Animal[]` is "cannot convert Dog[] to Animal[]: it holds Dog where Animal[] holds Animal, …", and so is `int32[] as int64[]`, on C and JS (measured 2026-10-06). The same holds for `T[N]`, `Span<T>` (refused as "a view keeps its element type"), tuples, `Result` and `T | null`: their elements must be equal up to `distinct`, as the reference requires (`checkConvertible`). A nullable union narrowed or widened by member is not such a reinterpret: `x as string | null` from `number | string | null`, or `s as "a" | "b" | null` from `string | null`, tests membership and builds the carrier (`checker3pass/scenarios/resultCarrierConversions.ms`, `c/asCoercionNullable.ms`, `js/asConversion.ms`, `lang/nullableInstantiation.ms`, measured 2026-10-06), and a nullable class reference converts as the class does (`base as Derived | null` is the checked down-conversion, corpus `646-objDownConvChecked`, `655-checkedConversionToUnbuiltClass`), while `P | null as Q | null` of two structs and `int32 | null as uint8 | null` are refused.
  ```typescript
  class Animal { name = ""; }
  class Dog extends Animal { breed = ""; }
  function add(xs: Animal[]) { xs.push(new Animal()); }
  const dogs: Dog[] = [new Dog()];
  add(dogs);                      // error: Argument type mismatch in 'add' arg 0: got Dog[], expected Animal[]
  const view: Animal[] = dogs;    // error: Type 'Dog[]' is not assignable to type 'Animal[]' — memory layout differs (… array element …)
  add(dogs as Animal[]);          // explicit view: you take the write hazard
  const one: Animal = dogs[0];    // element subtyping itself is unchanged
  const empty: Dog[] = [];        // empty literal, literals, and generic-open elements keep adapting
  ```

### 2. Fixed-Size Arrays (`T[N]`)
Used for high-performance scenarios where heap allocation is undesirable. These are allocated directly on the C stack.

- **Allocation**: Stack (within a C struct).
- **Size**: Fixed at compile-time (must be a constant).
- **Behavior**: Passed by value (struct copy) unless passed to a `Span<T>`.
- **Constant index**: an integer literal, or a `const` (module or local) whose initializer folds to one, outside `0..N-1` is a compile error in every build mode, `--danger` included (`index 5 out of bounds for 'int32[4]' (0..3)`, measured 2026-09-27); a variable index is checked at run time; under `--danger` C drops the check and JS keeps it (§Sized Integer Types, `--danger` on C and on JS).
- **Checks the compiler drops**, in every build, on C and JS: a constant index in range; an index of type `uint8` or `uint16` into a `T[N]` at least as long as that type's range; an index `x & y` into a `T[N]` when one side cannot leave the array by these rules (`w[i & 15]` into 16 elements, any integer `i`); and inside `for (let i = L; i < H; i++)` with integer literal bounds and no write to `i` in the body, an index built from `i` and literals by `+ - *` that stays inside `T[N]`, with its `int32` overflow check when the arithmetic stays inside `int32`. The first two are Nim's; the mask rule and the loop rule are not in Nim and change only the emitted code. Every other index keeps its check, among them `i < xs.length` on a growable array, a mask by a name or by a constant that reaches the length, `%` or `>>` in the index, and a `const` name as the loop bound. Measured on rtx, node 24.1, one tree with the rules on and off, 3 alternating rounds, medians at 1 MB: JS sha256 105.0 → 118.5 MB/s, sha1 109.2 → 134.1, sha512 34.2 → 37.7, md5 and blake2b within noise. The mask rule, same host and node, 2026-11-20, the 16-word rolling kernels of `std/crypto/pure/sha2.ms` built by a compiler without and with it (two runs, best of 3 rounds at 1 MB): JS sha256 274 → 315 MB/s, sha512 145 → 170. Pins: corpus `sizedArrayProvenIndexSkipsItsCheck`, `sizedArrayUint8IndexPastShortTableStops`, `counterIndexIntoFixedArraySkipsItsCheck`, `counterIndexPastFixedArrayStops`; `src/test/js/accessCheck.ms`, `src/test/c/counterProvenIndex.ms`.
- **Usage**:
  ```typescript
  const buffer: uint8[1024] = [0]; // Stack-allocated 1KB buffer
  // buffer.push(1);               // Compile Error: Fixed size
  ```

### 3. Spans (`Span<T>`)
A non-owning view (pointer + length) into a `T[]` or `T[N]`. This is the MetaScript equivalent of reference `openArray` or Zig's slices.

- **Allocation**: None (View only).
- **Size**: Fixed window into existing data.
- **Behavior**: **Zero-copy calling convention**. When passed to a function, it is expanded into two scalar C arguments: `T* data` and `int64_t len`.
- **Usage**:
  ```typescript
  function process(data: Span<number>): void {
      for (const x of data) console.log(x);
  }

  const dynamic = [1, 2, 3];
  const fixed: number[3] = [4, 5, 6];

  process(dynamic); // Implicit coercion: zero-copy
  process(fixed);   // Implicit coercion: zero-copy
  ```

### 4. Value Arrays (`Vec<T>`)
The value-semantics counterpart to `T[]`. Same growable storage and methods, but **copied on assignment** — like a `struct` (or reference `seq`). Assigning or passing a `Vec<T>` produces an independent array; mutations do not propagate back to the source.

- **Allocation**: Heap buffer, value handle (copied on assignment).
- **Size**: Growable.
- **Behavior**: Value semantics — `const b = a` copies; `a.push(x)` does NOT affect `b`.
- **Choosing storage**: use the [authoring standard, §5](LANG-PREFERENCE.md#5-values-for-data-references-for-sharing)
  to choose value storage or shared identity deliberately; neither representation is a universal default.
- **Usage**:
  ```typescript
  const a: Vec<number> = [1, 2, 3];
  const b = a;     // independent copy
  a.push(4);       // b is still [1, 2, 3]
  ```

---

### Key Usage & Implementation Notices

#### Implicit Coercion (The Bridge)
The compiler automatically coerces `T[]` and `T[N]` into a `Span<T>` when passed as function arguments. This allows you to write a single function that accepts any array-like source without performance penalties.

#### Zero-Copy Slicing
Slicing an array into a `Span` is a zero-cost operation. MetaScript supports both exclusive and inclusive ranges:

- **Exclusive (`..`)**: `arr[start..end]` — slice from `start` to `end` (length = `end - start`). Matches TypeScript `slice` semantics.
- **Inclusive (`...`)**: `arr[start...end]` — slice from `start` to `end` inclusive (length = `end - start + 1`).

```typescript
const items = [10, 20, 30, 40, 50];
const exc: Span<number> = items[1..3];  // [20, 30] (length 2)
const inc: Span<number> = items[1...3]; // [20, 30, 40] (length 3)
```

#### Lifetime Restrictions (Safety)
`Span<T>` follows "Borrow" rules — two checker-enforced, one by contract:
1. **Storage is a struct field only** (NIM-REF CK-139, CK-140): a class field and an array element refuse a `Span` (`class Holder { bytes: Span<int32>; … }` and `const vs: Readonly<Span<uint8>>[] = []` are refused in `handoff/storageMutability.ms`); a struct that holds one is a view and follows the rules of §3 Zero-Copy String Views, Storage. Not measured here: an interface or actor field and a module-level `let` of a bare `Span`. App code that wants to KEEP data stores `T[]` (alias + refcount keeps the buffer alive, still zero-copy) or `Vec<T>` (owns a copy). The implicit owning-container → `Span` coercion fires at every init/assign position — declaration, assignment, call argument, and object-literal field (the last closed 2026-08-28, `wrapSpanObjectFields` in spanLower).
2. **No Return**: A `Span<T>` cannot be returned from a function at all (checker-enforced since 2026-08-28: `cannot return Span<T>: a Span borrows memory owned by its source; return the owning container (Vec<T> or T[]) instead`) — regardless of where the Span was created.
3. **Parameter Primary**: The primary use case for `Span<T>` is as a function parameter — structurally safe (the callee's frame always dies before the caller's owner), zero-copy from every source (`T[]`, `Vec<T>`, `T[N]`, literals, slices).

4. **A view local is refused while the storage it reads can move** (checker-enforced since 2026-10-06, alike on C, JS and the Raiser VM). A `Span<T>`, `Borrow<T>` or a struct holding one, bound in a function body, borrows the variable, field or element path it was taken from (`xs`, `bag.items`, `s.asBytes()`, `xs[1..3]`, a view of a view). Between its creation and its last read, these are refused: growing or shrinking the borrowed array (`push`, `pop`, `splice`, `setLength`, …, also through an alias such as `const alias = xs`), reassigning it or a path above it (`xs = …`, `rows[0] = …` under a view of `rows[0].items`), passing it to a `ref`/`out` parameter or with `move`, and handing it whole to another binding (`const t = xs`):

   ```
   cannot borrow 'sp': what it borrows from ('xs') is potentially changed at 2:110 while 'sp' is in use; take the view after the change, or copy what it reads
   ```

   Legal, because the storage stays put: writes into elements or sibling fields (`xs[0].n = 5`, `xs[0] = { … }`, `bag.count = 3`, `rows[0].items.push(3)` under a view of `rows`), reassigning a sized array in place, ordinary calls that receive the array or its owner (`take(xs)`, `xs.indexOf(x)`, `world.kOf()`), a view of a call result or literal in the same block (the temporary lives to the end of the block), growth after the last read, and a view re-taken each loop iteration before the growth. A view whose source lives in an inner block (`sp = inner` inside `{ }`) is refused with `which does not live long enough`. Measured on the 2026-10-06 candidate: before, `const sp = xs as Span<S>` followed by 1000 `push` printed `3` on C and `1` on JS (ASan: heap-use-after-free); reassigning `xs`, `const t = xs` in an inner block and reassigning a viewed string did the same. Not checked: a callee that grows the array it receives (`function grow(a: S[]) { a.push(…) }` called as `grow(xs)`, or through a class or a value struct holding the array), a source changed through a closure, and a module-level view; a callee summary would close the first and is not built. A generic routine is checked in each instance (`firstAfter<T>` with a `Span<T>` local is refused at `firstAfter([1, 2], 3)`).

Safety tier and intent: `Span` is safe as a parameter by construction, checked as a local (rule 4), unchecked as storage. No lifetime annotations will ever enter the syntax (TS surface).

#### Value Bindings Are Read-Only Views (Checker-Enforced)

Value-typed bindings that look like copies are passed by pointer for speed; the checker preserves copy semantics by rejecting writes through them (landed 2026-08-23..28):
- **Value params** (`function f(v: Vec<T>)`): interior writes (`v[0] = …`, `v.x = …`) AND builtin mutators (`v.push/pop/shift/unshift/splice/sort/reverse/fill/…`) are compile errors. `T[]` params stay fully writable — aliasing is their contract, and the caller sees it.
- **for-of bindings** over value elements: same rule (the binding is a per-iteration copy); rebinding the loop variable stays legal; `T[]` elements stay writable.
- To mutate the CALLER's data, say so in the signature: `ref`/`out` params (write-back works on both backends since 2026-08-28). For a scratch copy, copy explicitly: `let local = v;`.
- Write-back is explicit: a struct extension that modifies its receiver uses `this ref x: S`.
  Follow the parameter modes above; a historical automatic mutation-inference plan is not
  permission to write through a value parameter.

#### Summary Table

| Type | Allocation | Passed As (C) | Ownership | Use Case |
| :--- | :--- | :--- | :--- | :--- |
| `T[]` | Heap | Pointer (RC) | Owned (reference) | General app logic |
| `Vec<T>` | Heap | Struct (Copy) | Owned (value) | Private/non-aliased arrays |
| `T[N]` | Stack | Struct (Copy) | Owned | SIMD, Buffers, Math |
| `Span<T>`| N/A | `ptr` + `len` | Borrowed | Performance, Parsers |


### JSON

Typed JSON parsing with TypeScript-native syntax. The type parameter `T` is required — no `any` fallback:

```typescript
interface Person {
    name: string;
    age: number;
}

// Parse with full type safety — returns Result<T, string>
const person = try JSON.parse<Person>('{"name": "Son", "age": 30}');
person.name    // normal struct field access, LSP autocompletes

// With try/catch fallback
const config = try JSON.parse<AppConfig>(raw) catch defaultConfig;

// Nested types — dot access chains naturally
const app = try JSON.parse<AppConfig>(readFile("config.json"));
app.server.host    // fully typed through nesting

// Stringify a struct, class or interface value
const json = JSON.stringify(person);  // '{"name":"Son","age":30}'
```

A declared `toJSON` is honoured, as ECMAScript SerializeJSONProperty does: a class method or an extension `function toJSON(this x: T): U` with no parameter besides the receiver is called on a value of static type `T` (top level, field, array element, `T | null`), and its result is serialized in place of the value. The result's own `toJSON` is not called again, but its fields' are. The name stays `toJSON` rather than the `to<X>` convention because `JSON.stringify` is a JavaScript site whose protocol is that name. Array elements are read-only views, so a class method that must serve an array element declares `toJSON(this: Readonly<T>)`; a plain `toJSON()` there is refused at the call with the message that names the declaration to write. The key argument ECMAScript passes is not passed.

```ms
class Money { cents: int32; toJSON(this: Readonly<Money>): string { return "$" + this.cents.toString(); } }
struct Pt { x: int32; y: int32 }
function toJSON(this p: Pt): number[] { return [p.x, p.y]; }
```

Measured 2026-10-30 on a candidate of this slice (corpus lanes C, `--danger`, JS and ESM, not the Raiser; corpus `jsonToJsonHonoured`, red on the installed `msc` build 73e18a165a, green on the candidate): `JSON.stringify(new Money(5))` prints `"$5"`, a `Pt` prints `[3,4]`, `interface Wrap { m: Money; p: Pt; n: Money | null }` prints `{"m":"$5","p":[1,2],"n":null}`, `Money[]` prints `["$1","$2"]`, a class whose `toJSON` returns an object prints that object (`{"v":7}`), one returning a `Money` prints `{"cents":9}` (not `"$9"`), one returning a holder of a `Money` prints `{"m":"$5"}`, and a class that declares only `toString` prints its fields as before. Not measured: `toJSON` on a union member or a generic instance, and a `Map` value (a `Map` is not serialized as JavaScript does, see above).

`JSON.stringify` of a `Map` writes the map's internal fields (`entries`, `indices`, `size`, ...), not `{}` as JavaScript does (measured 2026-10-30 on C with the installed `msc` build 73e18a165a; not measured on JS).

Implemented via monomorphization — `JSON.parse<Person>` generates a specialized parse function at compile time using `T`'s field names and types. Same mechanism as `Array<T>` and `Result<T, E>`.

### Macros
```typescript
macro deriveEq(target) {
    const fields = target.fields;
    // ... generate equality method at compile-time
    return target;
}

```

### Extern Declarations (FFI)

Foreign declarations are a trust boundary, not a proof of a native body's hidden effects,
retention or thread behavior. Access permissions, lifetime and result aliasing remain separate.

**Landed on main `fb69f51edc9`:** `@pure` was removed, without a replacement purity marker.
Borrowed operands reaching an extern are checked by provenance and receiving parameter kind,
not by a helper-wide native-call taint. Readonly Ptr/Span over value-only data can pass;
counted handles, opaque/writable pointers and Ref/ref/out slots remain restricted. Sink slots
still use the sink rules. This is not a general `func`/`noSideEffect` contract, proof of hidden
C state, or fresh-return guarantee. The checked receiver cases are extension methods, not
consts entering class-method bodies as `this`; that remains an enforcement hole.
Installed binary/support `d60be1a7f75` predates the change. See
[slot rules, gate evidence and limits](CONTRACTS.md#approved-contract-transitions).

```typescript
// Standard FFI (names match) — a header you @include declares the symbol
@include("stdlib.h")
extern function free(p: Ptr<void>): void;

// Aliased FFI (names differ) — `from` binds the C name
extern function myAbs(n: int32): int32 from "abs";

// cstring is used for zero-copy C interop. 
// Standard 'string' implicitly coerces to 'cstring'.
extern function printf(fmt: cstring, ...args: unknown[]): void;

extern class FILE { }
extern const STDIN: FILE from "ms_stdin";

// Object-Oriented FFI
extern class console {
    extern log(value: string): void from "msPrintln";
}
```

A module-level `extern let` or `extern var` is module state with static storage, as a module
`let` is: its address may be returned or kept in a module slot (corpus
`externLetAddressOutlivesTheCall`), and a task that reaches it through a function it calls is
refused (`… which uses module-level 'guardCounter'`, guard
`externVariableReachedFromTaskRefused`; Linux, macOS, 2026-11-20). A C variable each thread keeps
for itself is declared `@threadLocal extern let` ([A thread-local module let](#a-thread-local-module-let)).
An `extern const` is module state with static storage too, and a task may read it as C's promise
when its type holds no counted memory, as it may call a C `extern` function: a `Ptr<T>`, a number, a
`bool`, a `cstring` or a plain struct of those. Corpus `externConstReadFromTask` has four tasks read a
`Ptr<void>`, a `cstring`, a struct and an `int32` through callees and prints
`true 6 7 41 true 6 7 41`; corpus `externConstAddressOutlivesTheCall` returns and keeps the address
of an `extern const` struct (`true true true true 7 8`); both identical on c and danger, d87 Windows
x64, 2026-11-22. An `extern const` whose type holds counted memory (`string[]`) is refused in a task
as a module `const` of that type is (guard `externConstHoldingCountedMemoryRefused`). Not verified:
JS, where the externs bind C symbols.

The `from` string is formatted once, at the declaration, on every backend: `$1` becomes the
declared name and `$$` a literal `$`; any other `$` sequence is refused there. So
`extern function abs(x: int32): int32 from "$1"` names C's `abs` and `from "to$1"` on a function
`upper` names `toupper`. A `from` name without `#`, `@` or `(` is the name called, on C and on JS
alike: `from "Math.abs"` emits `Math.abs(x)` on JS. On JS, a `from` string containing `#`, `@` or
`(` is a pattern emitted in place of the call: each `#` takes the next argument, `@` the remaining
ones. A C build refuses such a pattern at its `extern` declaration, called or not; a declaration
meant for JS only sits inside `when (js) { … }` or in a `.jms` file. A pattern without a
placeholder is emitted as written:

```ms
extern function answer(): int32 from "(40 + 2)";              // answer() → (40 + 2)
extern function hashAt(s: string): int32 from "(#).indexOf('\\x23')";
```

Every `#` is a placeholder, a `#` inside a quoted JS string included, so a literal `#` is written
`\\x23` in the pattern (JS reads `\x23` as `#`). Anywhere in a pattern, inside a JS string or
not (a private name `#.\x1fsize`), `"\x1f"` emits a literal `#` and `"\x1d"` a literal `@`. The
declaration is refused when the pattern's `#` count differs from the parameter count (with `@`,
when it exceeds it), and the error names both counts; a `#` after `@` is refused too, since `@`
has taken every remaining argument. An extern class method whose `from` is a plain name is
still called on JS by its declared member name (`Clock.stamp()` for `from "Date.now"`).

Measured 2026-10-14 on `wt/fix-extern-pattern`: corpus `externPatternArity` prints
`42 hi 3 | 1 #x | 7 [1,2,3]` on JS, C drc and C orc (the C side defines plain functions under
`when`); `src/test/js/externPattern.ms` pins the count refusals and `src/test/c/externPattern.ms`
the C refusal. Measured 2026-10-15 on `wt/fix-extern-name`: the same program, extended, prints
`… | 3 65 4 #x@` on all three (`$1`, `to$1`, plain `Math.abs` / `fabs`, `\x1f`, `\x1d`); both
test files pin `$1`, `$$`, the refused `$2`, the plain JS name, the literal characters and the
`#`-after-`@` refusal. Not measured: extern class methods with a pattern, which the count check
does not cover (the C refusal does).

#### C function pointers: `CFunction<F>`

A function type `F` written in `.ms` is a closure, as the reference's proc type starts as one;
`CFunction<F>` is the plain C function pointer of the same signature, the counterpart of a
calling-convention pragma on the type. It is what a header's function-pointer typedef imports as,
so a `.ms` file needs no header to declare a callback slot:

```ms
type Compare = CFunction<(a: Ptr<void>, b: Ptr<void>) => int32>;
extern function qsort(base: Ptr<void>, count: uint64, size: uint64, compare: Compare): void;
struct Slot { destroy: CFunction<(p: Ptr<void> | null) => void> | null; k: int32; }

function descending(a: Ptr<void>, b: Ptr<void>): int32 { return (b as Ptr<int32>)[0] - (a as Ptr<int32>)[0]; }
qsort(xs as Span<int32> as Ptr<void>, 5, 4, descending);   // C receives the symbol `descending`
const plusTwenty = (pointerFromC as CFunction<(n: int32) => int32>)(22);
```

- A module-level function converts implicitly and reaches C as its symbol; a generic function is
  instantiated against the slot. A closure or lambda, a closure-typed binding and an `@inline`
  routine are refused where the value is formed (`… is a C function pointer, which holds no
  environment: a closure cannot fill it; pass a module-level function`).
- `CFunction<F> | null` is the C pointer with `NULL` for null, as `Ptr<T> | null` is: a struct field
  of that type has C's layout (`void (*destroy)(void*)`), has no destroy hook, compares with
  `null`, takes `null` and falls back through `??`. A `CFunction<F>` value converts to the closure
  type `F` where one is expected.
- `p as CFunction<F>` on a `Ptr<void>` is a C cast; `p as F` for a closure type `F` is refused,
  because a C pointer holds no environment (the reference casts to a closure only from a closure).
  `CFunction<T>` of a type that is not a function is refused at the annotation.
- On JS and the Raiser the type is `F`.
- A raise inside a function C calls back sets the thread's error flag and returns to C, as on the
  reference. A call to an extern handed a routine checks the flag when C returns, so a `try` around
  it catches the raise. When nothing on that thread reads the flag again, the thread's exit
  reports the error and ends the process with status 1 (`Error: unhandled exception: …`), as the
  end of the main thread does: a C thread's start routine, or an `@exportName` function a C thread
  calls. Before, that error was lost and the program went on with status 0.

Measured 2026-11-28 on the `wt/std-ms-string-cfn` candidate: corpus `cFunctionFromMetaScript`
prints `9,7,5,3,1|40 true -40|70|1|42|5 12|caught` on C and danger (rtx Linux and m1m macOS);
`cFunctionValuesOnEveryBackend` prints `10 6 5 6 10|4 true 8|true 10` on C, danger, JS and the
Raiser; `cFunctionRaiseOnForeignThreadFailsLoud` and `exportedFunctionRaiseOnForeignThreadFailsLoud`
stop with status 1 and the error on rtx, m1m and d87 Windows (all four programs green there),
where the installed compiler printed `joined 1` with status 0; `src/test/c/cFunctionPointer.ms`
pins the emitted C and the refusals. Not verified: a signal handler or an `atexit` routine that raises; an `async` function or generator stored as a
`CFunction` and called by C (it compiles and runs from `.ms`; C receives a future or iterator it
does not release). A routine C calls again after it raised raises again and the first error is
not released (the exception slot is overwritten).

The card's other shape, an `extern function` parameter written as a closure type for a C function
that takes a plain pointer (`cmp: (a: Ptr<void>, b: Ptr<void>) => int32` bound to `qsort`), still
fails in the C compiler: the declaration says the C function takes a closure, and a foreign
declaration is trusted. Write `CFunction<…>` there.

#### Functions that raise nothing: `NoThrow<F>`

`NoThrow<F>` is the function type `F` that raises nothing, the counterpart of `raises: []` on a proc type: a call through a `NoThrow` value carries no error-flag test and does not make its caller a raiser. It wraps a closure type or `CFunction<F>`:

```ms
type Visit = NoThrow<CFunction<(p: Ptr<void>) => void>>;
struct Table { visit: Visit; }
function calm(p: Ptr<void>): void { }
const t: Table = { visit: calm };   // converts: the checker sees calm raise nothing
function run(t: Table, p: Ptr<void>): void { t.visit(p); }   // no test after the call; run is not a raiser
```

- A function value converts to `NoThrow<F>` only where the checker sees it raise nothing: a module function, an extern without `@throws`, or a lambda whose body raises nothing. One that throws, calls a raiser or is marked `@throws` is refused naming the cause; a function value of unknown raises (a `CFunction<F>` parameter) is refused. `x as NoThrow<F>` asserts it, unchecked.
- The refusal runs at every slot site tested: argument (generic and not), `return`, array element and `push`, default parameter, nested literal field, both arms of a conditional, both sides of `??`, class field initializer, assignment to a variable or a field.
- An `extern` call that is handed a function value tests the error flag afterwards unless the extern's parameter at that position is `NoThrow<F>`; a parameter typed `CFunction<F>` keeps the test, because the extern may call a value that raises. Measured on rtx: `atexit(hook)` through a `NoThrow<CFunction<() => void>>` parameter, by plain conversion and by `as NoThrow<...>`, emits no `msErr` test; through a `CFunction` parameter it emits one.
- A `NoThrow<F>` value converts to `F`. `Box<NoThrow<F>>` and `Box<F>`, and `NoThrow<F>[]` and `F[]`, are distinct and refused in both directions. A generic struct field `NoThrow<CFunction<(x: T) => void>>` holds the quiet function through each instance.
- `type Wrap<F> = NoThrow<F>` is refused (`NoThrow<F> takes a function type, got 'F'`), as `CFunction<F>` and `Sendable<F>` refuse a type parameter.
- The verdict is read off the callee expression's type: field, parameter, local, cast, `!`, an `if` narrowing and a call result.

Measured 2026-12-06 on m1m with a candidate of `wt/std-ms-string-lane-nothrow`: `src/test/c/raiseChecks.ms` 26/26 (3 of the 4 new tests red on the base `raises.ms`); `src/test/handoff/noThrowSites.ms` 6/6; corpus `noThrowFunctionValue` prints `55 110 55 54 33` on c, danger, js, esm and the Raiser. Not verified: a `NoThrow` value on the Raiser called with a call as its argument stops at module init with `Move … across register classes` (`noThrowFunctionValueNestedCall`, `@xfail(raiser)`; the same call through `CFunction<F>` runs); a conditional arm that is itself a `NoThrow` value.

#### Extern structs

```ms
@include("sys/stat.h");
extern struct Stat from "struct stat" {   // a C struct tag, only the fields read
	st_mode: uint32;
	st_size: int64;
	st_mtime: int64;
}
extern struct Pair { b: int64; }           // a C typedef named like the struct
extern struct DIR;                         // opaque: only `Ptr<DIR>` crosses
extern function cStat(path: cstring, ref buf: Stat): int32 from "stat";
```

An `extern struct` with a field list declares a struct the header defines. `from "<C name>"`
goes before the field list (after it is a parse error); without `from` the C name is the declared
name. The header owns the layout: no struct is emitted, a value is declared with the C name
(`struct stat st`), a field is read and written by its C name (so a field that is a C macro, like
`st_mtime` on macOS, works), and the fields declared may be any subset of the C fields, in any
order. A literal zero-fills the whole C struct (`memset(&v, 0, sizeof(struct stat))`) before it
sets the fields it names. `sizeof S` is C's `sizeof`, never a size computed from the declared
fields; on JS, where no C layout exists, `sizeof S` is refused. A field declared `cstring` over a
C `char[N]` array reads the array as a C string (`e.d_name as string` for `struct dirent`).

Measured 2026-10-21 on `wt/fix-extern-struct-tag`: corpus `1140-externStructTag` prints
`dir true | file 6 true | missing|f.txt:8` (`struct stat` through `stat`, `struct dirent` through
`readdir`) and `15 8 2 1 23 800 true true` (a non-prefix subset of fields copied by value and
passed as `Ptr<S>`; `sizeof` equal to C's for a tag and for a typedef) on C drc, C orc, `--danger`
and under ASan; the compiler before the change failed to parse the tag form and folded `sizeof`
of a 24-byte typedef struct declaring one `int32` to `4`. On JS and raiser an extern struct is a plain object: a three-line program that builds a
`Stat`, adds 1 to `st_mode` and prints it prints `8` on both; on C the same program without the
`@include` fails in the C compiler (`struct stat` is incomplete). Not measured: a field whose name
is a C keyword.

A struct imported from a C header (`import { S } from "./s.h"`) is an extern struct with every C
field, and on the C backend its layout is MetaScript's when every field translates exactly: an
integer, float or `bool` of the same width, an enum of `int` size, a data pointer, a fixed array
of such fields (`char c[5]` is `int8[5]`), or a nested struct or union of the same kind. A header
union of such members is laid out as C lays it out: every member at offset 0, its size the largest
member rounded up to the strictest member alignment. Then `sizeof S` is a constant that fits a
`size_t` field with no cast (`const o: S = { size: sizeof S, … }`, the versioned-struct idiom),
the struct can be embedded in a MetaScript struct, and the build asserts its size, alignment and
each field offset against C (`_Static_assert`), so a wrong translation stops the C compile. A
header struct that is or holds a bitfield, an anonymous member (an unnamed `union { … };` too), a flexible array, a
`packed` or `aligned` attribute, `_Alignas`, a `#pragma pack` other than the default, a function
pointer, or a field whose C width has no exact MetaScript type keeps C's layout: `sizeof S` is
C's `sizeof`, an `int32` that is not a constant, and storing it in a `uint64` field needs
`sizeof S as uint64`; the refusal names the `sizeof`. Only 64-bit targets fold. JS and raiser
refuse `sizeof` of any header struct.

Measured 2026-10-22 on `wt/fix-header-sizeof`: corpus `1141-headerStructSizeof` prints
`24 true 7 true | 64 true` and `152 152 | 32 3 | 8 true` (a module-level and a local versioned
initializer whose `size` is `24ULL` in the emitted C, a 64-byte struct nesting it passed by value
to C and through a MetaScript function, an embedding MetaScript struct of 32 bytes, and a union
through `as uint64`) on C drc, C orc, `--danger` and under ASan; the compiler before the change
refused both initializers. Haro's libghostty-vt imports fold 9 of their 10 `size: sizeof …`
sites; `GhosttyStyle` held a union and needed `as uint64` (msc 0.3.3 folded it to 96, C says 72).

Measured 2026-10-22 on `wt/fix-header-union-sizeof`: corpus `1143-headerUnionSizeof` prints
`8 true | 48 true 6` and `24 true | 8 true | 12 true | 24 true | 88 true`, each equal to clang's
`sizeof` on arm64 macOS: a top-level union, a struct holding a union of a 3-byte struct (the
`GhosttyStyle` shape, passed to C), a union of a padded struct, `char[5]` + `int64`, `char[9]` +
`int32` rounded to 12, a union nested in a union, and a struct holding them all, every one stored
into a `size_t` or `uint64` slot with no cast, on C drc, C orc, `--danger` and under ASan; the
compiler before the change refused them. A /tmp copy of `GhosttyStyle` folds to `72`.
The per-shape decision (sizes measured with clang for arm64 macOS and x86_64 Linux) is pinned by
the tests in `src/module/cimport/emit.ms`. Not
measured: a 32-bit target, Windows, and system structs such as `struct stat`, which cparse does
not translate (its include stubs declare no fields), so they stay opaque or hand-written.

### Distinct Types
```typescript
type UserId = distinct number;    // Nominal typing wrapper
type Email = distinct string;     // Cannot assign string to Email
```

#### Delegating a distinct

`@delegate` opts a distinct type into selected behavior of its base without making
the two types identical. It is a compiler intrinsic decorator, not a keyword,
inheritance, an ownership borrow, or a runtime permission check.

```ms
struct Counter { value: int32; }
function read(this c: Counter): int32 { return c.value; }
function add(this ref c: Counter, by: int32): void { c.value += by; }

type TaggedCounter = distinct Counter;
@delegate function read(this c: TaggedCounter): int32;
@delegate function add(this ref c: TaggedCounter, by: int32): void;
@delegate type CounterFields = distinct Counter;

const base: Counter = { value: 4 };
let tagged = base as TaggedCounter;
tagged.add(2);
const fields = base as CounterFields;
console.log(tagged.read() + "/" + fields.value);
```

The two forms are deliberately different:

- **On a function:** declare the signature without a body. The compiler resolves
  the same-named function using the distinct parameters' base types and uses that
  implementation. A `this ref` parameter stays by-reference. Each function must
  opt in separately; declaring one does not expose every base method.
- **On a distinct type:** expose its base's fields through member access. This
  does not automatically delegate the base's methods. Writes still follow the
  receiver's mutability and value-copy rules.

The decorator takes no arguments. A delegated function must have a distinct
parameter and a matching base function; incompatible return types, a supplied
body, an extern declaration, and a generic base function are refused. A phantom
generic distinct whose base does not depend on its type parameter can delegate;
the concrete base function is still not generic.

The public spelling is `@delegate`; `@borrow` is not a compatibility alias.

#### Comparing a distinct

A distinct type does not inherit its base's comparisons. `==`, `!=`, `===`, `!==`, `<`, `<=`,
`>` and `>=` on two values of `type UserId = distinct int32` are refused until the program
declares or delegates one, and the refusal names the line to write:

```ms
type UserId = distinct int32;
@delegate function `==`(this a: UserId, b: UserId): boolean;
@delegate function `<`(this a: UserId, b: UserId): boolean;
```

`==` gives `!=`, `===` and `!==`; `<` gives `>`; `<=` gives `>=`. Delegating `!=`, `>` or `>=`
itself is refused (`no !=(int32, int32) to delegate to`). A delegated comparison is the
base's own: built in for numbers, strings, enums and structs, or the routine the base declares.
A distinct compared with its base, a literal or another distinct is refused with or without a
delegate (`a distinct type compares only with itself — convert one side with as`). A brand
(`int32 & { __brand: "Id" }`) compares as its base. A struct with a distinct field compares
that field through the field type's comparison; the std routine that folds the fields sees the
delegate only when it is exported.

Measured 2026-10-21 on C, JS and the Raiser with the candidate of `wt/trace-distinct-compare`:
corpus `distinctDelegatedComparison` (string, int32, struct, enum, phantom generic, distinct of a
distinct, struct field, a declared routine and a delegate to the base's routine) prints the same
on all three, and handoff `distinctComparison` pins the refusals. Not measured: a distinct of a
class or of a nullable type.
This does not rename `Handle.borrow` or other ownership-borrowing APIs.

The intrinsic symbol is exported by the system prelude:
`std/core/system/index.ms` for C and `std/core/system/index.jms` for JS, as
`@builtin("delegate") export extern function delegate(): void;`. No import is
needed. The declaration identifies a compiler intrinsic; a delegated call uses
the selected base function, not a runtime call to `delegate()`.
Go-to-definition on the decorator resolves to that prelude declaration.

Measured on 2026-09-30 with the `msc-delegate` candidate in `wt/std-solana`:

| Surface | Command / request | Observed result |
|---|---|---|
| Example above | `msc-delegate run example.ms`; JS build plus Node | Both print `6/4`; the copied `tagged` value changes, `base` does not |
| Function/type forms, phantom generics, nested distincts, ref receivers, value copies | `src/test/corpus/programs/661-borrowDistinct.ms` on C and JS | Both print `key=42/42/42 dot=21/3/maker/5 generic=42/42 fields=21/5 ref=8 copy=5/5` |
| Definition of function/type decorators and their generic variants | Native LSP `textDocument/definition` | All four resolve to `std/core/system/index.ms:61`, the `delegate` declaration |

This measurement did not run a Solana binary or an editor client; navigation was
exercised through the actual language-server protocol. The filename of corpus 661
retains its historical spelling.

#### Reading a distinct thunk

A `distinct` over a function type is callable (`count()`) and widens one way into that function type. It
is never read implicitly on its own: a type that wants bare reads declares the `valueOf` protocol (see
"Convention-based dispatch protocols").

#### A brand over an array

`uint8[] & { __brand: "Bytes" }` is a brand like `int32 & { __brand: "Id" }`: the array underneath, a
different type on top. The brand widens to its base, the base never narrows to it without `as`, and a
`toString` declared for the brand applies to that brand only.

```ms
type Bytes = uint8[] & { __brand: "Bytes" };
function toString(this b: Bytes): string {
	let out = "<b";
	for (const x of b) out += " " + x.toString();
	return out + ">";
}
const raw: uint8[] = [97, 98];
const b = raw as Bytes;
console.log(`${b} | ${raw}`);      // <b 97 98> | 97,98
const wrong: Bytes = raw;          // error: Type 'uint8[]' is not assignable to type 'Bytes'
```

Measured 2026-10-30 with the candidate of `wt/std-ms-string-lane-d` (corpus `brandArrayPrintsDeclaredText`,
`brandArrayWidensToBase`, handoff `brandArrayRelations`):

| Use of `b: Bytes` | Result |
|---|---|
| `b[i]`, `b.length`, `for (x of b)`, `[...b]`, `b[1..3]` | the array's own; the same on C, `--danger`, JS, ESM and the Raiser |
| passed as `uint8[]`, `Readonly<uint8[]>`, `Readonly<Span<uint8>>` or a generic `T[]` (`T` = `uint8`) | accepted |
| extension `this x: uint8[]` called as `b.f()` | found; an extension declared `this x: Bytes` wins when both exist |
| a `Map<string, Bytes>` value, a `Bytes[]` element, a class field | accepted |
| `${b}`, `String(b)`, `"y" + b`, `acc += b`, `b.toString()` | the brand's declared `toString`; `${raw}` still prints `97,98` |
| `const w: Bytes = raw`, `Bytes` into `Words` (same base, other brand), `Bytes` into `Wide` (`int32[]` base) | refused, `Type 'X' is not assignable to type 'Y'` |

An intersection that is neither all object types (merged into one struct) nor a brand is refused with
`cannot represent the intersection '...'`; before, it silently became its first operand (`uint8[] &
{ __brand: "X" }` was plain `uint8[]`). The emitted C of a brand-typed loop, spread and slice differs from
the plain array's by one same-type cast. Not measured: a brand over a fixed-size array, `Map` or class
(a fixed-size array and a type that is no number, string, boolean, char or array and no object are refused; a `Map` with a brand object produced no error and was not examined further), and DRC under ASan.

### Quote Expressions
```typescript
// Capture a block of code as an AST (for macros)
const code = quote {
    const x = 1;
    console.log(x);
};
```

### Unreachable
```typescript
unreachable;    // Mark code path as impossible (crashes in debug)
```

### Out Parameters
```typescript
function parse(input: string, out result: AST): boolean {
    result = parseAST(input);
    return true;
}
```

### Sink Parameters
```typescript
extern function push<T>(this arr: T[], sink value: T): void from "&msGenericArrayPush";
```
`sink name: T` says the routine takes ownership of the argument: the caller passes it
consumed and does not destroy it afterwards. It is a contextual modifier like `out` /
`ref` — a parameter may still be *named* `sink` (`f(sink: int32)` compiles). Overload
scoring, literal fitting and generic binding look through it, so `a.push(0)` on a
`uint8[]` picks the same overload as without the modifier.

A function, method or constructor with a body takes `sink` too: the callee owns the
parameter and destroys it at scope exit unless it moved it on, and a caller that still
uses its value afterwards passes a copy. Measured 2026-10-27: `function add(n: Node,
sink k: Node) { n.kids.push(k); }` prints the same on C and `--target=js`; corpus
`1129-sinkParamOwnership` (functions, methods, constructors, generics, under `@maxrss`)
and `1130-sinkParamSuspend` (async and generator routines) pin it. A function type or an
override whose `sink` positions differ from the one it is matched against is an error. An
actor method refuses `sink`, `ref` and `out`. Literal fitting, generic binding and `sink`
as a parameter name: `src/test/handoff/sinkParam.ms`.

A constructor takes a parameter with no `sink` written when its body keeps it on every path, before
anything that can leave the constructor: a store into a field or another slot that holds a count, an
element of an object or array literal, a parameter property, an argument of a `sink` parameter, a
written `move`, or an argument of another constructor (`new K(p)`, `super(p)`) that keeps it. The
caller's last use then moves in. A parameter the body only reads, keeps through an `Unowned` or
uncounted slot, stores under a condition, in a loop, after a `return` or a `throw`, after a call, a
`new`, a getter or a field initializer that calls (any of them may throw), as a parameter property
after `super(...)`, hands to a function or method, or hands to a constructor of a module that imports
this one back, is lent: the caller keeps the value to the end of its scope and the constructor copies
it where it stores it. So the parent in `new Kid(parent)` with
`up: Unowned<P> | null` lives as long as its caller holds it; when a constructor took every parameter,
the edge read a destroyed parent. Measured 2026-11-12 on a candidate of tree `de58c4078ae0`: corpus
`constructorLendsAParameterItOnlyStoresUnowned`, `constructorParameterOwnershipAgreesAcrossModules`
and `constructorHandsAParameterAcrossAnImportCycle` print their values on C, danger, JS, the Raiser
and under SAN, and each stops on main 12379b8ae2b9 with `an Unowned<P> edge was read after its P was
destroyed`; `src/test/handoff/ctorSunkParams.ms` lists the shapes that take and those that lend.
Counted per construction on the same rule (a bench of 15 constructor shapes, 100000 rounds each,
`MS_DRC_STAT`): a direct store, `super`, a nested `new`, an inherited and a generic constructor pay no
count, as before; a constructor that hands its parameter to a helper function or method, or stores it
under `if`, pays one count pair it did not pay before.

The throw exits were measured 2026-11-12 on a candidate of tree `42075e8aef4d` (rtx, against main
`1b493b622aca`): corpus `constructorLendsAParameterItStoresAfterAPossibleThrow` prints `a b c d e f`
on C, danger, JS, the Raiser and under SAN, and stops on main's C, danger and Raiser with the dead
edge; a constructor that stores a parameter after `super(n)`, after `new Slot()` or after a call
pays one count pair per construction it did not pay before, the other eighteen constructor shapes of
the bench count the same. Not reached: a constructor that stores the parameter and throws afterwards
takes it, and the half-built object destroys it with itself (`class K { own: P; constructor(p: P,
on: boolean) { this.own = p; boom(on); } }`); until 2026-11-13 the caller's edge then read a destroyed
target on C and the Raiser while JS printed, and since then the caller's local keeps the object
while it can still read the edge (§Stored back edges).

On C under DRC the compiler also infers `sink` for a parameter the body keeps on every exit: it
stores it into a field or a non-local, puts it in an object or array literal, or passes it to a
`sink` parameter, on every path and before anything that can leave the function (a `return`, a
`throw`, a call that may throw), where that slot holds a count: a store into a `Cursor` or `Ptr` slot
takes no ownership and leaves the parameter borrowed. A store under a condition, in a loop, inside a
`try`, or after an early `return`, a `throw` or a call leaves it borrowed too, because on the exit
that did not store it the function would destroy the caller's value. It does so only where no caller can see the routine's type: a routine
used as a value, given a native or library export name, overloaded, overridden or dispatched, async, a generator, generic,
or one that builds a closure keeps its parameters borrowed. A caller's last use then moves
in instead of being copied. Measured
2026-10-28: corpus `inferSinkParamsRcBudget` runs 640008 rc operations on the compiler before
the pass and 400008 with it (`@maxrcops: 410000`), and `inferSinkParamsBoundaries` keeps the
excluded routines borrowed across modules; `inferSinkParamsUncountedSlots` runs 280004 rc
operations when cursor-slot stores count as sinks and 160004 when they do not
(`@maxrcops: 170000`).

Until 2026-11-12 the inference skipped only `if` and `switch` branches, and a function that returned
early, looped zero times or threw before its store destroyed the caller's last-use value: an
`Unowned` edge to it then read a destroyed target on C while JS and the Raiser printed. Measured
2026-11-12 on a candidate of tree `42075e8aef4d` (rtx, against main `1b493b622aca`): corpus
`functionLendsAParameterItDoesNotKeepOnEveryExit` prints `a b c d e f g h i kept` on C, danger, JS,
the Raiser and under SAN and stops on main's C and danger. The cost, on the same pair of compilers:
compiling the compiler, 1674 parameters were inferred before and 520 are now (863 routines changed,
most because some call sits before the store, and every call the compiler cannot prove silent counts
as able to throw); emitting the compiler's own C runs 0.04% more `rc.inc` (`MS_DRC_STAT`, 1,351,089,451
to 1,351,606,520 and 1,309,368,348 to 1,309,977,665 on two runs of each); per call, a store after a
call, after an early `return` or after a `throw` guard pays one count pair it did not pay, and the
other function shapes of the bench count the same. Wall time and instructions were not measured (the
host was loaded and has no counters).

## Proxy

`new Proxy(target, handler)` intercepts every member read and write of `target` through
the handler's traps, as in TypeScript, with one meaning on C and JS. Where TypeScript types
a trap's key as `string | symbol` and its value as `any`, MetaScript types each trap by the
key it is called with, and decides at compile time which trap runs for which key. This is
how Proxy fits a language with no `any` and no dynamic member lookup on native targets
(Primitive Types): nothing about a key is looked up at run time.

```ms
interface Todo { title: string; done: boolean; }

class Traps {
    get<K extends keyof Todo>(target: Todo, key: K): Todo[K] {
        track(target, key);
        return Reflect.get(target, key);
    }
    set<K extends keyof Todo>(target: Todo, key: K, value: Todo[K]): boolean {
        notify(target, key);
        return Reflect.set(target, key, value);
    }
}

const p = new Proxy(todo, new Traps());   // Proxy<Todo, Traps>
const t: string = p.title;                // traps.get(todo, "title")
p.done = true;                            // traps.set(todo, "done", true)
p.done = "yes";                           // error: got string, expected boolean, as in TypeScript
p.owner;                                  // error: 'owner' is not a key of 'Todo'
```

### A `Proxy<T, H>` is not a `T`

`new Proxy(target, handler)` has the type `Proxy<T, H>`, where TypeScript gives it `T`.
It holds the target and the handler, and it converts to nothing else:

```ms
function show(t: Todo): void { console.log(t.title); }
show(p);            // error: got Proxy<Todo, Traps>, expected Todo
p === todo;         // error: a Proxy<Todo, Traps> and a Todo are different types
```

A function that reads a `Todo` reads its fields directly, so letting a proxy in would either
skip the traps (a store that stops tracking, silently) or make every `Todo` read in the
program able to dispatch (a cost on all code that never sees a proxy). A function meant to
take the proxy names `Proxy<Todo, Traps>`, or an alias the library exports
(`type Store<T> = Proxy<T, StoreTraps<T>>`).

A `Proxy` has no members of its own: every `p.name` is a key of `T`, so no proxy member can
shadow a field of the target. `proxyTarget(p)` returns the target, without the traps.

JavaScript libraries built on Proxy meet the same split at run time: the proxy and the
object it wraps are two identities, and Vue (`toRaw`) and Svelte
(`state_proxy_equality_mismatch`) warn about comparing or mixing them. MetaScript reports
it where the code is written.

### Traps

| trap | called for | typed as |
|---|---|---|
| `get` | `p.key`, `p["key"]`; on an array `p[i]` and `p.length` | `get<K extends keyof T>(target: T, key: K): T[K]` |
| `set` | `p.key = v`, `p["key"] = v`; on an array `p[i] = v` and `p.length = n` | `set<K extends keyof T>(target: T, key: K, value: T[K]): boolean` |
| `has` | the steps of an array method that test an index | `has<K extends keyof T>(target: T, key: K): boolean` |
| `deleteProperty` | the steps of an array method that remove the last index | `deleteProperty<K extends keyof T>(target: T, key: K): boolean` |

A `set` or `deleteProperty` that returns `false` fails the write with an `Error`, as
TypeScript's strict mode does: `'set' on a Proxy returned false for the key 'title'`.

A trap the handler leaves out does what `Reflect` does on the target. `has` and
`deleteProperty` answer only the steps of array methods: MetaScript has no `for…in` and no
`delete` on an object of known keys, and `"title" in p` is an error (`'in' on a Proxy<Todo,
Traps> would skip its 'has' trap: test the key on proxyTarget(p)`). The other traps of
TypeScript's `ProxyHandler` are refused with an error naming the trap: `ownKeys`, because no
operation lists the keys of a proxy, so it would never run; `defineProperty`,
`getOwnPropertyDescriptor`, `getPrototypeOf`, `setPrototypeOf`, `isExtensible`,
`preventExtensions`, `apply` and `construct`, because they belong to JavaScript's object
model of property descriptors, prototypes and callable objects, which MetaScript objects do
not have.

The trap call is written where the proxy is used, so the handler's class needs to be visible
there: a handler used outside its module is exported from it, or the access is an error
saying so (`the 'get' trap of 'Hidden' cannot be called here: export 'Hidden' from its
module`).

### `Reflect`

`Reflect.get`, `Reflect.set`, `Reflect.has` and `Reflect.deleteProperty` do the plain
operation, typed like the traps, so a trap can do its work and then defer to it.

| | an object | an array |
|---|---|---|
| `get(t, k)` | the field | the element, or the length for `"length"` |
| `set(t, k, v)` | writes the field, `true` | writes the element; at index `length` appends; `"length"` shorter cuts the array, equal keeps it |
| `has(t, k)` | `true` | whether the index is inside the array; `true` for `"length"` |
| `deleteProperty(t, k)` | `false` | at the last index removes it; past the end `true`; `false` for `"length"` |

An array in MetaScript has no holes, so what would leave one is an `Error` where JavaScript
would make the hole: `Reflect.set` past the length (`a write at index 5 would leave a hole in
an array of length 1`), a `"length"` larger than the array, and `deleteProperty` at an index
other than the last.

### A key written in the source costs no lookup

Each trap is instantiated once per key it is called with, the key a constant of that
instance. `target[key]` with a constant key is the field itself, so on C `p.n` through the
`get` above costs the read of `todo.n` plus the trap body: no string compare, no hash. A key
held in a variable of a key type is refused (`a Proxy is indexed by a key written in the
source; '"title" | "done"' is not one`), as `todo[k]` is; a `const` holding one literal key
is that key.

A compound write is a read then a write: `p.n += 2` is `set(t, "n", get(t, "n") + 2)`, and
`p.n++` the same with `+ 1`, as a statement. A receiver or an index with effects is evaluated
once: `next()[at()] += 1` calls each once.

### Arrays

On a `Proxy<E[], H>` an index read or write goes to `get` / `set` with the index as key,
typed `number`, with the element `E` as value, and `length` is the key `"length"`, typed
`number`. For `T = E[]`, `keyof T` is `number | "length"` and `T[K]` is `E` for a number `K`
and `number` for `"length"`, so one handler generic over `T` serves objects and arrays.

A method call runs the method's steps as the language specification defines them for any
object, each step through a trap: `p.push(x)` is `get "length"`, `set` at that index,
`set "length"`; `p.pop()` is `get "length"`, `get` the last, `deleteProperty` it, `set
"length"`; `p.shift()` moves each element down one (`has`, `get`, `set` per element) and then
deletes the last and sets `length`. The methods with steps in std are `push`, `pop`, `shift`,
`splice(start, count)`, `reverse`, `fill`, `sort` (with or without a comparator), `map`,
`filter`, `some`, `find`, `findIndex`, `findLastIndex`, `indexOf`, `lastIndexOf`,
`includes`, `join`, `slice` and `at`; each takes the arguments and returns what the same
method of a plain MetaScript array does (`push` returns nothing, `pop` of an empty array is
an error). Any other method, or another arity, is an error naming it, never a call on the
raw array that would skip the traps:

```ms
q.count();          // error: 'count' with 0 argument(s) has no trap form on a Proxy of an array:
                    //        declare 'count' in 'H' to override it, or call it on proxyTarget(p)
```

`for (const x of p)` reads as JavaScript's array iterator does: `get "length"`, then `get`
the index, for each element, and a last `get "length"`.

A handler may override a method by declaring it with the method's name; the compiler then
calls `handler.method(target, ...args)` instead of the steps:

```ms
class ListTraps<E> {
    get<T, K extends keyof T>(target: T, key: K): T[K] { track(target, key); return Reflect.get(target, key); }
    set<T, K extends keyof T>(target: T, key: K, value: T[K]): boolean { notify(target, key); return Reflect.set(target, key, value); }
    push(target: E[], item: E): void {
        target.push(item);
        notify(target, "length");
    }
}

const p = new Proxy(items, new ListTraps<number>());
p.push(3);          // traps.push(items, 3): no get or set
p[0] = p[1];        // traps.get(items, 1), then traps.set(items, 0, …)
```

The override works on the target directly and does its own tracking. It exists for the
methods where the steps cost too much (`shift` on `n` elements is about `3n` trap calls) or
where reading `length` inside a write would track it and re-run the reader that wrote it,
the loop Vue's array instrumentation exists to break.

A method through a proxy of an object is an error (`a Proxy calls no method of its
target`), unless the handler overrides it: a method of `T` would run on the target behind the
traps. A field that holds a function is a key like any other, read through `get` and called.
`for…of` over a proxy of an object is an error (`for-of over a Proxy needs an array target;
'Todo' is not one`).

One difference from JavaScript remains: there, `p.push(x)` first calls `get` with the key
`"push"` and calls what it returns. MetaScript does not call `get` for a method key, because
returning the method as a value would cost a closure per call.

### Same meaning on C and JS

The JavaScript backend emits the same trap calls as C: no JavaScript `Proxy` object is
created, so both backends run the same std steps in the same order and give the same
result. A `Proxy` therefore cannot cross an `extern` boundary into foreign JavaScript, which
would see no interception; that is an error at the boundary.

### Why this shape

- **Interception at compile time, on a type with no fields of its own.** A `Proxy<T, H>`
  shows no fields, so the checker rewrites every member access of it into the trap call for
  its key. Design inspiration: Nim's `distinct` types with its dot operators, and Haxe's
  `abstract` types with `@:op(a.b)`, which compile to C++ and JS from one source.
- **A trap typed by its key.** `get<K extends keyof T>(…): T[K]` follows TypeScript's own
  `keyof` and indexed access types; Swift's key-path member lookup types the member the
  same way (`KeyPath<Root, Leaf>`, `Leaf` taken from the member).
- **One instance per key.** Generic code instantiated per compile-time value, as Zig's
  `@field` with a `comptime` name and Nim's `static` parameters do, makes a constant key a
  field access.
- **Not a `T`.** Every typed language with member interception keeps the wrapper apart
  from the wrapped type: Nim's `distinct`, Haxe's `abstract` without a `to` conversion,
  Swift's dynamic-member wrappers, Scala's `Dynamic`, dioxus's `Store<T>`.
- **Arrays follow the specification, with overrides.** The steps are what JavaScript
  does, so code ported from Solid, Vue or Svelte meets the traps it expects, and `Reflect`
  is the default each trap defers to, as in JavaScript. The override is Vue's array
  instrumentation, chosen statically.

Rejected:

- **A proxy is a `T`**, as TypeScript types it: every object of `T` would carry a dispatch
  on every member access, paid by all code for the sake of the proxied values.
- **A conversion from `Proxy<T, H>` to `T`**: the converted value reads a copy or the raw
  target, so tracking and writes are lost without a word.
- **Array methods only as handler-declared methods** (dioxus, Vue's collections): every
  handler would restate each array method, and what `push` means would differ per handler.
- **A call trap** for method calls (Nim's `.()`, Scala's `applyDynamic`): a trap
  TypeScript's `ProxyHandler` does not have.
- **`get` called for method keys**, as JavaScript does: one closure per method call.

## Memory Management

Memory-management modes and host restrictions are owned by [BARE.md](BARE.md);
the command parser is `src/compiler/options.ms`. Do not infer an allocator API or current
option spelling from an old ORC/NONE design table.

Value copying, shared references, non-owning views and user lifecycle hooks are separate
contracts above, not one “shared by default” rule. Placement rationale is in
[ANALYZER.md](ANALYZER.md); foreign retention and internal enforcement limits are in
[Advanced contracts](CONTRACTS.md).

## AST node kinds

`NodeKind` in `std/meta/node.ms` is the list; macros access it through `std/meta`.
Do not infer runtime support from an AST node's existence.

## Compilation Pipeline

Phase ownership and backend differences are defined in [PIPELINE.md](PIPELINE.md).
An emitted representation is not an additional language rule or support certificate.

## Testing Framework

Built-in testing via the `test` and `assert` keywords. Tests are compiler intrinsics — `assert` is a keyword-level statement that gives the compiler access to the expression AST for power assert instrumentation. Test code is stripped from non-test builds.

```typescript
test "addition" {
    assert add(1, 2) === 3;
}

test "ternary" {
    const sign = x > 0 ? "pos" : "neg";
    assert sign === "neg", "negative value should give neg";
}

test "setup" {
    const s = setup();
    assert s !== null;
}
```

### Power Assert

Inside `test` blocks, `assert` automatically instruments compound expressions to capture intermediate values. On failure, it displays each sub-expression value with vertical bar markers showing position:

```
Power Assert Failed:
  assert a.x === b + c
         |   |    | | |
         |   |    | | 3
         |   |    | 5
         |   |    2
         |   false
         42
```

Decomposed expression types: binary (`===`, `+`, etc.), member access (`a.x`), unary (`!x`), call expressions (`f(x)`). Literals are not captured (their value is obvious from the source).

Outside `test` blocks, `assert` emits a simple abort on failure — no power assert decomposition.

### Running Tests

Run with `msc test file.ms`.

| Syntax | Behavior |
|--------|----------|
| `test "name" { ... }` | Register a test case |
| `assert expr;` | Assertion — power assert in tests, abort outside |
| `assert expr, "msg";` | Assertion with custom failure message |

Output: `PASS`/`FAIL` per test, summary line (`N passed, N failed, N skipped`), exit code 1 on any failure.

## Reserved Words

`type` is reserved in MetaScript. Use `tokenType`, `nodeType`, etc. for field names.

## Appendix: historical design records

These records preserve reasons, rejected alternatives and scoped observations, not another
specification or a capability roadmap. They were relocated from the earlier collection design
notes at source tree `b4fca565de636563d4c7f0448eb391ea83128898`; that is the relocation source,
**not** the compiler tree on which every old measurement ran. Dates and any stated conditions
belong to the original observations. Missing compiler revisions, hosts or flags were not
reconstructed, and no historical benchmark was rerun for this move. Do not infer current
performance or enforcement from them. Current BitSet contracts are in [BitSet<E>](#bitsete).

### Collection race diagnostics: recorded rationale

The early collection notes (added 2026-09-16) chose a fatal diagnostic rather than a
catchable exception for detected overlapping mutation: once container state may be corrupted,
catching an exception and continuing to use it cannot make that state trustworthy. The
write flag was described as best-effort detection, not a lock or proof that races cannot occur.
This preserves the reason for that error policy, not a promise of detection coverage or permission to share
mutable containers across threads. Cross-thread use remains governed by the language's ownership
and concurrency contracts.

### `BitSet<E>` — typed ordinal set (design record, 2026-09-07)

**Historical, non-normative.** The record begins on 2026-09-07 and includes revisions through
2026-09-13. Counts, examples of emitted code and timings below describe those stages, including
representations later replaced. Numbers are from 2026-09-07 unless a later date is attached.
This is why the construct was chosen, not a current implementation inventory or test verdict.

#### The pre-migration problem: enum identity dies at the first `|`

Measured via the return path; the `const`-initializer path was fail-open and reported nothing,
validated with a known-red control first:

| Expression | Inferred type at that stage |
| :--- | :--- |
| `K.A` | `K` |
| `K.A \| K.B` | `int32` |
| assign `int32` into a `K` slot | **accepted** |
| assign `K` into an `int32` slot | **rejected** |

TypeScript's bitwise operators produce `number`, and numeric enum slots also accept numbers.
Both mechanisms therefore lost the enum identity before a combined flag value was read.
Before the flag families became sets, `node.flags & TypeFlag.HasAsgn` compiled silently across
unrelated enums. On 2026-09-12 the migrated checker rejected it as
`bitwise operator '&' on 'BitSet<A>' and 'B' mixes different enum sets`.

The recorded scale in this repo was **224** raw bit operations on `flags` fields, **154**
`hasFlag`/`setFlag` calls and **391** `.kind == X ||` chains that membership could replace.
The reference survey found **1131** in-place membership literals and **7** core set aliases.
`Symbol.symFlags` was an `int32` whose highest hand-assigned flag was `2^29`, leaving one bit.
This was the concrete pressure, not a speculative need for another collection.

#### Rejected alternative: C# `[Flags]`

C# keeps `F.A | F.B` in the enum type without introducing a second type, but requires the
values to be powers of two. `NodeKind.Call` was 5 and `NodeKind.New` was 6: `5 | 6 == 7`
was not a set of either. The model covered the three flag enums and none of the 391
ordinary-enum sites, so it did not solve the measured problem.

#### Decision and naming

Choose a separate value type `BitSet<E>` whose bit position is the member's **ordinal**, not
its numeric value. One representation can then cover both flag families and ordinary enums.
Only ordinal enums participate in inference: hand-assigned flag values already encode bits,
so applying ordinal-set inference to them would encode those bits twice. At the time, two
`checker/flow.ms` sites still built an `int32` mask from hand-numbered `FlowFlags`; that gate
prevented breaking them before the enum became ordinal `FlowFlag` on 2026-09-11.

The name follows established bit-set terminology. `Set<T>` already named the mutable hash
container. A value-type set deliberately had no `.add()`/`.delete()` mutators: `|`, `.incl()`
and `.excl()` produce another value. `.has()`, rather than `.contains()`, follows JS/TS and
the existing `Set<T>` API. Enum values changing from powers of two to ordinals also required
reviewing serialized enum formats; the representation of a set is a separate question.

The original measured acceptance checks included:

```text
BitSet<Flag> -> BitSet<Kind>   rejected: "got BitSet<Flag>, expected BitSet<Kind>"
BitSet<Flag> -> uint32         rejected (distinct is nominal)
Flag.Used | Kind.Call          rejected (since dbb74612, re-measured 2026-09-11):
                               "bitwise operator '|' on 'Flag' and 'Kind' mixes
                               different enum sets"
Flag.Used | Flag.Cursor        == 10   (bits 1 and 3, not the ordinals 1|3 == 3)
compiler suite                 3652 / 3652
```

Those direct-cast and distinct-alias observations describe an early stage, not today's
conversion contract. A 2026-09-12 re-audit used 26 probes on C and JS. It recorded closures of
integer fallthroughs: a member on either side of `|`, `&`, `^` retained the set; set/member
equality, different-enum equality and ordering were refused; non-ordinal element types were
refused instead of reaching an unsafe shift. These are historical check results, not a claim
that the present suite or every conversion has just been rerun.

#### TypeScript compatibility cost

| Choice | Recorded effect |
| :--- | :--- |
| Syntax | No new grammar: `A \| B` already existed; the rest uses methods |
| `.has()`, `BitSet<E>` | Additional API names |
| Ordinal values | Back toward the TS default `A, B, C` → `0, 1, 2` |
| `E.A \| E.B` → `BitSet<E>` | Stricter than TS's numeric result; a combined value is not a single enum member |
| `(flags & Flag.X) != 0` | Must become `.has()`; `&` produces a set, not an integer |

The final row was the concrete migration cost: 224 sites used that idiom. Keeping its numeric
comparison would discard the enum-set identity that motivated the change.

#### Width and the recorded JS trade-off

The 2026-09-12 width measurements used `src/test/c/bitSetWidth.ms` for C field types and corpus
`761-bitSetNarrow.ms` for the 1- and 2-byte bands on C and JS:

| Members | Representation | Recorded C field | Recorded membership emission |
| :--- | :--- | :--- | :--- |
| ≤ 8 | `uint8` | `uint8_t a;` | `(s & (1 << m)) != 0` |
| ≤ 16 | `uint16` | `uint16_t b;` | `(s & (1 << m)) != 0` |
| ≤ 32 | `uint32` | `uint32_t c;` | `(s & (1U << m)) != 0` |
| ≤ 64 | `uint64` | `uint64_t d;` | `(s & (1ULL << m)) != 0` |
| ≤ 65536 | `SizedArray<uint8, ⌈n/8⌉>` | `uint8_t data[13];` for 100 members | `(s[m >> 3] & (1 << (m & 7))) != 0` |
| Above | Refused | — | — |

Before that narrowing the floor was a 32-bit word and the array band used 32-bit words.
The 33–64 band stayed one 64-bit word for a measured reason: on JS a two-word array took
**0.253 s versus 0.209 s** for the BigInt path over **2M operations**, about **20% slower**.
The recorded explanation was the element-wise work of the array, whereas `int64` used BigInt.
The old note did not name the host, compiler revision, repetitions or full flags; the result
supports that dated choice, not a portable or current performance claim.

Below 33 members the JS representation stayed a Number. The compiler's recorded member counts
were `NodeKind` 30, `TypeKind` 21, `SymbolKind` 14, `NodeFlag` 18, `TypeFlag` 14 and `SymbolFlag`
30. `Node.flags`, `Type.typeFlags` and `FlowNode.flags` became 2-byte fields on 2026-09-12;
`Symbol.symFlags` remained 4 bytes. Corpus `760-bitSetArray.ms` exercised 100 members and
`759-bitSetWide.ms` 40 members with C/JS parity. These counts are not a current source inventory.

#### Rejected syntax (decision, 2026-09-12)

The surveyed set surface had literals `{A, B}`, ranges `{A..D}`, context-typed `{}`, `in` /
`notin`, arithmetic-looking algebra, subset operators and a cardinality function. The decision
was to carry the operations without that additional grammar:

- The dominant use was already expressible as `match` alternatives for dispatch or
  `(K.A | K.B).has(x)` for a condition. The survey's 1131 literal uses mostly tested membership.
- The audience's familiar TS/C# forms were comparisons or `switch`; adding a set literal would
  introduce syntax to teach even where a qualified member list was grammatically available.
- A range `{A..D}` binds meaning to declaration order: inserting a member in the middle changes
  every spanning range without changing its source.
- ES2025's method family already supplied names for union, intersection, difference, subset,
  superset, disjointness and cardinality. Methods supplied the missing algebra without giving
  existing operators a second meaning. `|`, `&` and `^` remained the familiar shorthand.

A complement was refused because it would set bits above the last enum member and invalidate
emptiness/equality. Difference supplies the needed operation without exposing that invalid
universe. This is the rejection's rationale, not an invitation to restore integer-mask idioms.

#### Recorded algebra and hashing checks (2026-09-13)

Corpus `767-bitSetAlgebra` recorded identical C and JS results across three storage bands:
`3,1,1,2,true,true,true,false` for both 4- and 40-member enums, and
`6,1,5,5,true,true,true,false` for 100 members. The observations covered four set-returning
methods and three predicates, not every language feature.

A hash-map-key probe had compiled while every lookup silently missed. An argument-less
`hash()` let the `unknown` extension receiver catch-all win and hash the variable's address;
two equal value sets therefore hashed differently. Applying the value-type exclusion already
used for an `unknown` parameter to the extension receiver made equal sets hash equally on all
three bands and allowed `HashMap<BitSet<E>, string>` storage/readback. The dated record names
`unknownRefusal` and KNOWN-ISSUES L21c. This was a receiver-resolution fault, not a reason to
special-case map lookups. Hashing in that record was C-only; the JS backend used its native Map
and exposed no set `hash()`.

#### Cross-language survey

This was a design survey, **not measured in this repo**:

| Language | Declaration | Combine | Membership | Who assigns bits |
| :--- | :--- | :--- | :--- | :--- |
| TS/JS | `enum F { A = 1, B = 2 }` | `F.A \| F.B` | `(f & F.A) != 0` | author |
| C# | `[Flags] enum F { A = 1 }` | `F.A \| F.B` | `f.HasFlag(F.A)` | author |
| Python | `class F(Flag): A = auto()` | `F.A \| F.B` | `F.A in f` | `auto()` |
| Rust | `bitflags! { ... }` | `F::A \| F::B` | `f.contains(F::A)` | author |
| Swift | `struct F: OptionSet` | `[.a, .b]` | `f.contains(.a)` | author |
| Java | plain `enum` | `EnumSet.of(A, B)` | `s.contains(A)` | library |
| Zig | plain `enum` | `std.EnumSet(E)` | `s.contains(.a)` | library |

The common combinator was `|`; assigning bits in the library/compiler rather than in user enum
values was what let the ordinary-enum populations participate as well as hand-numbered flags.

#### Recorded lowering, serialization and evaluation experiments

On 2026-09-11, `--danger` emission for the original 4-member `Flag` had no `BitSet_*` calls:

```c
s = ((1U << Flag_Used) | (1U << Flag_Cursor));                 // Flag.Used | Flag.Cursor
g = ((s | (1U << Flag_Mutable)) & (~(1U << Flag_Used)));       // .incl(Mutable).excl(Used)
((g & (1U << Flag_Cursor)) != 0U)                              // .has(Cursor)
```

The separate 2026-09-10 range-check experiment explained why merely finding a helper in source
was not enough. Before the fix, a `has()` under `--danger` emitted
`((msCheckRangeU32((*self), 0, 4294967295LL) >> msCheckRangeU32(member, …)) & msCheckRangeU32(1U, …)) != 0U`:
three `uint32 → double → int64` round-trips and an `if (msErr) goto` after every call.
After removing the check into an unsigned destination it was
`((((*self) >> ((uint32_t)member)) & 1U) != 0U)`, a leaf the C compiler could inline. The `|`
path already emitted `(1U << a) | (1U << b)` directly and had not had that problem.

The serialization investigation found one representation-word column per set. The recorded
prelude-format bump was caused by separating a union-variant slot formerly packed into a flag,
not by changing the set columns. That historical explanation is not a present pack-format ABI.

The 2026-09-12 compile-time investigation compared candidate execution against runtime values,
not just successful parsing. Its recorded results were:

- User enum, 8-bit band: `E.A | E.C` → `5`; `has` / `incl` / `excl` / `&` / `isEmpty` →
  `5,true,false,6,4,true,false` in a macro, a `@comptime` block and at runtime.
- 16-bit band: `M11 | M1` → `2050`.
- 100-member array band: `true,true,false,true,false,true` on C and JS; `==` / `!=` / `&` /
  `|` / `^` comparisons with runtime gave `true,false,false,true,true,false,true,true,true`.
- Standard enum: `BitSet<NodeFlag> = NodeFlag.Sem | NodeFlag.Transf`, then `has(Sem)`, `has(LL)`,
  `has(ProtocolCall)`, `incl(ProtocolCall).has(ProtocolCall)` → `true,false,false,true`. An earlier
  failure report had used a member name that did not exist.
- 64-bit evaluation followed that day: `(M39 | M1).has(M7)` was `false` at compile time and runtime;
  `shl(1 as int64, 39)` was `549755813888` in both after integer registers became 64-bit and shifts
  narrowed to operand width (KNOWN-ISSUES L19).
