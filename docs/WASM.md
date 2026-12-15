# WASM — one program across JS and wasm

A `--target=js` build places every `@wasm` function, and the functions it calls, in a wasm half
built by Emscripten; the compiler generates both sides of the boundary. The same program built
for C or with `--wasm-placement=off` prints the same output, which is what the oracle checks.

```ms
@wasm
export function evaluate(value: int32, callback: (value: int32) => int32): int32 {
	return callback(value) + 1;
}
```

The caller still writes `evaluate(3, (v) => v * 2)`. Where things live:
`src/compiler/wasmBoundary/` (`manifest.ms` decides what crosses and refuses the rest,
`jsSide.ms`/`jsGlue.ms` emit the JS half, `wasmSide.ms` the wasm entry, `placement.ms`/
`placementBuild.ms` the cut and the child emcc build), `src/checker/sendable.ms`
(`checkWasmFunctions`, the compile-time refusals), `std/ffi` (`Handle`, `VecBox`, `view`,
`JsFunction`), and the
oracle `src/test/wasmmix/run.ms` with its programs.

## What crosses, and what the author gets

Each row is pinned by the wasmmix programs named in it; every program builds C, JS and mixed
unless its `@columns` says otherwise.

| Surface | Contract | Pins |
|---|---|---|
| Numbers, bool | typed scalars; `int64`/`uint64` as BigInt, exact | `scalars`, `wireMatrix` |
| Enums | an exported enum as itself, on the wire as its storage integer; the wasm side rebuilds it with the checked `as`, and a foreign JS caller's value outside it is a `RangeError` naming the enum; an unexported enum and an enum member type are refused | `enumCrossing`, `enumAsInt` |
| Strings | copied as WTF-8 both ways; lone surrogates, BOM, NUL survive | `strings`, `stringsLong`, `bomStrings`, `decodeWtf8`, `interned` |
| Structs, `Vec<T>` of scalars, `Vec<string>`, a `Vec` of exported structs, nullable | copied; nested fields by leaf; a `Vec` of strings or structs as columns, each a `Vec` of scalars | `copies`, `nullableCopies`, `nullableScalars`, `structResultNested`, `vecStrings`, `vecStructs` |
| A TS typed array result (`Float32Array`, `Int32Array`, … the nine classes), nullable | copied into a new array of the same class over a copy of its whole buffer, `byteOffset` and `length` kept; the call throws when the array is still held on the wasm side, when its `ArrayBuffer` is held by another view, or when its class extends the declared one. A typed array parameter takes a `Span<T>`, which a typed array passes to | `typedArrayResults`, `typedArrayMisuse` |
| `Span<T>` | lent for the call; a writable Span is copied back; two views of one array share one copy | `spans`, `spanOverlap`, `spanLendResize`, `scratchArena` |
| Callbacks | lent for the call; one the wasm side keeps (any use but a direct call of it, through helpers too) stays callable until the wasm side drops its last reference, which frees its JS slot; called while a `Span` copy is live it throws; it returns void, a number, a bool, an exported enum or a string, each but void also nullable, the string copied into wasm memory as the callback returns | `callback*`, `keptCallback*`, `closureEnvDestroy`, `callbackStringResult`, `callbackNullableResult` |
| A callback's `Span<T>` parameter | a typed array over wasm memory for the call, so a write lands in place, also one made before a throw, and two Spans of one Vec see each other's writes; a `Span<boolean>` is a copy written back after the call, two of them sharing one copy; a boundary call while it is open throws | `spanCallback`, `callbackSpanViews`, `spanOverlap`, `spanReentry`, `exportsHeap`, `typedSet` |
| `ref`, `out` and `sink` parameters | `ref`/`out` of a number, bool, exported enum, string or struct of those (nullable too): copied in from the caller's variable and written back after the call and when it throws; refused beside a callback, and at the call when two arguments reach one variable or one names an element a `Span` argument views; a kept callback called during the call throws. `sink` of a string, struct or `Vec`: the adopted copy is moved into the parameter. A `ref`/`out` `Vec`, `Span`, `Handle` or callback and a callback's own mode are refused naming the mode | `refOutScalars`, `refOutStructs`, `sinkCopies`, `refAliased`, `keptCallbackDuringRef`, `refForeign`, `refusedModes` |
| A JS function called by name | an `extern function` a `when` declares for JS only, reached by wasm-placed code, is called on the JS side through its `from` name or pattern; parameters and result as a callback's, an enum its module exports too; its throw is catchable in wasm; a `Promise<T>` result is awaited in wasm, a rejection being a catchable `Error` that, uncaught, reaches the JS caller as the same object; a declaration of the same name for the wasm half wins; a `Promise` of an exported enum, nullable too, is awaited as the enum (`jsCallEnum`, 2026-12-01 on rtx, js and mixed); called while a `Span`, `ref` or `out` copy is live it throws | `jsImportCall`, `jsCallGuards`, `refusedJsCall`, `jsAwait`, `jsCallEnum` |
| A JS object held by wasm | an `extern class` a `when` declares for JS only is a parameter or result of a JS function called by name, of an exported `@wasm` function (its `Promise` result too) and of a callback, nullable too; it crosses as the object itself, so JS gets back the object it passed (`===`); wasm-placed code holds a reference whose `==`, `Map` key and `includes` are the JS object's identity; the JS side keeps the object until wasm drops its last reference; wasm-placed code calls its declared methods, reads and writes its declared fields, builds one with `new C(args)` and calls its static methods, each through a generated JS import keyed by class and member (parameters and result as a JS function called by name has, a `Promise` result awaited); `extern class B extends A` lets a `B` go where an `A` is declared and use `A`'s members; `instanceof` and `as` between JS classes are tested in wasm and agree with JS, because the object is made as the most derived declared class JS reports, a failed `as` being the `invalid object conversion: A is not B` defect naming the declared classes, as the all-JS program prints it; a wasm class extending a JS class, a static field, an accessor of a JS class, a method used as a value, a cast or `instanceof` to or from a non-JS type, a `ref` or `out` of it and a struct field of it at the boundary are refused | `jsObjectHeld`, `jsObjectCrossing`, `jsObjectKeyed`, `jsObjectMembers`, `jsObjectExtends`, `jsObjectMemberAwait`, `jsObjectMemberGuards`, `refusedJsObject`, `refusedJsObjectMembers`, `refusedJsObjectUndeclared` |
| A closure handed to a JS function | a function-typed parameter of a JS function called by name, or of a method of a held JS class, takes a closure of the wasm side, lent for the call: the JS function calls it any number of times, recursively too, until it returns or throws; its parameters and result are a JS function's result and parameters (bool, integer, float, string, exported enum, JS object, each also nullable; void result); its environment is released when the call ends; a call after the JS function returned throws on the JS side without entering wasm; a throw inside it reaches the JS function, then the wasm caller, then the outer JS caller; outside `--danger` a wrong JS value handed to it throws naming the JS function, the closure and the argument; a nullable closure parameter, a mode, a function, `Span`, `Vec`, struct, `Handle` or `Promise` in its signature, a closure parameter of a JS function that returns a `Promise`, and a function stored in a JS field are refused by name | `closureLent`, `closureLentLate`, `closureLentDestroy`, `closureLentMember`, `closureLentObject`, `closureLentEnum`, `closureLentMix`, `closureLentWrong`, `closureLentLedger`, `refusedClosure`, `refusedClosureField` |
| A function a JS function keeps | a `JsFunction<F>` parameter (`std/ffi`) of a JS function called by name, or of a method, a constructor or a static of a held JS class, takes an owner that wasm-placed code makes with `JsFunction.from(f)`; JS gets one function per owner (`===` whenever the same owner is passed, to any JS function; two `from` of one closure are two) and calls it while wasm-placed code holds a reference to the owner, recursively too; after the last reference is dropped a call throws on the JS side without entering wasm, naming the JS function that first received the owner, in `--release` and `--danger` too; the closure's environment is released at the drop, and a drop inside its own running call takes effect when that call ends; an owner only its own closure references is dropped by the cycle collector; its parameters are a bool, an integer, a float, a string or an exported enum, each also nullable, or a JS object, its result void or a bool, an integer, a float, a string or an exported enum, each also nullable; a throw inside it reaches the JS caller, and a JS throw passes through it; outside `--danger` a wrong JS value handed to it throws naming the JS function, the closure and the argument; a JS function that returns a `Promise` takes one, and a lent closure may stand beside it; one alive at exit is not in the leak report; `.ms` code cannot call it, cast it or compare two of them, on every backend; the all-JS build has no ownership, so there a call after the drop runs; a nullable one, one as a JS function's result or read from a JS field, one written to a JS field, one inside a lent or kept closure's signature, an `async` closure inside and one as a parameter or result of an exported `@wasm` function are refused by name | `jsFunctionKept`, `jsFunctionKeptDrop`, `jsFunctionKeptSelfDrop`, `jsFunctionKeptIdentity`, `jsFunctionKeptCollector`, `jsFunctionKeptReuse`, `jsFunctionKeptReuseMany`, `jsFunctionKeptKinds`, `jsFunctionKeptEnum`, `jsFunctionKeptEnumTwo`, `jsFunctionKeptEnumMixed`, `jsFunctionKeptEnumWrong`, `jsFunctionKeptWrong`, `jsFunctionKeptThrow`, `jsFunctionKeptSites`, `jsFunctionKeptInference`, `jsFunctionKeptRecursion`, `jsFunctionKeptLeak`, `jsFunctionKeptUnpassed`, `refusedJsFunction`, `refusedJsFunctionChecker` |
| Errors | an error crosses as itself: an exported `Error` subclass of a placed module thrown in wasm reaches the JS catcher as an instance of the JS half's own class (built without running its constructor) with `message`, `name` and its public fields (bool, integer, float, string, struct and nested `Error` fields, each also nullable); a JS error reaches wasm the same way, and one wasm rethrows as caught is the JS original, by identity, its fields written back; any other error crosses as `Error` with `name` and `message`; an exported `Error` subclass with a field of another class type, an enum field, a private field or a hook is refused where it is declared; a trap ends the instance and every later call says so | `error*`, `refusedErrorClass`, `callbackThrow*`, `spanThrow`, `handleTrap` |
| Owner `Handle<T>` of an exported class | wasm owns it, JS holds a counted reference: `release`, `retain`, `[Symbol.dispose]`; a release while a call lends it waits for that call. The JS side reaches the object as `h.value().member`: a method call and a getter or setter run in wasm on the handle, a read or write of a number, boolean or enum field is done by the JS side in wasm memory, and any other field goes through a call; `h.value()` used any other way, and a write or method call through a copied struct or `Vec` field, are refused. `Handle.retain(new C(…))` written on the JS side builds the object in wasm; any other `Handle.retain`, `Handle.borrow` or `Handle.at` of the class there is refused, so a `Handle<C>` on the JS side always holds a wasm object. A JS caller outside the program that holds a handle reaches the object as `h.ptr.object()`, which carries every public member of the class and of its bases with a boundary form (a member the class overrides is the class's): methods, fields, and getters and setters as accessors under their own name (`o.twice`, `o.twice = 4`), the JS half's own calls or not; a member with a callback parameter and one with no boundary form are absent, so a read is `undefined` and a write throws, as on a plain class instance. Outside `--danger` its arguments are checked as an exported function's are (`TypeError`/`RangeError` naming `Class.member` and the parameter, the instance surviving), and a `Handle` argument must be a handle of the declared class (`got Handle<Gauge>`) | `handleForeign`, `handleBasic`, `handleRetain`, `handleMisuse`, `handleDestroy`, `handleMembers`, `handleMemberRelease`, `handleFieldKinds`, `handleFieldMisuse`, `handleConstruct`, `refusedHandleRead`, `refusedHandleCopyWrite`, `refusedHandleMake` |
| `Handle<VecBox<T>>.view(f)`, `.set(i, x)` | `f` takes a `Readonly<Span<T>>` over wasm memory, no copy, only inside `f`; `set` stores one element in place (an index outside the length throws `RangeError`); a boundary call, `set` included, while a view is open throws (it could grow memory) | `handleView*`, `refusedKeptView*` |
| Classes, unions, arrays, functions, module state shared by both halves | refused with a named reason at the declaration | `refused*` |

The enum row was measured 2026-11-09 on m1m with a candidate of `wt/js-wasm-one-program` (base
64cc68a8a1f): `wasmmix: 11/11 pass`, `enumCrossing` among them on C, JS, mixed, the foreign caller
and Chrome (a `uint8`, a `uint16` and a negative `int32` enum; a nullable struct field; a callback
result). Not measured: a `Vec` or `Span` of an enum, an `extern enum`, `--danger`.

The kept callback row was measured 2026-11-09 on m1m with a candidate of `wt/js-wasm-one-program`
(base 06957a98188): `wasmmix: 16/16 pass` on C, JS and mixed, `keptCallback*` red on the installed
compiler cc97a2f5818 (refused). 70000 kept callbacks replaced one by one stay within the 65536-slot
table, directly and through an owning object; a handler that drops itself mid-call returns cleanly.
The release rides on a closure environment's destroy, pinned by `closureEnvDestroy` (columns c and
mixed): clearing or replacing a stored closure runs the `onDestroy` of a struct and of a class it
captured at that moment on the wasm half; JS runs no hooks. The bench on the same base: `accept.mjs`
exit 0, `callback 1k` 6.797 us against the baseline's 6.7-6.82, because a lent callback's glue is
emitted unchanged. Not measured: a kept callback in `--danger`, one held only by a JS-to-wasm cycle
(reported as a leak).

The `ref`/`out`/`sink` row was measured 2026-11-09 on m1m with a candidate of `wt/js-wasm-one-program`
(base 9904cc564d4, tip 044a13c5cc0): `WASMMIX_BROWSER=1 check.sh` passed 91 of the 91 programs in the
tree on C, JS, mixed, the tree build and Chrome (its other 3 FAILs are deleted programs m1m still holds),
units 187/187; the seven new programs are red on the installed compiler cc97a2f5818 (`wasmmix: 0/7
pass`, refused as having no boundary form). A write before a `throw` reaches the caller on every
column (`caught boom after the writes: 5 2 text written`), an `out` parameter whose callee throws
before writing leaves the caller's value (`caught boom before the write: 3`), and the adopted copy of
a `sink` string is moved into the parameter with no incref in the wasm entry's C. Not measured:
`--release`/`--danger`, a `ref` of a generic struct, a Node host other than m1m's.

The member row was measured 2026-11-10 on m1m with a candidate of `wt/js-wasm-one-program` (base
dcdd70aad13): `WASMMIX_BROWSER=1 check.sh` passed all 95 programs of the tree on C, JS, mixed, the
tree build and Chrome (its other 3 FAILs are deleted programs m1m still holds), units 190/190; the
three member programs are red on the installed compiler 60ecbc206ed (`wasmmix: 0/3 pass`, refused as
reading a wasm-owned handle). `handleMembers` runs a method, a getter and setter, field reads and
writes (`=`, `+=`, `++`, a struct field), a callback parameter, and a method named `release`, which
stays the class's method and not the handle's. Not measured: an overloaded method, a member of a class two placed
modules export, `--release`/`--danger`. A foreign caller's members (`handleForeign`, 2026-12-01 on
rtx, a candidate of `wt/js-wasm-one-program`: red on the installed compiler `ebd3d53b875`, whose
first bad argument ended the instance, green on the candidate beside 25 handle, enum, callback and
JS-object programs; Chrome not run) cost the wasm half 74 to 1172 bytes on the handle programs,
about 230 per member the JS half never called; inherited members follow the base chain, and an
overload set split across a class and its base was not exercised.

The constructor and the direct member calls were measured 2026-11-10 on m1m with a candidate of
`wt/js-wasm-one-program` (base f0d98fca7d4): `WASMMIX_BROWSER=1 check.sh` passed all 97 programs
of the tree on C, JS, mixed, the tree build and Chrome (its other 3 FAILs are deleted programs m1m
still holds), units 192/192; `handleConstruct` and `refusedHandleMake` are red on the installed
compiler 60ecbc206ed. `handleConstruct` builds a `Counter` with a default argument and with both,
passes it to a `@wasm` function that reads it, and keeps a plain `new Counter(…)` on the JS side,
which stays a JS object and prints the same. Not measured: an overloaded constructor, a generic
class, a constructor with a callback parameter.

The one-flag entry, the borrowed receiver, the struct result slots and the direct field access were
measured 2026-11-12 on m1m with a candidate of `wt/js-wasm-one-program` (compiler sources as landed on
main `f380b4503b95` plus the field access): `WASMMIX_BROWSER=1 check.sh` passed 100 of the 100
tracked programs on C, JS, mixed, the tree build and Chrome, units 80, 32, 44, 7, 7, 9, 4 and 11.
`handleFieldKinds` reads and writes an `int8` to `uint64`, a `float32`, a `float64`, a `boolean` and
two enums of a wasm-owned object, also after a 3000000-element `Vec<float64>` grew wasm memory;
`handleFieldMisuse` reads and writes a field after the last release and gets `use of Handle<Counter>
created at … after release`; `handleMemberRelease` releases the handle from a callback during a
method of it and the object is destroyed when that method returns; `structResultNested` takes a
struct result inside the callback of another call that returns one. Not measured: an inherited
field, a field of a generic class, `--release`/`--danger` for these four programs.

The JS function row was measured 2026-11-19 on m1m (Node 24.1.0, emcc from `~/projects/emsdk`)
with a candidate of `wt/js-wasm-one-program` on main `9be3a5a01ed`: `wasmmix: 3/3 pass` for
`jsImportCall`, `jsCallGuards` and `refusedJsCall` on JS, mixed and the tree build, and `0/3` on
the installed compiler 4e6276765a2, whose wasm half stops at `Undefined variable 'jsNotesLength'`.
`jsImportCall` calls a plain name (`Number.isInteger`), patterns with numbers, an `int64`, a
string with non-ASCII text, a nullable string, a `Readonly<Span<float64>>` and a void result, one
function exported by another module, one through a helper, one beside a callback parameter, and one
whose `when` gives the wasm half its own declaration; a `RangeError` thrown by the JS function is
caught in wasm (`caught [bad label]`) and, uncaught, reaches the JS caller (`threw bad é✓`).
A `.jms` module (2026-11-22, wasmmix `jmsCall`, node and Chrome, m1m): an extern of a `.jms` with no
sibling runs on the JS side, one whose `.ms` sibling declares the name runs the sibling in wasm,
and a JS throw inside it is caught in wasm. The wasm half has no module for a `.jms` with no
sibling, so the plan creates an empty `<stem>.ms` (`@create` line, `jsCalls.ms` `wasmPlaceOf`,
the sibling order taken from the resolver's wasm config) and the extern's binding is appended
there. Not measured: `--release`/`--danger`, a writable `Span`, a pattern naming something the module `@import`s (in the tree build the pattern is emitted
into `_wasm/placed.bound.mjs`, not into the declaring module), the cost of a call.

An enum to and from a JS function was measured 2026-11-21 on m1m (emcc from `~/projects/emsdk`,
`WASMMIX_BROWSER=1`) with a candidate of `wt/js-wasm-one-program` on main `91cdab5d468`:
`wasmmix: 8/8 pass`, `jsCallEnum` among them on JS, mixed, the tree build and Chrome (a `uint8`
enum as a parameter and a result, a negative and a 300 member, a nullable enum both ways), and
`0/1` on the installed compiler 26f8f1c3374 (`it takes or returns 'Color': an enum does not cross
to a JS function called from wasm`). The wasm half imports each crossing enum into the generated
`msbJsCalls.ms` from the module that declares the JS function (`wasmSide.ms` `jsCallsLines`), so
the enum must be exported there, as for a callback. Not measured: an awaited `Promise` of an enum,
because an `await` of one does not compile on C (compiler card
`2026-11-21-await-of-a-promise-of-an-enum-does-not-compile-on-c`); a JS result outside the enum,
which the checked `as` in the wasm half stops (`value 7 not in range 0 .. 2`, measured for a plain
cast on C and JS) where the all-JS program carries the number on; an enum declared for JS only.

The string result of a callback and of a JS function was measured 2026-11-19 on m1m (Node 24.1.0)
with a candidate of `wt/js-wasm-one-program` on main `8912c128b37`: `check.sh` passed the 113
tracked programs on C, JS, mixed and the tree build, units 85, 34, 48, 10, 8, 3, 10, 4 and 11
(without Chrome). `callbackStringResult`, `jsImportCall`, `jsCallGuards`, `refusedJsCall` and
`callback` are red on the installed compiler `eb182f146fe` (`wasmmix: 0/5 pass`), the first four
refused at the declaration. `callbackStringResult` returns an empty string, ASCII of 2 and 100
characters, non-ASCII of 2, 40 and 5000 characters and a lone surrogate beside a NUL (the encoder
is the one a string argument uses, `jsGlue.ms` `__msbEncOwned`); a 33554432-character result from a callback that
holds a `Span` view, which grows wasm memory after the view closed; a throw caught in wasm; and a
kept callback. A JS function declared `string` that returns a number throws `jsLabel: result
expected string, found number` in a dev build. Not measured: Chrome, `--release`/`--danger`, the
cost of a call, a JS function that returns a non-string where the result check is off.

The nullable result of a callback and of a JS function was measured 2026-11-19 on m1m (Node
24.1.0) with a candidate of `wt/js-wasm-one-program` on main `ff1c7fbbf0a`: `check.sh` units 86,
34, 49, 10, 8, 3, 10, 4 and 11, and 112 of the 113 tracked programs on C, JS, mixed and the tree
build; the 113th, `jsImportCall`, passed in a second run of the four programs of the slice, after
its pattern returned `null` instead of `undefined` (the bullet on the presence cell says why).
`callbackNullableResult`, `jsImportCall`, `jsCallGuards` and `refusedJsCall` are red on the
installed compiler `eb182f146fe` (`wasmmix: 0/4 pass`). `callbackNullableResult` returns a present
and an absent `int32`, `boolean`, `float64`, `int64`, `string` (an empty one too) and exported
enum, alternating so that a present value follows an absent one and the reverse; an absent
string from a callback that holds a `Span` view; and an absent result right after a call that
threw. A JS function declared `int32 | null` that returns a string throws `jsMaybe: result
expected int32, found string` in a dev build, and one that returns `undefined` gives null (mixed
column only). Not measured: Chrome, `--release`/`--danger`, the cost of a call, a nullable result
of a kept callback, a nullable `uint64`.

A JS promise awaited in wasm was measured 2026-11-19 on m1m with a candidate of
`wt/js-wasm-one-program` on main `1e63eb96762`: `check.sh` units 87, 34, 49, 10, 8, 3, 10, 4 and
11, all 114 tracked programs on C, JS, mixed and the tree build, and the 840 tests of
`src/checker/sendable.ms`. `jsAwait` is refused by the installed compiler `eb182f146fe`
(`wasmmix: 0/1 pass`). In its js and mixed columns it awaits an `int32` twice in a row, a
`string` resolved from a timer, a void, a present and an absent `string | null` and `int64 |
null` (9007199254740993 exact), a plain value from a function declared `Promise<int32>`, a
rejection caught in wasm (`caught [bad x]`), one left uncaught, which the JS caller receives as
the object the JS promise was rejected with (`rejected bad y true`), a throw before the promise
exists (`threw at the call [sync z]`, the `try` telling the call from the `await`), and two
promises under `Promise.all`. Not measured: Chrome, `--release`/`--danger`, the cost of an await,
a JS promise that never settles (its resolver pair stays in the maps), a rejection with a value
that is not an `Error`, a trap inside a settlement (it would throw from a promise reaction),
`Promise<enum>`, and the order of a settlement against other JS promise reactions.

A JS object held by wasm was measured 2026-11-19 on m1m with a candidate of
`wt/js-wasm-one-program` on main `51f3aeffa02`: `check.sh` units 88, 34, 49, 10, 8, 3, 10, 4 and
11 and all 116 tracked programs on C, JS, mixed and the tree build. The installed compiler
`eb182f146fe` refuses `jsObjectHeld` (`parameter 1 of this JS function … has type 'Bag'`). In its
js and mixed columns the program holds an object across three JS calls, in a module variable
across wasm calls, and three in an array; takes a present and an absent `Bag | null` and passes
both back; gets one JS object from two calls and has JS compare them (`true false 2`); catches a
JS throw and uses the object after it; makes and drops 70000 objects one by one, which stays
inside the 65536-slot table only because each slot is freed; compares in wasm (`a == b`, `a !=
other`, a `Map<Bag, int32>` key, `includes`, `indexOf`: `true true 7 false true 1`); takes an
exported `extern class` of another module; and awaits a `Promise<Bag>` and a `Promise<Bag | null>`
whose value is an object wasm already holds (`z 1 true false`). `refusedJsObject` pins the four
refusals of a member, a cast and `instanceof` (the last also as a use of the JS-only class).
Not measured: Chrome, `--release`/`--danger`, the cost of a crossing with the two `Map` lookups, a
JS function declared `Bag` that returns `null` (a dev build throws `result expected Bag, found
null` by `__msbObj`, unit only), `new` of the class in wasm-placed code, an object held at exit,
a JS value that is not an object under an `extern class` type.

The same object through exported `@wasm` functions and callbacks was measured 2026-11-20 on m1m
with a candidate of `wt/js-wasm-one-program` on main `f4731dcbe68`: wasmmix `jsObjectCrossing`,
`jsObjectKeyed`, `jsObjectHeld` and `refusedJsObject` pass in their js and mixed columns, and the
boundary units pass. The installed compiler `042e4d5e23e` refuses `jsObjectKeyed` (`parameter 'a'
has type 'Key', and a class instance … crosses as Handle<Key>`). `jsObjectCrossing` passes an
object in and gets the same one back (`true 1 a`), makes one in wasm and returns it, passes a
present and an absent `Bag | null`, keeps one in a module variable between calls and returns it,
throws from wasm with the object still usable after, hands three objects to a callback and
takes one from a callback's result, relays a nullable through a callback (`true true`), stores a
callback that takes one and calls it later, keeps one in a field of a `Handle<Shelf>` object, awaits
a `Promise<Bag>` and a `Promise<Bag | null>` of `async` `@wasm` functions, and passes and gets 70000
objects one call each (`140000`), which stays inside the 65536-slot table only because each slot is
freed. `jsObjectKeyed` keys a module `Map<Key, int32>` in wasm by objects JS passes, one call each
(`3 2 -1`, then `true false -1 2` after a delete), and compares a passed object with a passed
nullable. Not measured: Chrome, `--release`/`--danger`, the dev leak report.

How it is built: `jsCalls.ms` `planJsCalls` takes the `when`-picked declarations the wasm reach
walk meets (`initOnce.ms` `planInitThunks`), drops each name the module declares when parsed with
the wasm half's defines (`placementBuild.ms` `wasmHalfDefines`), and gives each remaining extern
function a callback slot the prelude fills before `MsMain`, so the slot id is its index. The wasm
half gets a generated module `msbJsCalls.ms` in the stage directory, holding the failure state
and one function per slot, and the declaring module gets an import of that function under the
extern's name (`@append` lines of the `--wasm-half` plan). Costs to know: a JS call turns off the
no-JS fast path (`jsSide.ms` `runsNoJs`) and turns on the Span and `ref` guard only for the `@wasm`
functions whose effect walk reaches it (2026-11-22, `checker/effects.ms` `Effect.RunsJs`, the
walk the other effects use: call chain, function values, dynamic dispatch, `await`, lifecycle
hooks, held JS objects); a member or initializer wrapper counts as reaching it, and a kept
callback anywhere still turns them on for every wrapper. Pins: the `jsCalls.ms` reach tests,
`jsSideTest`, wasmmix `noJsMixed`.

The closure row was measured 2026-12-02 on rtx (Linux) with a candidate of tree
`5494794a754b` (the closure commits on main `8092499cec7`): the nine unit modules 295/295 and
`wasmmix: 26/26 pass` for the eleven closure programs, `closureEnvDestroy` and fourteen
neighbours (`jsImportCall`, `jsCallGuards`, `refusedJsCall`, `jsAwait`, `jsCallEnum`, `callback`,
`callbackThrow`, `keptCallback`, `jsObjectHeld`, `jsObjectCrossing`, `jsObjectMembers`,
`jsObjectMemberGuards`, `refusedJsObject`, `handleForeign`). The compiler without the feature
(`1ba31510767`, rtx, same day) refuses the six programs of the first step (`0/6`). A control built
in the same job from the same tree, with the object and enum step reverted and `msbUnlend_` left
empty, reads `1/7`: `closureLentObject`, `closureLentEnum`, `closureLentWrong` and `closureLentMix`
are refused by name, `closureLentLedger` prints `ledger imbalance for Cell: LEDGER Cell alloc=3
destroy=0`, `closureLentDestroy` prints `lent call returned` before `owner 4 released`, and
`closureLent`, which needs neither, passes. `closureLent` lends closures with `int32`, `int64`,
`boolean`, `string`, `float64`, `uint8` and nullable parameters and results, calls one 0, 1 and
many times and recursively (`120`), lends two in one call, calls a JS function and a wasm function
from inside one, and throws from one caught in JS (`js caught boom 1`), caught in the wasm caller
(`wasm caught deep é✓`) and uncaught to the outer JS caller; `closureLentObject` gets the same
wasm object for the same JS object (`true`), returns the object it was handed (`===`), and keeps
one in a module variable after the call. Build modes, same job: `--release` prints what the dev
build prints for `closureLentObject`, `closureLentEnum`, `closureLentMix` and `closureLentWrong`;
`--danger` does too except `closureLentWrong`, whose five calls print `ok`, because the argument
checks of a JS call are off there (`compile.ms` `jsCallsChecked`). Headless Chrome, m1m, same day,
the tree before its last test-only changes: `closureLent`, `closureLentMember`,
`closureLentObject`, `closureLentEnum`, `closureLentWrong` and `closureLentLedger` 6/6. Not
measured: a constructor or a static of a held JS class that takes a closure, the tree column in
`--release` and `--danger`, the cost of a call through a lent closure, Chrome for the other five
programs.

The kept function row was measured 2026-12-03 on rtx (Linux) with a candidate the job built from
`wt/js-wasm-one-program-lane-jshalf` (the log names no tree; after `d5921e6b871` the lane's
commits only add programs, up to tree `dbd0221f9212`): `check` clean on 649 modules, the nine unit
modules 337/337, `src/test/js/jsFunctionKept.ms` 2/2, `src/test/c/jsFunctionKept.ms` 16/16, and
`wasmmix: 70/74 pass` over the kept function programs and their callback, closure, handle and
JS-object neighbours, the row's programs among the 70 except the four enum programs and
`jsFunctionKeptReuseMany`, which was written after that job started and passed on m1m the same day
(`wasmmix: 1/1 pass`).
The four that failed are the enum programs: an enum in a kept function's type made the wasm half's
generated module import the enum from the author's module, an import cycle in which a generic
class with a generic destroy hook stopped the compiler (`Error: an Unowned<Node> edge was read
after its Node was destroyed`; main's bug, fixed with its own corpus pins
`genericHook…ImportCycle`). With that fix in the tree, rtx, the same day: `check` clean on 649
modules and `wasmmix: 35/35 pass` over every kept function, lent closure and enum program.
`jsFunctionKeptEnum` keeps `(c: Color, m: Color | null) => Color` (`0,1`), `jsFunctionKeptEnumTwo`
adds an enum with a negative member and one past a byte, and a nullable enum result (`0,1,300,null`),
`jsFunctionKeptEnumMixed` keeps one over an enum beside one over `int32` (`2,6`), and
`jsFunctionKeptEnumWrong` hands JS values outside the enum (`RangeError: jsKeepPaint: argument 1 of
closure 'f' expected Color, got 9`, `TypeError: jsKeepPaint: argument 1 of closure 'f' expected
Color, found string`).
`jsFunctionKeptDrop` drops an owner held by a module variable, by a field and by a block scope:
each time the captured object's `onDestroy` runs at the drop and the next call throws (`tally 1
got 5`, `called`, `tally 1 released`, `'jsRecord' used a function after wasm dropped its last
reference to it`). `jsFunctionKeptSelfDrop` clears the owner inside its own call
(`in call`, `after clear 4`, `tally 1 released`, `called`), and the call after it throws.
`jsFunctionKeptIdentity` hands one owner to two JS functions and two owners of one closure to one
(`a===b true, a===c true`, `x===y false`), and JS removes a listener by the function it was given
(`listening 1`, `heard5;`, `listening 0`). `jsFunctionKeptCollector` still calls a held owner after
three rounds of 400 two-object cycles (`tally 1 got 3`), and calls a self-referencing one once
(`tally 2 got 1, owner true`) before the next round releases it (`tally 2 released`) and its call
throws. `jsFunctionKeptReuse` drops an owner and makes another: the old function throws and the new
one runs (`tally 2 got 1`); `jsFunctionKeptReuseMany` makes 100 owners one after the other, each
replacing the last, and JS then finds `alive 1 dead 99` with the captured class's ledger balanced
(a throwaway count on m1m read 6 distinct addresses for the 100). `jsFunctionKeptKinds` keeps nine
functions over `int32`, `boolean`, `float64`, `string`, a JS object and a nullable `string`,
`int32`, `float64` and `boolean` (`undefined | false/true | 42 | 3 | <ab> | null/x! | null/14 |
null/true/false | undefined`),
`jsFunctionKeptWrong` hands wrong values (`RangeError: jsKeepMisuse: argument 2 of closure 'f'
expected int32, got 1.5`, `TypeError: jsKeepMisuse: argument 3 of closure 'f' expected Item, found
null`), `jsFunctionKeptThrow` throws from one (`js caught boom 1`), lets a JS throw pass through
one (`js caught outer`) and catches it inside one (`wasm caught outer`), and `jsFunctionKeptSites`
passes one to a constructor, a method, a static, beside a lent closure, and to a JS function that
returns a `Promise`. The corpus programs `jsFunctionOwnerReleases` (C, danger and the Raiser) and
`jsFunctionValuesOnEveryBackend` (those and JS) are identical across their columns. Build modes:
in the same job `--danger` prints for `jsFunctionKeptDrop` what the dev build prints, and `ok` for
the five calls of `jsFunctionKeptWrong`, the argument checks of a JS call being off there
(`compile.ms` `jsCallsChecked`); the harness passes no mode, so no program pins either. The
all-JS build, m1m, 2026-12-03, Node 24.1.0, emcc 5.0.5, a candidate of tree `dbd0221f9212`:
`jsFunctionKeptDrop` built with `--wasm-placement=off` prints `tally 1 got 5`, `called`, `tally 1
got 6`, `called`, and so on to `scope ended`, `tally 3 got 7`, `called`, with no release and no
throw, and `jsFunctionKeptCollector` calls the self-referencing owner again after the round
(`tally 2 got 2, owner true`); the mixed columns of both pass there (`wasmmix: 2/2 pass`). No
program pins the all-JS side of that difference, because `src/test/wasmmix/run.ms` `runProgram`
builds and judges the mixed and tree columns whatever `@columns` lists (it tests the list for `c`
and `js` only): a copy of `jsFunctionKeptDrop` with the all-JS lines failed on its mixed column
(`[mixed] differs from @stdout: line 3: expected "tally 1 got 6", got "tally 1 released"`). The
LANG.md example with a driver in a second module, on m1m with the same candidate: `total 2`,
`called`, `total 5`, `called`, then the throw naming `jsListen`, in the dev, `--release` and
`--danger` mixed builds, and `total 9`, `called` in place of the throw with
`--wasm-placement=off`. Not measured:
Chrome; the cost of a call
through a kept function and of `JsFunction.from`; Windows; an `int64`, another integer width and a
`float32`; a nullable bool parameter, a nullable float result, a nullable JS object and a JS
object result; a real build of the refusals `manifestTest.ms` alone pins (a `Promise` of one, a
`Span`, a mode or a `Handle` in its signature); the same programs on a compiler without the
feature; the whole `check.sh`.

Dev builds (default mode) add: argument type checks on the functions the entry re-exports, and
the site in handle messages (`use of Handle<Counter> created at core.ms:8 after release`); at exit
they print `msb leak: … never released` for every handle and kept callback still held, and `MSB_LEAKS=error` turns
that into exit code 1 (an exit code the program set is kept). Release and danger builds keep the
three handle checks and drop the site.

The wasmmix tier runs as dev, `--release` and `--danger` columns (`WASMMIX_MODE=release|danger`
adds the flag to every build and run of the candidate). Outside dev the runner leaves out what only
dev builds have: the handle site text (stripped from both sides), the `msb leak:` lines,
`MSB_LEAKS=` lines and the DRC ledger directives; ten programs run only in dev and release
(`// @modes: dev, release`) because `--danger` turns off the argument checks of foreign callers and
JS calls (devChecks, enumCrossing, refForeign, closureLentWrong, jsFunctionKeptWrong,
jsFunctionKeptEnumWrong, jsCallGuards, handleForeign) or the `Vec` bounds check their trap depends
on (handleTrap, callbackThrowPoison). Measured on rtx, 2026-12-09: 182/183 in each mode, the one red
`spanLendResize` (red on main, owned by `udrc-wview-refuse`); a copy of devChecks without `@modes`
goes red in danger. Before the columns, a classification of every release (10) and danger (28) red
found no program whose own output, exit status or error identity changed. `WASMMIX_MODES="dev release
danger"` runs the columns in one `check.sh`, one mode after another because `msc run --release` and
`--danger` of one program write the same `out/release/_run_<entry>_js` directory, and a red outside
dev reads `<program> [<mode>]`. A land gate's lane runs the dev pass; the release ladder
(`tools/gate.ms run --release`) asks the build graph for all three (`-DwasmmixModes=dev release danger`,
`laneOptions` in `tools/gate/lanes.ms`; a unit test, not yet a release ladder run). Measured on rtx,
2026-12-12, installed msc f1cab77310de: devChecks, scalars and spanLendResize in the three modes
9/9 (devChecks skipped in danger) in 40 s without the units. Not run yet: the whole tier in three
modes, expected about three dev passes (one is 13-22 min in a loaded gate).
Ceiling: dropping `MSB_LEAKS=` lines also drops one line that would hold in release (`exit 3`, a
program's own exit code kept).

The browser column runs the mixed bundle in headless Chrome (`WASMMIX_BROWSER=1`, `CHROME`),
headless Firefox (`WASMMIX_BROWSER=firefox`, `FIREFOX`; Firefox no longer speaks CDP, so the page
POSTs each line back to the runner's server) or Safari (`WASMMIX_BROWSER=safari`: a safaridriver
session opens the page, which POSTs as Firefox's does; it needs `sudo safaridriver --enable` once and
opens a visible window, so it runs on a Mac with a screen and is not a gate column). Measured
2026-12-09 on m1m over the whole tier: Firefox 182/183, Chrome 182/183 (a first Chrome pass lost one
program to a page-target wait, now a 30 s bound that names the wait). Safari 26.6.2, the person's
Mac, installed msc e3c1f01c8c6e, dev: the whole tier 179/183, of which two programs lost their page
to session creation (`fetch failed`, then `already paired with another WebDriver session`; now
retried within 30 s) and `timersInWasm` differed in the node columns under a load average of 60;
those three and 13 others rerun 15/16. The only red in every browser is main's `spanLendResize`, so no
browser-only difference. Not run in Safari: `--release`, `--danger`.

## Decisions and rejected paths

- **A function marker, not a module directive.** The 2026-10-04 survey proposed `@wasm();` at
  module scope; the person rejected marking a whole file (2026-10-30), so `@wasm` marks an
  exported function and its callees follow it through the child build's dead-code elimination.
  The old statement is refused with a pointer to the function marker. Module state reached from
  both halves is refused (`wasmmix/programs/refusedSharedState`), because each half would hold its own copy.
- **A module `const` holding a closure is a function to the module-state refusal** (2026-12-07).
  `let base = seed(); const add = (n: int32): int32 => base + n;` beside a `@wasm` function that
  alone calls `add` was refused on every backend as `the module variable 'base' is used by
  wasm-placed function 'f' and also by top-level code at 3:34`, while the same body written as a
  `function` built and printed `42`: the refusal (`sendable.ms`) took only function and method
  declarations as routines, so it counted the `const` itself as module state (a function type holds
  a reference) and the closure's body as top-level code. TypeScript gives the two forms one meaning
  (tsc 5.9.2 and node print the same for both, called and passed as a callback), and the reference
  has no counterpart of this refusal, because a Rust crate has one copy of its state, in wasm. The
  refusal now takes a module `const` whose initializer is an arrow or function expression as a
  routine (`closureConstDecl`, through `calleeRoutine`); the lend and handle checks that read
  `routineParts` are unchanged. Pins `wasmmix/programs/closureConstWasmOnly` (an arrow over a `let`
  and a function expression over a class instance, called and passed to `map` inside wasm: `42
  91`), `closureConstJsCall` and `closureConstExported` (the function's refusal texts) fail on the
  installed `b0f951fdd31` and pass on the candidate; `closureConstLet` (a `let` closure stays state)
  passes on both; trace `~/metascript/.wt/traces/js-wasm-one-program/closure-module-state.md`.
  Still conservative: when wasm-placed code reaches any module state, a JS-side read of other state
  in the same module is refused too, because state reached through a `let` closure or an object
  holding one cannot be told apart from it statically (narrowing the check to the state wasm names
  let `let add = (n) => base + n` over a `base` JS-side code also reads through). The message used
  to say wasm used that other state; it now says what the checker knows and how to split: `the
  module variable 'count' is used by 'bump' at 11:2, which runs on the JS side, beside wasm-placed
  function 'hit' that uses the module variable 'hits': the checker cannot tell whether wasm-placed
  code also reaches it …` / `keep module state only JS-side code uses in a module without @wasm
  functions` (pin `refusedSharedStateBeside`, red on `b0f951fdd31`; the split builds and prints `2
  3`, pin `moduleStateSplit`; rtx, 2026-12-07).
- **The module-state refusal follows every way wasm-placed code runs other code** (2026-12-08).
  It followed only plain calls and identifiers, so a `@wasm` function that constructed a class whose
  constructor or field initializer wrote a module variable, called a method an override writes it
  through, or used a user operator that writes it built mixed and printed `1 0` beside a JS-side
  reader, where C and all-JS printed `1 1` (122ca377090, rtx). The reach (`sendable.ms`
  `edgeUnits`) now takes a `new` as its constructor, its instance field initializers and its parent
  chain (`effects.ms` `constructionUnits`, `constructionParent`, the units the effect engine walks
  for a construction), a method call as the method and its overriders (`overridersOf`), and a user
  operator as its routine; texts name the path (`… through 'C.constructor' …`, `through '+'`,
  `through 'm'`). Generic code is followed through its declaration: `new G<int32>()` reaches the
  constructor and initializers of `G`, an instance of a generic function or method counts its
  declaration as reached, so JS-side code calling another instance of it is refused, and a generic
  body the checker has not checked yet (it checks one when it is instantiated) is read for module
  state by the name binder generic bodies already use (`genericBodyOutsideReads`). Before, on
  d87e5cdf672a, JS-side code calling `g<int32>()` that writes state a `@wasm` function also writes
  built, and a wasm-only method of a generic class was refused as running on the JS side. Hooks stay
  out, because they do not run on all-JS. Pins `wasmmix/programs/refusedSharedStateConstruct`,
  `…ConstructField`, `…Operator`, `…Override`, `…Cross`, `refusedSharedStateGenericJs` and
  `refusedSharedStateGenericNew` fail on the old compiler (0/5 on 122ca377090, 0/2 on
  d87e5cdf672a) and pass on the candidate; `genericStateWasmOnly` (state only wasm uses, through two
  instances of a generic function and a generic class's constructor and method) prints `127 575` on
  every column, red on d87e5cdf672a. A matrix of 18 probes on the candidate (default parameters, a
  parameter property, a getter, generic functions, methods and classes, each with and without a
  JS-side reader) refuses every shared form and builds every wasm-only one; rtx, 2026-12-08. Still
  refused as before: a static field whose initializer calls a function that writes module state,
  even when only wasm reads the field, because the initializer runs at module init on the JS side.
- **The module-state refusal follows a member to every instance JS-side code can hold** (2026-12-10).
  A member travels with its instance in TS, but the refusal read exposure from the member's own
  export flag, so a touching method, accessor, constructor, field initializer, static method or
  static field of an unexported class `A` built and printed `1 1 2` beside an exported `class B
  extends A {}` used by another module, where C and all-JS print `1 2 3` (rtx, a candidate of b25a1e49d00b); an instance of `A` built
  by JS-side code of the declaring module and handed out by an exported function, const or callback
  built too (the pins below, with this fix reverted). Wasm hands JS no instance except a
  `Handle` of an exported class, so a JS-side instance is built either by another module through an
  exported class or by this module's JS-side code; `sendable.ms` now checks both. A touching member
  is exposed when an exported class of the module (or an exported type alias naming one) has its
  class on the parent chain and does not override it (`exposingClass`): `'bump' uses module state
  that only wasm-placed code may use, and 'B', which inherits it from 'A', is exported, so JS-side
  code can build a 'B' and call it on the JS copy instead`. A JS-side `new` of a class whose chain
  holds a touching member not overridden below it is refused at the `new` (`findJsSideHit`,
  `genericBodyHit` for a generic body): `… and 'mk' at <line>:<column> builds a 'A' on the JS side, where a
  call of it would change the JS copy that wasm never sees`. Pins `wasmmix/programs/refusedSharedStateInherited`,
  `…InheritedConstruct`, `…InheritedStatic`, `…InheritedStaticField`, `…InheritedGeneric`,
  `refusedSharedStateEscape`, `…EscapeConst`, `…EscapeCallback`, `…EscapeGeneric` and `…EscapeAlias`
  fail 10/10 on main c72953ae0bbe with this fix reverted and pass 10/10 on the candidate; the control
  `inheritedStateWasmOnly` (an exported subclass overriding the touching method without state, an
  exported stateless class built JS-side, wasm using the state alone) prints `1 0 7 2` on both;
  `src/test/js/wasmPlacement.ms` 16/16 (rtx, 2026-12-10). Ceiling, read from the code and not pinned:
  a JS-side `new A()` that never escapes and never calls the touching member is refused too, because
  the check is at the `new`, not at a value flow; the person chose this conservative refusal on
  2026-12-09, a precise mode waits for an app that reports the friction.
- **A module's top-level code runs on the JS side only** (2026-11-13). The JS prelude calls the
  wasm half's `MsMain()`, which runs every alive module's `__Init000`, and the child build rooted
  every top-level statement, so a `console.log` at the top of a module with `@wasm` functions, or of
  a helper module it imports, printed twice. The child now gets `--wasm-half`: it drops each user
  module's top-level code (where, the 2026-12-04 and 2026-12-05 entries below say; the first form,
  `placement.ms` `withoutJsSideCode`, is gone) and the initializer of each module variable that no
  code it keeps names (the first form, `withoutUnreadInitializers`, gave way to the plan of the next
  entry, `initOnce.ms` `applyInitThunks`); the alive set
  then stops the build with an internal error if wasm-placed code reaches such a variable anyway,
  because a dropped initializer would read as zero. The checker already keeps top-level code from
  touching state that wasm-placed code uses (`refuseJsSideHit`), so dropping it changes no wasm
  result. Pin `wasmmix/programs/topLevelOnce`: on main's compiler mixed printed `helper ready`,
  `unread initialized`, `placed ready` twice; with the fix all four columns print each once, and
  the full `check.sh` reads `wasmmix: 103/103 pass` (m1m, 2026-11-13). An initializer that
  wasm-placed code reads still ran on both halves then; the next bullet closes that.
- **An initializer wasm-placed code reads runs once, in wasm, where its declaration stands**
  (2026-11-13). Calling a module's whole `__Init000` from its JS body would still run `helper base`
  before `helper a` when top-level statements and initializers interleave, so the unit is the
  declaration: a module variable, a static field or a destructuring whose initializer calls,
  constructs or reads a variable (`initOnce.ms` `runsCode`). The JS build reaches from the `@wasm`
  functions and the handle classes through names, `new` and the initializers it reaches
  (`planInitThunks`); each declaration reached gets a thunk `msbInit<n>`, an ordinary `@wasm`
  function the wasm half appends to the module's source (`--wasm-half=<plan>`), checks and wraps,
  with the initializer moved into its body after checking. The JS initializer becomes a call to the
  thunk's wrapper, so it runs at its place in the JS init order, which is the all-C order; it
  returns the value when JS-side code reads it too, through the result forms every `@wasm` function
  has (a getter per name for a destructuring). The wasm half drops every other initializer that
  runs code, and, since 2026-12-05, every one that holds a closure the plan does not keep (the
  entry "The wasm half takes its parent's project …"), and the alive-set check still stops the build if wasm-placed code reaches one. An
  initializer of literals stays in both halves. Pin `wasmmix/programs/initOnce` (interleaved
  prints, a static field, a destructuring, a block, `Math.random()`): red on the previous
  compiler (mixed printed `helper base` first), green on the candidate, and the full `check.sh`
  reads `wasmmix: 104/104 pass` (m1m, 2026-11-13); the probe of a random constant prints
  `same true`, where it printed `same false`. Not measured: the startup cost of one boundary call
  per moved initializer.
- **The entry module can hold `@wasm` functions** (2026-11-13). It was refused because its
  top-level code would run again in wasm; the wasm half now drops every user module's top-level
  code and moves the initializers wasm code reads into thunks (the two bullets above), the entry
  included, so the refusal had no reason left. Pin `wasmmix/programs/entryPlaced` (top-level
  prints around two `@wasm` functions in `main.ms`, one reading an initializer that prints):
  refused on the previous compiler in the mixed and tree columns, the same output as all-C in
  c, js, mixed and tree on the candidate (m1m, 2026-11-13). A lazily imported module stays refused.
- **The wasm half does not check the top-level code it drops** (2026-12-04). The drop ran after the
  child build's check, so a top-level statement naming a declaration that exists for JS only (an
  extern under `when (js)` that no wasm-placed code calls, which then got no glue import) stopped the
  build of a module holding `@wasm` functions: `error: the wasm half failed to build (exit 1, signal
  0):` `error: Undefined variable 'jsTick'`. The child now drops each user module's top-level code
  in the checker's loop over a module's statements, just before it would check one, keeping a call
  of a statement macro, which that check expands; after the loop it drops the top-level code the
  expansions and hoists added (`checkPass.ms` `checkProgramBody`, `callsMacro`; `sendable.ms`
  `dropsJsSideCode`, `isJsSideCode`). So those statements are checked once, by the JS build that
  runs them, and a declaration a macro call writes stays. Two earlier forms lost such declarations:
  dropping on the parsed program (79c3c970919), where a call of a declaration macro
  (`styleInterfaceBody(0);` in Neon, which writes `Style`) is still an ordinary call, failed pin
  `wasmmix/programs/declMacroPlaced` (`Undefined variable 'suffix'` on a candidate of main
  `d3a1809cb1a`); dropping after the early expansion of imported macros only (64386e141ff) still
  lost a macro of the same module, which the check expands later: pin `declMacroLocal` (a
  same-module `pair();` declaring two constants and an `@announce();` that writes a top-level
  print) failed mixed on the installed `c25d5163912` (`Undefined variable 'a'`). Pins
  `wasmmix/programs/topLevelJsOnly` (the entry and a helper module; a call, a block, a loop, a `try`
  and an `if` naming JS-only externs) and `topLevelJsOnlyKept` (the LANG.md kept function example
  with its driver in the same file): on a candidate of main `c7e6d1edc26` both fail in the mixed and
  tree columns (7 and 3 `Undefined variable` errors); with the fix both pass, the one-file example
  prints what its two-module form prints (`total 2`, `called`, `total 5`, `called`, the throw naming
  `jsListen`), and a module variable declared without an initializer and assigned by a top-level
  statement builds and prints the same on both (rtx, 2026-12-04, Node 24, emcc 5.0.5). On that
  candidate the boundary unit modules pass, `wasmmix` reads 163/165 with `typedArrayMisuse` and
  `typedArrayResults` red on main's candidate too (main `8799cc28b3f`, fixed by main `b087957c718`),
  and the compiler built by itself twice emits the same C (628 files, 0 differing). The next entry
  covers the declarations this drop does not reach. Not measured: Chrome; `--release` and `--danger`.
- **The wasm half binds every JS-only extern function of the modules it loads** (2026-12-04). After
  the drop above, a function only JS-side code calls, a module variable's initializer and an import,
  each naming an extern function that a `when (js)` or a `.jms` file declares, still stopped the
  child (`Undefined variable 'jsSeven'`, `Module './p4Api' has no export 'jsSeven'`), because the
  child checks every declaration it loads and the plan bound only the externs wasm-placed code
  reaches. Two ways were weighed. Dropping the JS-side declarations before the child's check, from
  the reach the parent computes, was rejected: neither reference splits one module's declarations
  between two targets by reach before checking (the core reference checks every non-generic routine
  body for its target, `semstmts.nim` `semProcAux`, and an identifier under a false `when` is
  undeclared, `semexprs.nim` `semWhen`, `lookups.nim` `errorUndeclaredIdentifier`, Nim 15dd34468),
  and a lifecycle hook or a method the reach missed would vanish without an error. wasm-bindgen
  declares an imported JS function on a target that cannot call it too, with a body that panics
  (`crates/macro-support/src/codegen.rs` `extern_fn`, 706a03dc), so code naming it compiles on both
  sides; the wasm half does the same through the glue a reached extern already gets: the parent
  binds, after the reached ones, every JS-only extern function of the placed modules and of every
  module they import, transitively (`compile.ms` `importClosure` in `placeWasmModules`,
  `jsCalls.ms` `planNamedJsCalls`), ordered by module path and position, and leaves unbound a name declared twice
  (overloads have no single boundary form), so the plan is the same on every build (three builds
  of a file with four such externs gave three different `app.js` on the installed `98e1d514443`,
  one on the candidate; before, one overload of a pair was bound and code calling the other
  stopped the child with `Argument type mismatch in 'f'`, then code naming either stopped it with
  `Undefined variable 'f'`, rtx, 2026-12-06; since 2026-12-07 each overload JS-side code names gets
  the throwing declaration described below, pin `jsOnlyStubOverload`); the child checks the
  JS-side code that names it, and its dead-code elimination drops that code. Pin
  `wasmmix/programs/jsOnlyNamedJsSide` (a function, a typed and an inferred initializer, an import
  from a `when (js)` module and one from a `.jms` file): on a candidate of main `b4d1e47312a` its
  mixed and tree columns fail (`Cannot resolve module './jsOnlyNamedJsSideDom'`), with the fix it
  prints the all-JS output; the three repros of the inbox card print `42` `7`, `14`, `14` and `14`.
  The wasm module does not grow (`jsFunctionKeptThrow`, whose `main.ms` calls `jsCatch`, a JS-only
  extern wasm never calls: `app.wasm` 34843 bytes before and after); the JS side carries the glue
  of each extern bound this way (its `app.js` 16612 to 16861 bytes). The boundary units pass,
  `wasmmix: 166/166 pass`, `js-wasm check: GREEN` (rtx, 2026-12-04, Node 24, emcc 5.0.5). Bound
  only when its values cross as copies. Since 2026-12-07 an extern that takes a closure, returns a
  `Promise`, passes a JS class or is overloaded, and that JS-side code of the loaded modules names,
  is declared in the wasm half by a function with its signature that throws `'<name>' is declared
  for JS only, and wasm-placed code cannot call it`, as the reference's `extern_fn` gives every
  import a panicking body off its target (`crates/macro-support/src/codegen.rs`, 706a03dc); each
  overload gets its own, and a JS-only class its signature names gets an empty `class` beside it
  (`jsCalls.ms` `planNamedJsCalls`, `jsOnlyDeclsNamedBy`). One no JS-side code names gets nothing,
  so those builds are unchanged: the mixed `app.js`, `app.wasm` and `app.wasm.mjs` of
  `jsFunctionKeptThrow`, `jsAwait`, `jsObjectHeld`, `jsOnlyNamedJsSide`, `jsObjectMembers` and
  `topLevelJsOnly` are byte-identical before and after. Pins `wasmmix/programs/jsOnlyStubClosure`
  and `jsOnlyStubObject` fail on the installed `b0f951fdd31` (`Undefined variable 'jsTimes'`,
  `'jsBag'`) and pass on the candidate with the all-JS output; `jsOnlyStubUnnamed` (an unnamed extern
  whose signature names a type the wasm half cannot see) fails when every extern is declared
  (`Unresolved type 'Options'`) and passes; `app.wasm` of `jsOnlyStubClosure` is 22554 bytes, the
  stubs dropped. Still undeclared: an extern whose signature names a JS-only alias, enum or
  interface, and a JS-only variable or function with a body. In Chrome (headless, m1m,
  2026-12-08, a candidate of main `4d1ed2143381`) the four `jsOnlyStub*` pins print the all-JS
  output too. Not measured: `--release` and `--danger`; enum, union and generic signatures in a stub.
- **The wasm half takes its parent's project, and leaves alone the state it does not initialize**
  (2026-12-05). A mixed build stopped when its `--output` sat inside a project with `build.ms`
  `globalImports` (UnderRealm's browser build, Neon's converters as the prelude): `internal: the
  wasm half left module variable 'BOUNDARY_KEY' … uninitialized because no code it keeps names it,
  yet wasm-placed code reaches it`. Three causes, each measured with a pin:
  - The child build runs in `<stem>.wasmbuild/` beside the output and found its `build.ms` from
    there (`utils/path.ms` `findProjectRoot`), so it took the project above the output, or none:
    the same program built one way inside a project and another outside it, and a `globalImports`
    prelude that wasm-placed code uses was missing from the child either way. The child now takes
    the project its parent passes as `-d:projectDir` (`options.ms` `projectRootOf`), as a manifest,
    not an output directory, decides a crate's build. Pin `wasmmix/programs/projectGlobalImports`
    (a `@wasm` function calling a prelude function): `Undefined variable 'scaled'` before.
  - A module variable whose initializer the child drops (it runs code and no wasm-placed code
    reads it, so the JS side runs it) stayed alive through its module's teardown block, which
    destroys every global with a destructor, and the check above stopped the build; an unread
    `int32` global that runs code built. The child now records the globals it leaves
    uninitialized (`sendable.ms` `noteWasmHalfUninitialized`) and does not tear them down
    (`analyzer/inject.ms` `tearDownGlobals`), since they hold zero there. Pin
    `droppedGlobalTeardown` (a class global and a `Map` global).
  - An initializer that holds a closure (`let mediaFollow = (…) => …` in Neon's `render/bind.ms`)
    does not run code, so it stayed in both halves and the child's alive set rooted it, reaching
    state whose initializer the child dropped. The parent's initializer reach, which already plans
    what wasm-placed code reads, now also reports the code-holding initializers wasm reaches
    (`initOnce.ms` `planInitThunks`, keep lines in the plan); the child keeps those and drops the
    other code-holding ones, as it drops the unread ones that run code. Pin
    `closureGlobalBothHalves` (a closure wasm reads and one only JS-side code reads, over a class
    global).
  On a candidate of `wt/js-wasm-one-program` (macro-drop fix, main `f628d216e2c`) the three pins
  fail mixed; on the candidate with these changes they pass, Neon's repro as of 2026-12-02 builds
  with its output inside and outside the project and prints `42`, the boundary units pass,
  `wasmmix: 170/170 pass`, `js-wasm check: GREEN`, and the compiler built by itself twice emits the
  same C (632 files, 0 differing) (rtx, 2026-12-05, Node 24, emcc 5.0.5). UnderRealm's own build,
  on the installed `98e1d514443`, measured by its session on 2026-12-06 in a scratch copy:
  `msc build --target=js src/web.ms --output=out/web/game.raw.js` with the output inside the project
  exits 0 with a fresh Rust `wasm32-unknown-emscripten` archive, and the browser tutorial runs
  through its first combat in a local browser (intro pages, two units summoned to their lanes, the
  next round revealed). Not measured: Chrome headless; `--release` and `--danger`; the rest of
  UnderRealm's tutorial, its online mode and its visuals.
  A review of these changes (2026-12-06) found three more, each fixed and pinned:
  - With no `build.ms` above the source nor the working directory, the parent passes no
    `-d:projectDir` and the child stopped: `internal: the wasm half was started without its
    parent's projectDir`. The child now takes its own source's directory, where no `build.ms`
    sits either, so both halves build without a project. Unit `options.ms` "the wasm half takes
    its parent's projectDir …"; the two-file repro in a scratch directory exits 1 on the installed
    `98e1d514443` and prints `42` on the candidate.
  - A top-level `when (js)` declaration numbers the module's initializers one higher in the JS
    build than in the child, which matched plan lines by number: `internal: the wasm half numbers
    '…initOnceWhenWasm.ms' initializer 1 as '', the JS build as 'twice'`. The child now finds a
    planned initializer by the names it initializes and names its thunk by the parent's number
    (`initOnce.ms` `thunkOfLine`). Pin `wasmmix/programs/initOnceWhen`; unit "the wasm half finds
    a planned initializer by its names …".
  - The parent walked the body of every closure the child keeps as JS-side code, so what it reads
    returned to JS as if JS-side code read it. It is now walked as JS only when JS-side code names
    the closure (`planInitThunks`): with nothing JS-side naming `add`, `base`'s thunk no longer
    returns its value (the `app.js` of that program loses the result, 11178 to 11155 bytes, and
    prints `42` either way). Unit "what a closure wasm keeps reads returns to JS only when …".
  On the candidate the units red without each change, `wasmmix` pins `declMacroLocal` and
  `initOnceWhen` fail mixed on the installed `98e1d514443` and pass, with 13 neighbouring pins
  passing on both (rtx, 2026-12-06). In Chrome (headless, m1m, 2026-12-08, a candidate of main
  `4d1ed2143381`) `declMacroLocal`, `initOnceWhen`, `jsOnlyClosureTop`, `closureConstWasmOnly`,
  `initOnce` and `jsOnlyNamedJsSide` print what Node prints: `wasmmix: 10/10 pass` with the four
  `jsOnlyStub*` pins, every column (c, js, mixed, tree, browser).
- **An error crosses the boundary as itself** (2026-12-09). The catch of every export sent only
  the message and the JS glue rethrew `new Error(m)`, picking the JS original back when a pending
  JS error had the same message: an exported `ParseError extends Error` with a `code` field thrown
  in wasm was caught JS-side as `false empty 0` where C and all-JS print `true empty 7`, and a fresh
  error with the text of a caught JS error came back as the JS original. wasm-bindgen throws the
  error value of its own type (`throw takeObject(err)`, a struct through `Class.__wrap`, built with
  `Object.create`, 706a03dc); on our copy model the manifest collects the exported `Error`
  subclasses of the placed modules with their fields (`manifest.ms` `errorClasses`, std `Error`
  known by its symbol), the wasm catch sends the most derived class's index and fields, and the
  glue builds the JS half's own class with `Object.create` and throws it; the JS→wasm direction is
  the mirror, and a rethrow of a caught JS error returns the original by slot, its fields written
  back. A sync export that throws an error wasm still holds throws a run-time error naming the
  case. Pins `wasmmix/programs/errorSubclassEscape`, `errorCauseEscape`, `errorFromJs`,
  `errorMessageCollision`, `refusedErrorClass`, `errorHeldEscape` and `callbackThrowPoison` (its
  foreign line now `false`: a fresh error is not the original) fail on the installed e3c1f01c8c6e
  (0/7) and pass on the candidate, whole tier 188/189 with only `spanLendResize` red (rtx,
  2026-12-09). Not reached: the held check on an async rejection (it crosses as an unchecked copy),
  an error class of a module wasm does not place (it crosses as `Error`), std `RangeError`,
  `SyntaxError` and `TypeError` keep their `name` but are not `instanceof` on the other side, and
  only the last caught JS error is kept for an identity rethrow.
- **The JS side runs the wasm half's event loop** (2026-11-18). A timer or a promise callback
  wasm-placed code schedules sits in the Emscripten dispatcher (`runtime/promise/dispatchEmcc.c`),
  which an emcc program drains itself by sleeping through JSPI; the wasm half is a library whose
  host is the JS prelude, so it linked JSPI and failed to load on Node 24 (`WebAssembly.Suspending
  is not a constructor`) as soon as a `@wasm` function called `setTimeout`. The half is now built
  with `MSOS_HOST_PUMPED` and without JSPI: the dispatcher calls the import `msb_wake` when its
  callback is queued (one `queueMicrotask` per queued job) or a timer becomes the earliest (a
  `setTimeout`), and the host calls the export `msb_pump`, which runs the oldest queued callback,
  or the due timers when the queue is empty, and returns when to come back; a pump with nothing
  to run does nothing, because `msWaitForReady` and `msRunOnce` can drain jobs whose microtasks
  are still pending. A job a job queues gets its own microtask behind the ones already queued, so
  wasm jobs and JS promise reactions share one FIFO as in ECMAScript. This diverges from
  wasm-bindgen's executor (one `queueMicrotask` per non-empty queue, one pass over the tasks
  present at the tick's start, `crates/js-sys/src/futures/queue.rs` `run_all`, 706a03dc), which
  batches tasks ready together and so runs a JS reaction started between two ready wasm tasks
  after both; TS order requires one job per reaction (the person's decision, 2026-12-09). Until
  2026-12-09 the pump ran the callbacks a second time after the timers, the order of the all-C
  drain, so a wasm `await` chain ran two steps per microtask and interleaved `await` chains of
  the two halves printed `w1 w2 j1 j2` where C and all-JS print `w1 j1 w2 j2`. Pins
  `wasmmix/programs/asyncOrderAwait`, `asyncOrderThen`, `asyncOrderBetween` (two wasm tasks with a
  JS task started between them: `a1 j1 b1 a2 j2 b2` in every column) and `asyncOrderThenMany`
  (three wasm and two JS `then` chains) are red on the installed e3c1f01c8c6e and pass on the
  candidate (rtx, 2026-12-09). Cost, rtx, node 24, `--release`, five interleaved runs on one host (ms per run;
  100 awaits in each of N wasm tasks): N=100 all-JS 1.2-2.0, mixed before this change 2.0-7.2,
  after 6.3-13.1; N=300 all-JS 2.2-6.0, before 3.7-8.8, after 11.5-28.7; N=1000 all-JS 5.1-7.9,
  before 8.5-12.6, after 21.6-39.7. One microtask and one pump per job costs about 200 ns per
  wasm `await` (2.5-3 times the batched pump on this scheduling work; computation inside wasm is
  untouched); reusing one microtask callback instead of a closure per job measured no change. The one remaining difference from
  TS: a wasm `await` of a JS promise resumes one job after the JS reaction (mixed `j1 w7 j2
  w-after j3`, all-JS `w7 j1 w-after j2 j3`), pinned by `asyncOrderJsPromise` (mixed column);
  matching it needs a continuation run inline when JS settles a wasm future, which neither
  reference does (trace `~/metascript/.wt/traces/js-wasm-one-program/async-order.md`). A synchronous wait that the queue cannot finish in wasm-placed code aborts with
  `... cannot finish: the JS side runs the event loop only between boundary calls, so await the
  value instead` (not pinned). Pin `wasmmix/programs/timersInWasm` (a timeout, a zero timeout, an
  interval cleared after three ticks, a `then`): red on the previous compiler in mixed and tree
  (the load error), the all-C order in all four columns on the candidate, full `check.sh`
  `wasmmix: 106/106 pass` (this Mac, 2026-11-18). Not measured: the order of a wasm timer against
  a JS-side timer with the same deadline, which the all-C program keeps in one heap.
- **An `async` `@wasm` function resolves a JS Promise** (2026-11-18). wasm-bindgen exports an
  `async fn` as a function returning a `Promise` that resolves as a sync return of the same type
  would, an `Err` rejecting it (guide `js-promises-and-rust-futures.md`, 706a03dc). Ours: the
  manifest classifies a `Promise<T>` result by `T`; the wasm entry takes a slot id first, calls the
  function and hands its promise to a generated `async` helper that awaits it, keeps the value in a
  `Map` by slot and calls the import `msb_settle(slot, ok)`, a throw passing its message first as a
  sync throw does; JS then calls a generated synchronous `take` export, so the value crosses through
  the existing result forms. Settlements are delivered after the wasm call or pump that produced
  them returns, never from inside an import. A callback parameter is kept until the promise
  settles; `Span`, `ref` and `out` on an `async` function are already refused by the language on
  every backend, and a non-async function returning a Promise finishes its body during the call,
  so they need no boundary rule. On the way, `dispatchEmcc.c` `msAsyncCb` (since moved to
  `std/core/promise/dispatchWasm.cms`) leaked every async frame
  that suspended (no release of the frame at completion nor of each awaited future) and resumed at
  once on a finished future; it now follows the native dispatcher. Pins `asyncResults` (int,
  string, struct, nullable, Vec, rejection, void, a kept callback, `Promise.all`: C and all-JS
  print the same 15 lines; refused on the previous compiler, same on the candidate),
  `asyncFrameRelease` (a suspended frame's object destroyed before its promise resolves; the
  mixed column missed it before the runtime fix), `promiseSyncBody` (Span and ref on a
  Promise-returning sync function). Full `check.sh` before the last two pins: `wasmmix: 107/108
  pass`, the one red being the all-JS column of `asyncFrameRelease`, which has no `onDestroy`
  (inbox card `2026-11-10-js-backend-runs-no-struct-ondestroy-where-nim-js-does.md`), so that pin
  runs in c and mixed. Wasm awaiting a JS Promise is the bullet "A JS promise awaited in wasm".
- **Copies by default; zero copy only through a view.** A writable Span copied back measured
  2680 ns for 1000 floats where a view measured 1090 (table below), so views exist; a view is
  only safe because nothing can grow memory while it is open, which is enforced at runtime by the
  same counter that refuses re-entry while a Span is lent to a callback.
- **A callback's Span is a view of wasm memory, not a copy** (2026-11-09). The callback cannot
  call a wasm function while it holds one, as under `view(f)`, so no call grows memory under it;
  it reads and writes the elements the all-C program's callback would, and the copy into a JS
  `Array` and the copy back after the call bought nothing. A `Span<boolean>` stays a copy,
  because wasm stores a bool as a byte and the callback must read `true`/`false`. A typed array's
  own store conversion changes no result: the JS backend traps or wraps integer arithmetic before
  the store (`msOverflowI32`, `& 255`, `BigInt.asUintN` in the emitted code; a `--danger` probe
  printed the same wrapped `int32`, `uint8`, `int64` and `uint64` values on C and JS) and rounds a
  float32 with `Math.fround`. A writable float32 callback Span no longer makes the wasm companion
  export `HEAPF32`. A `Handle` released inside the callback or inside `view(f)` still runs its
  destroy at once, as in the all-C program; when that destroy grows wasm memory, a view made
  before it would stop seeing memory (and a slice cut from it too), so the release throws `wasm
  memory grew while a Span view was open, so the view stopped seeing it: …` and the callback's end
  checks again (pin `callbackSpanGrowth`: a 10-element destroy releases and the write lands, a
  20000000-element one throws; the copy glue before this change printed the write instead). Measured on m1m (Apple M1 Pro, Node 24.1.0, headless Chrome
  149.0.7827.114, `--danger`) with a throwaway program, a `@wasm` function calling its callback
  1000 times with the same 1000-element `Span<float32>`: installed msc `cc97a2f5818` (before)
  against a candidate of base `9904cc564d4` (after), five interleaved rounds in a `--quiet 6`
  window (load 10.1 before from outside work, 11.8 after; a row's five medians spread at most 3.4%
  in Node and 6.7% in Chrome).
  Median ns per callback:

  | the callback | Node before → after | Chrome before → after |
  |---|---|---|
  | sums all 1000 (`Readonly<Span>`) | 4439 → 2821 | 4361 → 2822 |
  | scales all 1000 in place (`Span`) | 3483 → 545 | 4123 → 1709 |
  | reads one element | 1664 → 40.8 | 1589 → 41.2 |
  | writes one element | 2860 → 38.4 | 2437 → 37.9 |
- **Two views of one array share one copy**, so a write through either is seen by the other, as
  in the all-C program.
- **A callback error crosses as itself.** The glue records the thrown object, the wasm side
  unwinds with its message, and the export rethrows the original object when the messages match.
  A trap cannot be unwound, so it poisons the instance instead of leaving half-run frames.
- **`Handle<Vec<T>>` cannot exist**: a `Vec` is a value with no heap header to count, and
  `Handle.retain(vec)` does not type-check. The boxed form is the std class `VecBox<T>`, written
  out by the author (decided 2026-11-03). Boxing a `Vec` implicitly would allocate the same heap
  object, so the choice is spelling, not cost.
- **No finalizer** releases a handle: a GC finalizer runs late or never, which is wrong for GPU
  resources and callback environments; the dev leak report names what was never released.
- **A typed array result is a copy only when nothing else can see the original.** A typed array is
  a class instance with an identity, so the wasm side hands it over only when it holds the sole
  reference to the array and to its `ArrayBuffer` and the instance is of the declared class;
  otherwise the call throws naming `Float32Array.from(x)`, because a copy would split one object
  into two that stop seeing each other's writes. Measured 2026-11-08 on m1m (Node): a `makeVec`
  of 1000 written through a `Span` of the array returns in 0.69 us against wasm-bindgen's 0.89;
  written through `out[i]` it takes 1.28 us, the typed array subscript's own cost in std.
- **A kept callback is freed by the wasm side's destroy, not by JS.** The wasm closure built for a
  kept parameter captures a small owner object whose `onDestroy` frees the JS slot, so the slot
  lives exactly as long as the last wasm reference to the closure, as a closure environment's
  captured values do in the reference's ARC (`nimDestroyAndDispose` on the last environment
  reference). The owner is a class (`MsbKept`), not a struct, because a moved-from struct copy is
  destroyed too, with zero fields (LANG.md: "A struct `onDestroy` hook must tolerate a zeroed,
  moved-from value"), and a copied owner would free the slot
  twice. Whether a parameter is kept is decided the safe way round: it is lent only when every
  use calls it or passes it to a direct callee that only calls it, because a keep the analysis
  missed would fail at run time while a lent callback taken as kept only costs one allocation. The
  compile-time refusal it replaced searched for a keep instead and missed two: a store into a field
  of a fresh local object later stored (`const l = new Listener(); l.visit = cb; owner = l`) and a
  push into a fresh local array later stored; the actor borrow check shares that search (inbox card
  `2026-10-26-a-call-receiver-writes-returns-or-outlives-its-borrowed-argument.md`).
- **A wasm-owned object is released by the author, not at scope end, on the JS side** (traced
  2026-11-10). The JS half has no destroy, and no reference supplies one for a class on a GC host:
  Nim's JS backend never runs a `ref object`'s `=destroy`, and runs a value object's only for a
  local, not for one in a `seq` (probe with `nim js`, Nim 2.2.2); wasm-bindgen asks for `free()`,
  offers `[Symbol.dispose]` for TS `using`, and adds a `FinalizationRegistry` backstop. Releasing
  at scope end as the all-C program does would mean counting every JS-side place a wasm object can
  be stored. So `Handle.retain(new C(…))` builds it, `release()` or `defer h.release()` frees it,
  and the dev leak report names what was never released. That the JS backend runs no struct
  `onDestroy` while Nim's JS backend does is on compiler card
  `2026-11-10-js-backend-runs-no-struct-ondestroy-where-nim-js-does`.
- **A member call is a direct call of its wrapper.** The compiler rewrites `h.value().m(…)`,
  `h.value().f` and `h.value().f = v` (as a statement) on the JS side into one call of the
  member's wrapper, as wasm-bindgen's class method calls one shim; a compound assignment or `++`
  goes through a proxy object that `value()` returns, one call per read and per write. A handle
  argument of a call that runs no JS (no callback parameter, no kept callback in the program) is
  only checked live, through the wasm pointer kept on the handle and zeroed at its release, as
  wasm-bindgen keeps `__wbg_ptr`; with a callback it is lent, so a release from the callback waits
  (RT-48). Measured on m1m 2026-11-10 (not quiet, 5 rounds): `method x1000` 20.11 → 3.84 ns per call on
  Node (wasm-bindgen 12.97), `field x1000` 20.31 → 3.92 (wasm-bindgen 2.85); in Chrome 4.19 and 4.40
  against 4.47 and 4.27.
- **The checks stay; the time was in two places** (2026-11-12). Removing the dead-instance test,
  the `try` that poisons, the `dirty` test or the handle's liveness test one at a time moved no
  row, and removing all of them 0.05 to 0.07 ns (`src/bench/wasmBoundary/baseline.md`, 2026-11-12,
  hand-edited glue). The time was `__msb.enter()` as a method call testing a closure variable, now
  `if (__msb.lent !== 0) __msb.enter()` with `die` making `lent` `Infinity` so one field carries
  both the open views and the dead instance; and the member entry counting its receiver up and
  down. The entry now reads the receiver as a `Cursor<C>`: the JS handle's own count spans the
  call, because either no JS runs during it or a release is deferred to its end (RT-48).
- **The trap guard stays** (2026-11-13). Without the `try` that ends the instance on a trap, a JS
  caller that catches a trap thrown in the middle of an update and calls again reads a wrong total
  that nothing reports (probe: 90 for 100); the all-C program dies at the trap. Measured on m1m
  with the bench bundle of main 27db20347291's compiler hand-edited, 5 Node and 3 Chrome rounds
  interleaved, medians in ns for the guard / a call counter instead / no guard: `add x1000` 2.84 /
  5.52 / 2.75 on Node and 3.16 / 5.45 / 2.98 in Chrome; `mid x1000` 5.23 / 10.03 / 9.51 and 5.62 /
  9.52 / 8.96; `method x1000` 3.14 / 5.57 / 3.16 on Node; the other rows equal. The guard costs at
  most 0.2 ns a call. Why the bundle without the `try` is slower on `mid` is not explained. The
  host was not quiet (load 9.75 at the start, 2.8 at the end), so the rows compare with each other,
  not with other tables.
- **A struct result of scalar leaves is read from a slot, not handed to an import.** The wrapper
  takes `8 * leaves` bytes from the glue's scratch arena, passes the address first, the entry stores
  each leaf in its 8-byte slot (`msbPut_<letters>`) and the wrapper reads them from the Emscripten
  heap views after the call, as wasm-bindgen passes a `retptr` taken from the wasm stack
  (`crates/cli-support/src/js/binding.rs`, `__wbindgen_add_to_stack_pointer`, 706a03d). A slot per
  call, not one static area, because a callback of the call may call another function that returns
  a struct. `mid x1000` went from 53 to 5.1 ns on Node and from 58.6 to 5.7 in Chrome. A struct
  with a string leaf keeps the import, because the string must be decoded while the wasm side
  still holds it; a `ref`/`out` write-back keeps it too (not measured). A conversion that throws
  on the JS side now throws after wasm returned, so it no longer ends the instance.
- **A number, boolean or enum field of a wasm-owned object is read and written by the JS side.**
  The wrapper keeps the flag test and the liveness test, asks the wasm half once for the field's
  offset (the entry is `@emit` of `&${self.f}` minus the object's address, so the C compiler
  answers and an inherited or reordered field cannot be guessed wrong) and then indexes the
  Emscripten heap view of the field's type, which Emscripten replaces when memory grows.
  `offsetOfField` (`src/checker/types.ms`) answers for structs only, which is why the offset is
  asked and not computed. `field x1000` went from 3.2 to 1.44 ns on Node (wasm-bindgen 3.23, and
  2.85 at its best) and from 3.86 to 1.30 in Chrome (4.46). A string, struct or nullable field
  stays a call.
- **A release while a call lends the handle is deferred to the end of that call**, a deliberate
  divergence recorded as `paper/NIM-REF.md` RT-48.
- **A `ref` or `out` parameter is a copy written back, through the result takers.** Wasm cannot
  address the caller's JS variable, so the wasm export copies the value into a local passed by
  reference and hands it back through the `msb_rs_*` import a struct result with a string leaf uses, after the
  call and in its `catch`, before the result; the JS glue writes it to the `[object, key]` pair the
  JS backend passes for a `ref` argument. Two arguments that reach one variable are refused at the
  call rather than shared, because the all-C program writes one variable through both (`f(x, x)`
  prints `2` on C and JS where two copies print `1`); a struct or `Vec` argument beside a `ref` of
  its field needs no check, because the JS callee copies it on entry as the wasm side does. A
  `ref`/`out` `Vec` is refused although `let b = a` before the call copies on C and JS alike
  (probe 2026-11-09: `7,2,9 | 1,2 | 1,2` on both), because no program needed its copy-back yet.

- **Glue changes measured and rejected** (m1m, real bench, 3 interleaved runs, 2026-11-07/08):
  caching heap views, `malloc` and exports in locals (no row faster, strLen 8% slower); a string
  result through a kept wasm-side slot instead of an import (echo 148 against 144 ns, and it broke
  `resultThrowPoison`); building the adopted Vec by spread or by an indexed copy after presizing
  (sumVec unchanged: the cost was the second block, removed by adopting the payload); caching
  `Module["msb"]` in the wasm loader and one shared string taker instead of a closure per call
  (echo 121.0 against 121.1 and 118.5). Echo's remaining cost is the JS-side `malloc`, the wasm
  free, and the copy a function makes when it returns its borrowed parameter.
  A typed array result (m1m probe, Node 24.1.0 and Chrome 149, 5 interleaved rounds, 2026-11-08)
  stays `new C(HEAPU8.slice(p, p + n).buffer, o, k)`: wasm-bindgen's `new C(HEAPU8.buffer, p + o,
  k).slice()` measured the same at 1000 floats (Chrome 0.60-0.64 us both, Node 0.51-0.55) and only
  cut the fixed cost of an empty array (Chrome 0.21 to 0.10 us, Node 0.14 to 0.096), while it hands
  a subarray result a buffer of its own length at offset 0 instead of the shape JS gives it;
  `ArrayBuffer.prototype.slice` measured slower on both (empty 0.28 and 0.26 us).
  A wrapper without cleanup is a `const` function expression placed in the prelude after the
  scratch block and before `_MsMain()`; a wrapper with a `finally` stays a function declaration in
  its module (m1m, 2026-11-23, `baseline.md` of that day). On Node a hoisted declaration that reads
  the prelude's `const` bindings declared after it paid about 0.25 ns per call against the same
  body as an expression placed after them, which was the whole gap between `add` and wasm-bindgen
  (raw export 2.49, declaration 2.79, expression 2.54 ns); the bench reads `add` 2.817 to 2.705,
  `method` 3.098 to 2.909, `field` 1.444 to 1.283, every other row unchanged, Chrome unchanged. The
  try/catch that poisons the module after a trap stays. Two placements were measured and refused:
  every wrapper bound, or the bound wrappers before the scratch lines, slowed `mid` (struct in,
  struct out through scratch) 53-83% on Node and in Chrome, as the closure form of 2026-11-12 did;
  `var` bindings instead of `const` slowed most Node rows 35-69%. Placed before `_MsMain()`, a
  bound wrapper exists when wasm module init calls back into wasm and when a placed module's top
  level calls its own `@wasm` function (pin `wasmModuleTopLevel`). Not explained: why a bound
  wrapper with a `finally` slows `mid` in Chrome.
- **No zero-copy path for JS-owned data.** Wasm cannot address a JS `ArrayBuffer`, so a `Span` of
  JS data is copied in and back, as wasm-bindgen's `&mut [f32]` glue does; data the wasm side
  holds is shared without a copy through `Handle<VecBox<T>>` (bench row `scaleBox`).
- **A JS function called from wasm rides the callback path** (2026-11-19). wasm-bindgen decides
  the "what" (an `extern "C"` import called by name, its throw catchable); the "how" is the kept
  callback slot that already exists, filled by the prelude instead of by an argument. Rejected:
  an emcc library import per function, because the library is evaluated in the wasm module's scope
  and a pattern must be evaluated where the program's JS names are; the declaring module importing
  its wrapper from the generated entry, because the entry imports that module and the child prints
  `warning: circular import` (two-file probe on 4e6276765a2), hence the separate `msbJsCalls.ms`;
  appending a function only when the child lacks the name, decided inside the child, because a
  refusal must be printed by the JS build at the declaration, so the JS build parses the module
  with the child's defines instead. The child's shared-state check exempts that one generated
  module by its path (`sendable.ms` `setWasmGlueModule`): its failure flag is module state another
  module's wasm-placed code reaches, and no JS-side code exists in the child. The Span and
  `ref` guard is the kept callback's, kept for the same reason: nothing proves the JS function
  cannot reach the caller's array or variable.

- **A callback's string result is one owned block, encoded after the callback's views close**
  (2026-11-19). The JS adapter returns the block `__msbEncOwned` writes, the same payload a string
  argument crosses in, and the wasm side reads the length from its header (`wasmSide.ms`
  `OWNED_STRING_MACRO`), because a wasm import returns one value and a second import call for the
  length would double the crossing; an empty string is block 0. The encode runs after the lend
  count drops and the bool copies are written back (`jsSide.ms` `adapterOf`): inside, an encode
  that grows wasm memory would be reported as a stale `Span` view, and a write-back that throws
  would leak the block already made. Both orders were reasoned, not run against each other.
- **A nullable callback result is its plain wire plus a presence cell the JS side writes**
  (2026-11-19). A wasm import returns one value, so the wasm caller passes the address of a
  static cell as the first wire (`wasmSide.ms` `RESULT_SOME_LINES`) and the JS adapter writes 0 or
  1 there through `HEAPU8` on every return that does not throw, after a string is encoded
  (`jsSide.ms` `adapterOf`); wasm reads the cell after its failure check. This is the struct result
  slot turned around: the caller names the memory, the callee writes it, no second crossing. The
  leading wire makes `(x: int32) => int32 | null` share the import of `(a: int32, b: int32) =>
  int32`, which is only a forwarder. One cell is enough because nothing runs between the write and
  the read; a per-call cell on the wasm stack was not tried. A JS `undefined` crosses as null, as
  `null` does. The all-JS program differs there, because the JS backend tests `!== null`: an
  extern declared `int32 | null` that returns `undefined` printed `undefined` for `x ?? -1` in the
  JS column and `-1` in the mixed one (m1m, wasmmix `jsImportCall` before its pattern returned
  `null`); compiler card `2026-11-19-js-extern-returning-undefined-is-not-null-in-the-js-backend`.
- **`_free` is exported wherever `_malloc` is** (2026-11-19). `__msbEncOwned` frees its block when
  a string of up to 24 characters turns out not to be ASCII, and it runs for every callback
  failure message. A program whose boundary carried a callback and no string or array argument
  exported `_malloc` alone, so a callback throwing `new Error("é")` reached the JS caller as
  `__msbMod._free is not a function` (wasmmix `callback` on the installed compiler `eb182f146fe`,
  mixed and tree columns).
- **A JS promise awaited in wasm settles a wasm promise through an export** (2026-11-19).
  wasm-bindgen's `JsFuture` hands the promise two one-shot closures that store the outcome and
  wake the task (`crates/js-sys/src/futures/mod.rs`, `then_with_reject` at line 258, 706a03dc).
  Ours: the JS function's slot returns nothing; the wasm caller allocates a wait id
  (`wasmSide.ms` `waitLines`, `msbWaitNext`), passes it as the first wire and returns a wasm
  promise whose resolver it keeps by that id, and the JS adapter hands the JS promise to the
  registry (`jsGlue.ms` `WAIT_METHODS`), which calls the export `msb_got_<key>` or
  `msb_lost_<key>` when it settles, the value as that export's arguments (a string as the owned
  block a callback returns, a nullable as a presence flag and the value). The id comes
  from wasm so that the JS side keeps no table. There is one export pair per result shape
  (`manifest.ms` `waitKeyOf`), because a wasm export has one signature. A rejection sets the
  registry's `pending` pair as a callback's throw does, which is why an uncaught rejection reaches
  the JS caller as the same object. The resolver maps are module variables of the generated
  `msbJsCalls.ms`, so the wasm half keeps that module's top-level code (`sendable.ms`
  `isWasmGlueModule`): stripped like a user module's, the build stopped with `internal: the wasm
  half left module variable 'msbWait_I32' of …/msbJsCalls.ms uninitialized because no code it keeps
  names it, yet wasm-placed code reaches it`. A callback that returns a Promise (2026-11-22) uses
  the same resolvers: they stay in `msbJsCalls.ms`, which exports `msbWaitNext` and
  `msbWaited_<key>` to the entry module's callback trampolines (`wasmSide.ms`
  `usage.awaitedCallbacks`), so one module still exports each `msb_lost_<key>`; pin `callbackPromise`.
  Reasoned, not measured: a settlement enters wasm from a JS promise reaction and the wasm
  dispatcher then wakes the awaiting frame, so its order against other JS promise reactions is
  not the all-JS program's.
- **A `Vec` of strings or of exported structs crosses as columns** (2026-11-22). Each column is
  the existing `Vec` of scalars copy (`__msbCopyInOwned` in, `msbVecFrom_<T>` adopting it in
  wasm): a pointer and a length column per string leaf, each string an owned block wasm adopts
  (`msbStrAdopt`), a `uint8` flag column before a nullable leaf, one value column per scalar or
  enum leaf. A result returns through the `msb_rs_<letters>` taker, one `p` per column.
  wasm-bindgen converts a `Vec<String>` element by element too, but passes a struct element as a
  boxed handle; a struct here crosses as a copy of its leaves, so the elements split into one
  column per leaf (`manifest.ms` `rowColumns`).
- **A JS object wasm holds is one JS slot and one wasm object** (2026-11-19). wasm-bindgen's
  `JsValue` is an index into a table the JS glue owns; `Drop` frees the slot, `Clone` takes a
  second one, `==` calls JS `===`, and an imported JS type is an opaque wrapper of it
  (`src/lib.rs` `impl Drop for JsValue` at line 1417, `impl PartialEq` at 591, 706a03dc; guide
  `contributing/design/importing-js-struct.md`). Ours takes the parts that exist: the slot table
  of kept callbacks (`jsGlue.ms` `push`/`pop`) and a wasm class whose `onDestroy` frees the slot
  (`wasmSide.ms` `jsObjectLines`, as `keptLines` does for a callback). The surface is the
  `extern class` the all-JS program already writes under `when (js)`, so there is no std type;
  `jsCalls.ms` `planJsCalls` finds such a class in the signature of a JS function wasm calls,
  because a type annotation is not a use the wasm reach walk meets, and the wasm half binds the
  generated class under the declared name with an `@append` import. The object rides on the
  `int32` wire of its slot id (`manifest.ms` `BoundaryCallback.objects`, as an enum rides on its
  storage integer). Not taken from wasm-bindgen: a slot per crossing with `==` sent to JS. Here
  one JS object is one slot (`jsGlue.ms` `OBJECT_METHODS` `hold`, a JS `Map` from the object to its
  id) and one slot is one wasm object (`msbObjLive`, a `Map` from the id to a `Handle.borrow` of the
  live object, which its `onDestroy` clears), so the reference comparison the wasm half already
  compiles for `==`, a `Map` key, `includes` and generic code is the JS identity. Refusing `==` in
  wasm-placed code instead was rejected: a scan of wasm-placed code cannot see the comparison inside
  a generic function or a `Map`. Every JS-only class is the same wasm class (`MsbObj`), because one
  JS object can reach wasm under two declared classes and must still be one wasm object; the JS
  build has already type-checked the program with the declared classes. A probe of the live table
  on the C backend (`a == b`, a `Map<MsbObj, int32>` key, `includes`, `indexOf`, each object
  destroyed once, the table empty after) printed `true false 10 true 1 live=2` then `drop2 drop1
  live=0` (installed compiler `eb182f146fe`, this Mac). A held object is pushed without a tag, so
  the dev leak report at exit does not list it, unlike a kept callback: wasm releases it by itself,
  and one held in a module variable for the whole run is not a leak. Reasoned, not measured: two overloads or two extension
  functions that differ only by JS class are one signature in the wasm half, which its build would
  refuse; a JS object held only through a JS-to-wasm cycle is never freed, as with a kept callback.
- **An exported function's JS object argument is held right before the call and its result is
  read inside the call** (2026-11-20). The JS wrapper takes the argument's slot with the same
  `hold` a JS function's result uses (`jsSide.ms` `wrapperLines`), so an object wasm already holds
  arrives as the wasm object it already is, and the wasm wrapper rebuilds it with `msbObjOf`. The
  result goes back through the result import `msb_rs_i` while the wasm reference is still alive
  (`wasmSide.ms` `OBJECT_RESULT`), and the JS taker reads the object from its slot at once: a
  plain `int32` return of the slot id would reach JS after the wrapper's reference died, its
  `onDestroy` already having freed the slot. The class and the slot table live in the generated
  `msbJsCalls.ms` also when the program calls no JS function, and the entry imports them from
  there, because one JS object must be one wasm object whichever way it entered. The manifest
  finds a JS-only class before `planJsCalls` runs (`jsCalls.ms` `jsObjectFinder`, shared by the
  manifest, the member and init functions and the call plan). A `ref`/`out` of a JS object is
  refused, because the callee cannot put another JS object in the caller's variable through a
  copy, and a struct field of one is refused, because a struct crosses as a copy.
- **A closure handed to a JS function is lent for the call** (2026-12-02). The reference has three
  lifetimes for a closure JS receives (wasm-bindgen `706a03dc`): a borrowed `&dyn Fn` argument,
  valid until the import returns (`crates/cli-support/src/js/binding.rs` `ClosureDtor::Immediate`:
  `js.finally("state.a = 0")`, "any lingering references to the closure will fail immediately";
  `src/convert/closures.rs`, the invoke shim that throws `closure invoked recursively or after
  being dropped`); an owned `Closure`, valid until the Rust value drops (`src/closure.rs` `impl
  Drop for ScopedClosure`, `_wbg_cb_unref`); and one handed to the JS garbage collector
  (`into_js_value`, `crates/cli-support/src/js/mod.rs` `CLOSURE_DTORS`, a `FinalizationRegistry`),
  which "No finalizer" above rejects. A bare function type in the declaration takes the first,
  because the declaration says nothing about JS keeping it and a kept closure with no owner would
  need the third. The "how" is the mirror image of a callback lent to an exported function: a
  LIFO table per closure shape in the wasm half (`wasmSide.ms` `closureLentLines`), an exported
  trampoline described as a boundary function, so its marshalling, argument checks and error path
  are an exported function's (`manifest.ms` `closureFunctionOf`), and a JS adapter that builds the
  JS function over a liveness cell it clears in `finally` (`jsSide.ms` `jsCallAdapterOf`). Not
  taken: the reference's recursion guard, which protects Rust's `&mut`; a closure here may
  re-enter, as it may in the all-JS program. The table is keyed by the wire shape plus the class
  of each JS object (`manifest.ms` `closureKeyOf`), because the generated wasm view types differ
  per class; an enum is erased to its storage integer in the table and cast where the closure is
  lent (`wasmSide.ms` `lentOf`), because two modules may export enums of one name and the entry
  module then needs no enum import. A generic closure parameter cannot be written in a
  declaration (`f: <T>(x: T) => void` does not parse in `.ms`), so its refusal is pinned by
  `manifestTest.ms` alone. A field write of a function is refused rather than lent, because a
  field keeps the function.
- **A function JS keeps has an owner on the wasm side** (2026-12-03). This is the second lifetime
  of the entry above, the reference's owned `Closure` (wasm-bindgen `706a03dc`, read by the design
  step): the JS function is valid until the wasm-side value drops, and a call after that throws in
  JS. The parts, each an idiom this boundary already had:
  - *The owner is a type the author holds.* `JsFunction<F>` (`std/ffi`), made only by
    `JsFunction.from(f)`; the owner is the object `from` returns, not the closure or its
    environment, so two `from` of one closure are two owners. Inferring "kept" from a bare function
    type was not an option: the declaration is all the compiler knows about a JS function, and the
    author needs a value whose lifetime is the function's. It is opaque (no call, no cast, no `==`
    but against null) so that every build agrees: in the wasm half it is a class holding the
    closure (`std/ffi/index.cms` under `when (wasmHalf)`, a define only the child build of a mixed
    program sets, `placementBuild.ms` `wasmHalfDefinesOf`), and everywhere else a copy of `F` with a
    flag (`src/checker/types.ms` `isJsKeptFunction`), which a call or a comparison would tell apart.
  - *One JS function per owner.* The registry keeps a `Map` from the owner's id to a cell and the
    function (`jsGlue.ms` `FN_METHODS`), filled at the first crossing by the adapter of the JS
    function that received the owner (`jsSide.ms` `adapterOf`), which is why the throw names that
    function. JS identity is what `removeEventListener` needs.
  - *The id is the owner's address*, as the reference passes its closure pointer: the same number
    at the crossing, in the trampoline and in the free, used by JS only as a `Map` key. So the wasm
    half keeps no table and no free list; the design step's first proposal, a wasm-side id table,
    was dropped for it.
  - *A trampoline per call site*, export `msb_fnk_<call>_<parameter>` (`manifest.ms` `keptSymbolOf`,
    `wasmSide.ms` `keptTrampolineLines`), not one per wire shape as the lent table has: it reaches
    the owner from the address and calls its closure under the declared type `F`, and one wire shape
    carries more than one declared type: an enum crosses as its integer, so a trampoline keyed by
    the wire shape would read an owner of `(c: Color) => void` as one of `(c: uint8) => void`. The reference it takes of the owner is counted, so the
    owner and its environment live through the call, which is why a drop inside the call takes
    effect when it ends (pin `jsFunctionKeptSelfDrop`). The call goes through the wrapper a lent
    closure uses, so its argument checks and error path are that closure's.
  - *The free is the wasm side's destroy*, as for a kept callback and a held JS object: the class's
    `onDestroy` calls the import `msb_fn_free(id)`, which clears the cell and deletes the `Map`
    entry and never re-enters wasm, since it runs inside a destroy. The import's JS side is emitted
    for every program (`wasmSide.ms` `jsLibraryOf`), so a `JsFunction` made and never handed to JS
    builds and runs (pin `jsFunctionKeptUnpassed`).
  - *The made function tests its own cell, never the `Map`*, because the allocator reuses
    addresses: a new owner at an old address would otherwise revive the old JS function (pins
    `jsFunctionKeptReuse`, `jsFunctionKeptReuseMany`). The test stays in `--danger`: without it the
    trampoline would follow a dangling address.

  Not taken from the reference's owned closure: `forget()` and `into_js_value()`, which give the
  closure to JS for good, the second freeing it through a `FinalizationRegistry`; "No finalizer"
  above rejects that, so there is no way to give a function to JS without holding its owner. Nor
  its recursion guard, as for the lent closure. A `JsFunction` alive at exit is not in the dev leak
  report, by the held-object rule: wasm releases it by itself, and one held in a module variable
  for the whole run is not a leak (pin `jsFunctionKeptLeak`).
  Two results follow from parts that already existed and were kept as they are. The all-JS build
  has no destroy (the entry "A wasm-owned object is released by the author, not at scope end, on
  the JS side" above), so there `from` returns a new forwarding function (`std/ffi/index.jms`),
  identity holds and nothing is ever dropped: a program that calls a function after dropping its
  owner throws in the mixed build and runs in the all-JS one. And the owner is an ordinary counted object, so one that only its own
  closure references is a cycle the collector frees (`runtime/drc.c` `msRegisterCycle`), after which
  the call throws. Refused rather than given a form (texts in `refusedJsFunction`): a nullable
  one, which has no form yet (the message offers a second extern function without the parameter);
  one returned by a JS function, because JS owns the functions it makes; a field write, until field
  writes are designed; one in an exported `@wasm` function's signature or in another closure's,
  because a `JsFunction` is made by wasm code and received only by a JS function, as a parameter of
  its own; an `async` closure inside, because the owner returns before the `Promise` settles.


## Is it still green

Two checks answer it, both run on a host with Emscripten. The first is also the land gate's opt-in
`wasmmix` lane (`--with wasmmix`, without the browser), which a slice that reaches the boundary
asks for; the second is outside the gate, because it is a timing on one quiet machine:

- **Correct:** `src/test/wasmmix/check.sh` runs every wasm boundary unit test and every wasmmix
  program in all its columns; `WASMMIX_BROWSER=1 CHROME=<path>` adds headless Chrome. It ends with
  `js-wasm check: GREEN` and exit 0. 2026-12-04 on m1m with `WASMMIX_BROWSER=1`, a candidate of main
  `ea0cde52e58` (tree `a427742079ce`, with the kept `JsFunction`) built in the same call by the
  installed compiler `0edda49e39f`, Node 24.1.0, Chrome 149.0.7827.114, emcc 5.0.5: the nine unit
  modules 337/337, `wasmmix: 163/163 pass`, `js-wasm check: GREEN`, in 2117 s. 2026-12-02 on m1m with `WASMMIX_BROWSER=1`, the installed
  compiler `1ba31510767` (main of that morning): the nine unit modules 283/283, `wasmmix: 131/131
  pass`, `js-wasm check: GREEN`. 2026-11-29 on the person's Mac with `WASMMIX_BROWSER=1`, main's compiler `b451c9a0749`: 124/124 and `js-wasm check: GREEN` (the unit lines of that run were not kept). 2026-11-12 on m1m with `WASMMIX_BROWSER=1`, a candidate of `wt/js-wasm-one-program`: 100/100 tracked programs, units green. 2026-11-09 on m1m with `WASMMIX_BROWSER=1`: main
  `379c2cb440b` units 188/188 and wasmmix 93/93. A `run-remote.sh` directory on a host keeps files
  deleted from the tree, so a program removed since that directory's first run is built there and
  fails (`refusedEnum`, `refusedKeptCallback*` on m1m); count the programs of the tree, and read a
  red there against `git ls-files`.
  Staying outside the gate was paid for once: main `578136bc933` (2026-11-24) made the checker refuse a
  writable `Span` cast of `const` storage, the wasm half generated for a scalar `Vec` result did exactly
  that (`wasmSide.ms` `vecTake`), and the land gate was GREEN because the unit tests compare generated
  text and nothing type-checks it; main read 116/124 until `d235815fc7f` (2026-11-28) held the result in
  a `let`. That gap is closed by the gate lane (`tools/gate/wasmmixLane.sh`, on rtx, the Linux gate
  host with Emscripten): its first gate ran the units and 124/124 programs in 22m41s (2026-12-01,
  no browser there).
- **Fast enough:** `CHROME=<path> src/bench/run.sh wasmBoundary` then `node src/bench/wasmBoundary/accept.mjs`
  times the same rows in MetaScript and wasm-bindgen on Node and in headless Chrome, and prints which
  rows meet wasm-bindgen on the same runtime (exit 0 when all do); neon-bindings, a native Node-only
  addon, is a reference column, not the bar (the person, 2026-11-08). Recipe, arms and the recorded
  table: `src/bench/wasmBoundary/baseline.md`; its 2026-11-08 ship baseline reads 11 of 12 rows on Node,
  the twelfth (`primes`, wasm code rather than the boundary) parked (its trace: "`primes 2M` against
  Rust wasm" above), and 12 of 12
  in Chrome; its 2026-11-12 table, with the `x1000` rows warmed, reads 13 of 15 on Node (`add x1000`
  13% above, `primes` parked) and 15 of 15 in Chrome, and says which wasm-bindgen rows depend on
  the row's shape. `add x1000` on Node read 11 to 15% above wasm-bindgen's best from then until the
  bound wrappers of 2026-11-23 (2.705 against 2.515, 7.6% above). Its 2026-11-30 closing
  table, with the typed array constructor taking its bytes again, exits 0: 14 of 15 on Node (`primes`
  parked), 15 of 15 in Chrome, `makeVec 1k` in Chrome 9.4% above wasm-bindgen. Its 2026-12-04 closing
  table, a quiet run on main `ea0cde52e58`, exits 0 again: 14 of 15 on Node (`primes` parked, 12.7%
  above), 15 of 15 in Chrome, `makeVec 1k` in Chrome 8.1% above wasm-bindgen; that row was traced on
  2026-12-02 to read 0.9% to 9.1% above from job to job, so it can miss the 10% bar on a later run
  with no change in the code.

## Measurements

Boundary cost, 2026-11-03, m1m (Apple M1), node 24.1, Emscripten 5.0.5, `--danger`, tree
`47acdbe353ec5d54c942752bfd612023e140423a`; median of 7 timed runs after 3 warmups, three runs
agreeing within 10%. ns per call; JS is the same program built with `--wasm-placement=off`; neon is
a neon-bindings 1.x (N-API) addon with the same functions in Rust, release with LTO, on the same
machine, given a `Float32Array` where ours takes a `Vec<float32>`.

| call | JS | mixed | mixed after | neon |
|---|---|---|---|---|
| `add(int32, int32)` | 0.5 | 2.8 | 3.0 | 49 |
| `add64(int64, int64)` | 14.7 | 16.1 | 17.0 | 70 |
| `strLen(16-char string)` | 6.3 | 101 | 44.7 | 78 |
| `echo(16-char string)` | 0.5 | 297 | 155 | 93 |
| `mid(struct {x, y})` | 0.9 | 90 | 55 | 440 |
| `sumVec(Vec of 1000 float32)` | 3100 | 3340 | 2701 | 60000 |
| `sumSpan(Span of 1000 float32)` | 2680 | 2205 | 1541 | 1090 |
| `scaleSpan(writable Span of 1000)` | 635 | 2680 | 2709 | 162 |
| `view` of 1000 float32, scaled in JS | 668 | 1090 | — | — |
| `makeVec(1000)` result | 3270 | 2550 | 2576 | 1330 |
| 1000 callbacks in one call | 420 | 11060 | 11736 | 56300 |
| `primes(2000000)` sieve | 19.6 ms | 5.7 ms | 5.86 ms | 4.1 ms |

"mixed after" is tree `d132af374ab58b513efbf36134dd75ced160970b` (the glue fast paths: ASCII string encode
and decode, result imports without rest parameters, one typed `set` for a whole array, Span copy
loops moved out of `try`), measured interleaved against its parent in one job (median of 5);
`scaleSpan` moved 3185 → 2709 in that pairing, the host ran slower than the first column's run.
Three gaps are the bench, not the boundary: a `Vec<float32>` is a JS `Array` while neon is handed
a `Float32Array` (with a `Float32Array` input `sumSpan` measured 1073 against neon's 1090); neon's
`makeVec` returns a `Float32Array`; the Rust sieve presizes with `vec![true; n]` while ours pushes
2M times (presized, the wasm half runs 4.45 ms, and it equals the native C build, 5.79 ms against
5.85 ms unpresized). Emscripten flags (`-O2`, `-flto`, `-msimd128`, emmalloc, no memory growth)
moved the sieve under 1%; the earlier `-msimd128` probe cut the `scaleSpan` wasm loop 434 → 105 ns.
An earlier one-export sieve ran at 8.8 ms against 5.85 ms with the full export list;
the array-growth trace below resolves that cliff.

The MetaScript bench is `src/bench/wasmBoundary/main.ms` and `benchWasm.ms`; the neon crate
`lib.rs`/`bench.mjs` remains outside the repo (m1m `~/neonbench`). Not measured: browsers,
Windows since these changes, the browser column of the oracle.

Fixed SIMD, 2026-11-05, m1m, Node, Emscripten, `--danger`: source tree
`f6b1c221ec1f182946426b6188950cb5aba6697e` (the retained bench differs only in whitespace and
an import trailing comma). Build control/candidate compilers with `--danger --lto=off`, then
`build src/bench/wasmBoundary/main.ms --target=js --danger --output=<arm>/main.mjs` and run
`node <arm>/main.mjs`: three alternating control/candidate pairs, each median of seven timed
runs after three warmups. `scaleSpan1k` medians **2704.0 → 2370.6 ns** (12.3% faster); all three
pairs improved. Sum, callback and sieve rows showed no consistent improvement. The disassembly
pin reported `control no f32x4.mul; candidate f32x4.mul present`; wasm grew **27490 → 27656 bytes**.
The candidate reported `wasmmix: 74/74 pass` and 256 passing boundary-unit tests. These prove
fixed SIMD code generation and existing Node oracles, not browser support, GPU output, other
hosts or rebased-main integration. No relaxed SIMD or fast-math. Full raw evidence:
m1m `~/work/rr-recompiler-441c019f/out/simd-proof/`.

Array-growth cliff, 2026-11-05, m1m, Node 24.1.0, emcc 5.0.5, Binaryen 129 (`0bb686f83`).
The single-export arm isolates `primes` from the same bench into its own module; no kernel
changes. Three alternating seven-arm rounds, each median of seven batches of ten calls after
three warmup batches; every call asserted 148933 primes. Probe medians, ms/call:

| single | full exports | single + keep table | noinline only | LTO | keep + LTO | keep + noinline + LTO |
|---|---|---|---|---|---|---|
| 8.746 | 5.912 | 5.899 | 8.737 | 7.069 | 9.094 | 6.048 |

The root is optimizer shape, not array growth or ownership. Binaryen `0bb686f83`
`src/passes/Inlining.cpp:157–158` inlines a single-reference function aggressively;
`:230–232` counts function-address references too. The named-symbol trace and timed wasm
have different whole-file hashes, but their prime bodies match after ignoring only function
and call indices: **1558 WAT lines/21 locals → 176/8**, replacing the inlined allocation/growth
body with one helper call. The LTO trace also exposes an allocation branch inside the hot loop;
the Emscripten-only `noinline` keeps it behind the growth helper. These are emitted-code
constraints, not a change to the algorithm in `msArrayPrepareAdd`.

Production source tree `84d3c1eef183d6e7a24a9d8734607e920c77e4e6`, three paired runs:
single-export **8.692 → 5.880 ms** (32.35% faster), wasm **18182 → 18311 bytes**; full bench
**27656 → 27708 bytes**. Scalar-only probe: **9323 → 9526 bytes**, same result 5. That small
retention cost is paid even when the boundary exposes no arrays. Full-bench callback median
was 2.08% slower with noisy opposite-direction pairs; no callback gain is claimed. Generator
pins failed twice on the control, then reported `Tests 30 passed (30)`; six named wasmmix
consumers reported `wasmmix: 6/6 pass`. This is not a new 74-program sweep or browser/GPU
certificate. LTO rows above are probes rebuilding the generated half with explicit `-flto`
at compile and link, not evidence that the parent CLI's LTO option reaches it. Raw artifacts:
m1m `~/work/rr-recompiler-441c019f/out/r9-proof/`, `r9-trace/`, and `r9-fixed/`.

LTO option flow, 2026-11-05, same m1m/Node/emcc toolchain, source tree
`0a473950c980c4226b6c817df62fc72cb8eb0cd4`: actual parent CLI builds, not manually rebuilt
halves, using `build src/bench/wasmBoundary/main.ms --target=js --danger --lto=<strategy>`.
The unwritten default matched thin; explicit off and full produced distinct artifacts. Three
interleaved rounds, medians of the bench's per-process medians:

| | off | thin | full |
|---|---|---|---|
| wasm bytes | 27708 | 30395 | 30146 |
| callback1k, ns | 11565.3 | 6885.9 | 6930.3 |
| primes2M, ms | 5.689 | 5.953 | 5.941 |

Thin made this callback workload 40.5% faster, with 9.7% larger wasm and a 4.6% slower sieve;
full had the same broad trade-off. These are three rounds on one host, not a universal speed
claim. The driver uses the existing compiler policy and `--lto=off` remains the opt-out;
see `src/compiler/cc.ms` `cliCompileFlags` and `wasmBoundary/placementBuild.ms` `wasmHalfOptions`.
Compile/link option assembly follows Nim `15dd34468` `compiler/extccomp.nim:494–546`;
no ownership or growth-policy change was needed.

The control failed the emcc strategy and child-forwarding pins; the candidate reported 170
passing unit tests. Each of thin/full passed 14 Danger consumer programs and the original
bounds-trap program at Debug. `compile.ms` `nativeCtx.boundChecks` explains why that program's
out-of-range read is not a trap oracle under Danger: the Danger/off control also did not trap.
`src/test/wasmmix/programs/trapPoison` instead forces an engine trap independently of bounds
checks. It passed both optimized strategies and its default mixed cell; disabling `die` made
`blocked` and `cause` false, so the oracle rejects a missing poison guard. Its retained sources
differ from the optimized-run inputs only in whitespace. No full suite, browser/GPU or
rebased-main integration was certified. Raw m1m artifacts under the same work dir:
`out/lto-fixed/`, `out/lto-remaining/`, `out/lto-final/`.

Child build options, 2026-11-05, m1m/Node 24.1.0/emcc 5.0.5, checked tree
`c3411bdcc7b62a8cdb97b4d3b9b696057d1710c4`: the old parent CLI's
`-d:probeMarker` printed `0` from the wasm half rather than `1`, and
`--passL=-sMSB_DELIBERATELY_INVALID_SETTING=1` incorrectly succeeded. The corrected actual
CLI rejected that setting with emcc's `Attempt to set a non-existent setting`; a valid
`--passL=-sASSERTIONS=1` plus `-d:label=CLI=x with space λ` printed exactly
`15 / CLI=x with space λ / true / true` (four lines). The retained `childOptions` mixed
program also checks project-config defines and project identity against the parent while
observing the child's own C/emcc, not JS, target facts. Owner pins changed from five expected
failures and two passes to seven passes; `WASMMIX_ONLY=childOptions,scalars` reported `2/2 pass`.

The distinction reuses `defines.ms` `isOptionDefine`, rather than forwarding the parent's
whole target table. Reference anchors: Nim `15dd34468` `compiler/condsyms.nim` `defineSymbol`
and `initDefines`, `compiler/commands.nim:767–775` define parsing, and
`compiler/extccomp.nim` `getLinkOptions`. The source contract is in `placementBuild.ms`
`wasmHalfOptions`. Raw m1m artifacts: `out/m5-flags-green/`; executable SHA256
`ba9735ac6418ff2352f8217bbfc00add3bf36ae5168c496b94af911e40e71d67`.
This proves option propagation, not a returning browser lifecycle, a Void build, WebGPU/
WebGL2 screenshots or M5 completion. The verification recipe's final hash glob encountered
a generated directory after all assertions passed; explicit-file hashes subsequently matched
without rerunning the product checks.

Callback-specialization reassessment, 2026-11-05: inspected the checked R8 tree
`1fafa1c260a74e86fbd2fc9763fe8bf0473a15a3` benchmark's wasm with `wasm-dis` from the same
emcc SDK. The companion maps `_msb_benchWasm_each` to export `D`, function `$37`; its loop
calls `$fimport$14` directly, which the import table maps to `msb_cb_i_i`. All three remaining
`call_indirect` sites in that function are outside every loop. The audited wasm has the same
`cf4729b1…` SHA256 recorded below. Raw proof: m1m `out/r8-green/r7-direct-loop-proof.txt`
and `callback-export.wat`.

The old specialization experiment targeted the closure-thunk/indirect hop in this hot loop.
Existing thin LTO has already removed it, consistent with the measured callback reduction
from 11.57 to 6.89 ns per callback above. Adding a compiler specializer solely to reproduce
that result would duplicate existing work. This is a finding about this benchmark, not proof
that every recursive, multi-callback or nested callback shape is devirtualized. Reopen that
optimization when a named real-consumer hot loop still contains the indirect hop under the
chosen LTO strategy; no callback registry, generation check or failure guard was removed.

Result-import wrapper check, 2026-11-05, m1m/Node 24.1.0/emcc 5.0.5, tree
`1fafa1c260a74e86fbd2fc9763fe8bf0473a15a3`: three interleaved rounds of the real generated
`src/bench/wasmBoundary/main.ms` bundle, built with `--target=js --danger` (default thin LTO).
Control and candidate wasm were byte-identical, SHA256
`cf4729b17843086ab64944b464e9dcf676fe3959c280d57dc90047f90d2bec1e`.

| ns/call, median of per-process medians | control | candidate |
|---|---|---|
| echo16 | 154.5 | 145.4 |
| mid | 55.6 | 54.4 |
| makeVec1k | 2677.3 | 2655.6 |

All six runs printed `sink true`. Echo improved 5.9%; the Vec difference is too small to
claim a general gain. A preceding same-wasm, emitted-JS three-arm probe found no consistent
extra gain from fixed arity alone. Reusing the existing `ii` parameter path removes the
Vec-specific rest/spread case, rather than adding a new fast path. This is single-host Node
evidence, not a browser or multi-engine result; no confidence interval was established.

`wasmSide.ms` `jsLibraryOf` and `jsSide.ms` `guardedCall` carry the implementation contract.
Four old shape pins failed before the change; the candidate passed all 30 owner pins and six
named consumers. `resultThrowPoison` injects host failures into Vec allocation and long-string
decoding on separate fresh instances. The generated candidate preserved the original error,
poisoned subsequent calls and retained its cause. Removing the enclosing export guards made
both blocked-call oracles false; callback and escape import guards were unchanged. No wire,
ownership or wasm code change was needed. Raw m1m artifacts: `out/r8-probe/`, `out/r8-red/`,
`out/r8-safety/`, `out/r8-green/`. Earlier companion-path and host-admission setup failures
produced no safety verdict; only their missing controls were subsequently run. This does not
certify M5, GPU screenshots, the full suite or integration after a rebase onto current main.

Float32 copy-in, 2026-11-06, m1m/Node 24.1.0/emcc 5.0.5 (SDK `d7b4130`), tested tree
`37b75ef0a7a66d9ae6713d246f9a46fd4a93ec91` (the arc rebased onto main `7228a864969`), candidate
SHA256 `9fbb6c8c52e09f3b8c94e36e8d57e1f214288df499bdfbb378d283ada08b7176`. `jsGlue.ms`
`__msbCopyTo` writes a `Float32Array` span through the SDK's live `HEAPF32` at an element offset,
after an alignment and bounds check, instead of building a fresh view per call; copy-back and Vec
results keep their per-call views, because the prototypes measured them slower with the shared
view. Three interleaved rounds of the real generated `src/bench/wasmBoundary/main.ms` bundle
(`--target=js --danger`, wasm SHA256 `2b7898ca…`); the control is the same bundle with only the
Float32 branch removed from `__msbCopyTo`.

| ns/call, median of per-process medians | plain n=4 | plain n=64 | plain n=1000 | typed n=4 | typed n=64 | typed n=1000 |
|---|---|---|---|---|---|---|
| sum, control → candidate | 59.1 → 42.1 | 142.1 → 130.9 | 1555.5 → 1545.3 | 73.7 → 55.4 | 129.4 → 116.0 | 1090.1 → 1076.8 |
| scale, control → candidate | 101.2 → 74.4 | 184.3 → 164.2 | 1498.2 → 1481.0 | 120.8 → 98.6 | 133.4 → 113.5 | 313.2 → 295.5 |

The candidate was faster in all 12 rows, by 18–29% at n=4 and 1–6% at n=1000. All 12 runs passed
their value, range/alignment, real memory-growth, special-float (`-0`, `NaN`, `±Infinity`) and
sink oracles. Restoring a stale pre-growth `HEAPF32` made the candidate throw, and removing the
bounds guard made the range oracle fail, so the oracles reject both mistakes. The four named
consumers `copies`, `spans`, `spanCopyPaths` and `spanCallback` (the latter now also edits
Float32 spans in a callback) each reported `wasmmix: 1/1 pass`, and each generated companion
assigns `HEAPF32`. The host's 1-minute load average was 16.6 before the rounds, so treat the
small n=1000 differences as noise. This is single-host Node evidence, not a browser result. Raw
m1m artifacts: `out/r3-generated/`.

`primes 2M` against Rust wasm, traced 2026-12-01 on rtx (x86_64, Node 24.1.0, emcc 5.0.5; Rust
built as plain `extern "C"` wasm32 exports, so no boundary glue on either side; 7 alternating
processes, each the median of 9 rounds of 40 calls, us per call, range in brackets). The compiler
commit of this run was not recorded; main was `ebd3d53b875` that morning. The row builds a
2M-element `Vec<boolean>` by `push` and sieves it:

| phase | MetaScript | MetaScript, push growth without tail zeroing | Rust |
|---|---|---|---|
| push only | 752 (737-767) | 683 (673-691) | 572 (566-582) |
| full row | 3358 (3329-3402) | 3404 (3385-3435) | 3145 (3127-3195) |
| sieve (full minus push) | 2610 | 2722 | 2566 |

The sieve phase is level with Rust (1.7% apart): one byte store per slot, no bound check under
`--danger`. The gap is the push phase, and it is the array layout the core follows, not the
boundary: growth zeroes the new tail (`runtime/core/array.c` `msArrayPrepareAdd` through
`msRealloc0`) where Nim's `add` does not (`lib/system/seqs_v2.nim` `prepareSeqAddUninit` and `add`,
at 15dd34468); the capacity lives in the payload header and is tested with its flag on every push
(`cap and not strlitFlag`); and growth is x2 up to 32767 elements, then x1.5
(`lib/system/strs_v2.nim` `resize`), against Rust's capacity in a local and x2 throughout. Growing
without zeroing the tail was tried and not kept: it recovered 69 of the 180 us of push but the
full row came out 1.4% slower (its sieve phase slower, not explained). The full row is 6.8% behind
Rust on rtx; on m1m the bench row reads 12% behind wasm-bindgen on Node (2026-11-30 table of
`src/bench/wasmBoundary/baseline.md`), which was not re-measured by phase. So `primes 2M` on Node
stays in `accept.mjs` `PARKED`: the row measures wasm code the reference's layout decides, and it
prints `unpark it` if it ever meets the bar. Not measured: the same loop from Nim through
Emscripten; the phases on m1m. Presized, the wasm half ran 4.45 ms against 5.85 ms with `push`
(the 2026-11-03 note above).

A counted loop over a class's `Vec` field against the same loop over a `Span` of it, traced
2026-12-01 on rtx (x86_64, Node 24.1.0, emcc 5.0.5, compiler `ebd3d53b875`, 9 interleaved runs of
5-round medians, us per call, 1000 float32 held in a `Handle<VecBox<float32>>`):

| build | `b.items[i] = b.items[i] * k` | `const xs = b.items as Span<float32>`, then `xs[i] = xs[i] * k` |
|---|---|---|
| mixed (Node) | 0.307 (0.302-0.318) | 0.052 (0.052-0.066) |
| native C `--danger` | 0.383 (0.377-0.442) | 0.383 (0.378-0.442) |

On m1m the mixed pair read 0.635-0.638 against 0.12 (2026-11-08, three runs). The field loop reads
`b->items.len` and `b->items.p` on every iteration (`msArrayAccessUnchecked`,
`runtime/core/system.h`), the span loop reads both once before the loop. Reading the length each
time is what `i < b.items.length` means; reading the pointer each time is what Nim emits too
(`compiler/ccgexprs.nim` `genSeqElem`, `compiler/ccgstmts.nim` `genWhileStmt`, at 15dd34468), and
both compilers pass `-fno-strict-aliasing` (`src/compiler/cc.ms`; Nim's `config/nim.cfg`), so the
float store may alias either load and the C compiler hoists neither. Every program keeps its
result, so this is no divergence; hoisting the loads would be a loop pass the reference does not
have. An author who needs the fast form takes the `Span` once, as `benchWasm.ms` `scaleBox` does so
that its row measures the boundary. Not verified: the wasm disassembly (that the span loop is the
vectorized one is inferred from the 6x), a plain `class Box` without the `Handle`, Chrome.

Earlier transport probe, 2026-10-04 (hand-written Emscripten module, Node 24.18 and Chromium 154):
JS → wasm → JS → wasm re-entry, exact i64 and float32 negative zero, `externref` identity, a
cached memory view detached by growth to 32 MiB, and `TextEncoder` losing a lone surrogate, which
is why strings use the WTF-8 codec instead.

## References consulted

The standard compiler checkout was `dcec8e1cd1a33b3dfa6a9fa38784d0c9195b6aca`:
`compiler/main.nim` `commandCompileToC`/`commandCompileToJS`, `lib/system/platforms.nim`
`CpuPlatform`, the Emscripten branch in `lib/system/osalloc.nim`, and the backend guard in
`lib/js/jsffi.nim`. These are separate whole-program backend paths, not a mixed-program
partitioner.

- [wasm-bindgen design](https://wasm-bindgen.github.io/wasm-bindgen/contributing/design/index.html),
  [closure lifetime](https://wasm-bindgen.github.io/wasm-bindgen/reference/passing-rust-closures-to-js.html):
  generated typed adapters and distinct borrowed/retained lifetimes.
- [wasm-bindgen "JS objects in Rust"](https://wasm-bindgen.github.io/wasm-bindgen/contributing/design/js-objects-in-rust.html):
  a JS value Rust keeps is an owned slot of a slab freed when the `JsValue` drops, the prior art
  for kept callbacks (read 2026-11-09). `Closure` is the other direction, a Rust closure handed to JS.
  Nim at 15dd34468: `compiler/liftdestructors.nim` `atomicClosureOp` and `lib/system/arc.nim`
  `nimDestroyAndDispose`, the environment destroy the release rides on.
- [Emscripten interaction](https://emscripten.org/docs/porting/connecting_cpp_and_javascript/Interacting-with-code.html),
  [Embind](https://emscripten.org/docs/porting/connecting_cpp_and_javascript/embind.html):
  import/export transport, explicit deletion, finalizer limitations, unsafe borrowed views.
- [WIT resources](https://component-model.bytecodealliance.org/design/wit.html#resources):
  own/borrow/drop vocabulary; no Component Model compatibility is claimed.
- [neon-bindings JsBox](https://docs.rs/neon/latest/neon/types/struct.JsBox.html): GC-owned native
  storage, the contrast to the explicit release here; N-API is not a browser transport.
- [AssemblyScript host bindings](https://www.assemblyscript.org/compiler.html#host-bindings),
  [Kotlin/Wasm JS interop](https://kotlinlang.org/docs/wasm-js-interop.html): copied strings and
  arrays, opaque reference-counted objects.
