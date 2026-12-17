# Raiser VM — design & status

Raiser is MetaScript's statically typed bytecode VM. It covers what the C backend (shipping native binaries) and the JS backend (browser, edge) cannot: evaluation inside the compiler, and runs that need no C toolchain. The rules a session editing the code must hold are in [`src/raiser/CLAUDE.md`](../src/raiser/CLAUDE.md) (the VM) and [`src/codegen/raiser/CLAUDE.md`](../src/codegen/raiser/CLAUDE.md) (AST → bytecode); the VM's place in the pipeline and the `CallHost` mechanism are in [`PIPELINE.md`](PIPELINE.md).

## Roles

| # | Role | State |
|---|---|---|
| 1 | Comptime engine: `@comptime` blocks and macros during compilation | in use |
| 2 | IDE eval loop: long-running runtime for inline eval and hot redefinition | not built |
| 3 | Embeddable scripting / sandboxed eval | the `context.ms` API, wrapped for embedders by `src/embed/index.ms` (`examples/embedGameLoop/host.ms` is its consumer) |
| 4 | Game-logic scripting on a client that cannot ship native code: the Lua / AngelScript niche, logic above the render loop, not the loop | not built |

`msc run --target=raiser <file>` also runs whole checked programs, multi-module, for tooling. The measured consumer is the Ion project generator: a typed manifest resolves a graph, emits an Xcode project, builds an app and runs its window smoke with no native manifest-evaluation fallback (not re-run here).

Non-goals: a JIT, competing with browser engines, a 60 fps render loop, a large stdlib of its own. The thesis is that a dynamic-language JIT exists mostly to infer types at runtime; MetaScript types are resolved at compile time, so `int32 + int32` is already a typed opcode and an interpreter can close much of the gap without one.

## Memory model

Lifecycle decisions are placed before bytecode generation: `lowerForRaiser` runs
`transformForRaiser` then `analyzeForRaiser` in `src/codegen/raiser/rgen.ms`; that calls
`analyzeProgram` with the Raiser backend enabled. This is a source-traced phase boundary,
not an optional VM-intrinsic `gcMode = "orc"`/arena policy.

Why preserve placement? Deterministic cleanup is language behavior. An evaluator must not
silently defer the source's lifetime decisions to a different collector merely because it
uses a different representation. A long-lived embedding also cannot assume that a growing
arena is bounded or that resetting it preserves values held across ticks.

The memory, typed string/array storage, heaps, placed counts and registered-root cycle
collector are owned by the symbols listed in [`src/raiser/CLAUDE.md`](../src/raiser/CLAUDE.md).
Trace those owners for a representation change rather than copying heap fields here.
[Advanced contracts](CONTRACTS.md) separates a source trace from runtime/lifetime proof.

Module state, closure captures and future results are different lifetime/provenance domains;
copying one does not imply cloning the others. Their current crossing/representation owners
are `copyGraph` and the strand/future paths in `src/raiser/value.ms` and `vm.ms`.
The dated location matrix below records its observed cases, not a fresh certificate for the
current heap-transfer or global-slot implementation.

Location captures and future results were checked on 2026-10-04, source tree
`de24e7b64206d38fb57f76d36cf1a3c3086b3b9a`: `msc run
src/test/corpus/programs/pointerLocationTransfer.ms`, also with `--gc=orc`,
`--target=js` and `--target=raiser`, print
`location-transfer 42 parent field true | 42 parent field global | 41`.
The matrix covers an element through a slice, a string register, a string field,
a global, repeated addresses of one slot, and a plain struct across suspension.
Before the fix, a captured element location crashed at heap transfer and a
captured string register read `nil`; C also destroyed the local storage at the
first suspension. The frame lifetime decision lives in
`localsOutlivingSuspension` (`src/transform/lowering/generatorLower.ms`), shared
by the iterator and async builders; that measurement does not certify subsequent heap/placement changes.
These probes do not establish safety for a raw pointer escaping its source's
scope or surviving storage growth.

## std access — three tiers, scoped per role

| Tier | What | Admission |
|---|---|---|
| 0 | VM opcode | not expressible in MS: string identity / length / index, array index / length / push / set-length, arithmetic. A std operation becomes an opcode for representation, never for speed; how an instruction codegen already emits is encoded (an immediate operand, a field slot index, a compare fused with its branch) is chosen for speed |
| 1 | Host bridge (`CallHost`, `src/raiser/hostTable.ms`) | needs host state or representation: fs, process, env, string ↔ bytes. Needs a written reason |
| 2 | Portable MS (`std/core/string/shared.ms`, `std/core/array/index.rms`) | everything derivable; shared with the C and JS backends |

The bridge table is compiler-side, so Tier 1 exists only where a host compiler does: roles 1 and 2. Roles 3 and 4 get whatever minimal surface the embedder supplies, so their stdlib has to come from Tier 2. Answering "Raiser needs X" with "add a bridge" is a role-1-only answer. Comptime runs a std routine of a `.cms` module through that module's `.rms` tier when one declares it, and a tier that lacks the routine refuses the call rather than falling back to the C body (`raiserTierOf`, `src/codegen/raiser/eval.ms`).

A reached call the Raiser cannot run is a compile error at the call, naming the routine, its module, the reason and the backends whose tier declares it (`src/module/tiers.ms`). The import refuses a module with no Raiser tier (loader) and a name its `.rms` tier lacks (checker); codegen refuses an extern with no bridge, and moves the refusal of a std body it compiles on demand to the outermost call into std. A queued codegen error in the program's own code stops the build, as a C codegen error does; inside a std body it stays a `raiser warning` plus a `Trap`, because a demanded std body can hold a site its run never reaches. Measured 2026-12-07 on a candidate of `wt/raiser-speed-lane-failloud` (rtx, handoff `raiserRunFailures`): an unreached pointer index in the program ran and printed `ran` on the installed msc, and on the candidate exits non-zero with the error on stderr and nothing on stdout. A body nothing calls is never compiled, so its unbridged externs cost nothing. Measured 2026-11-03 on a candidate of `wt/rs-raiser-tier-diagnostic` (Linux):

| Probe | Output |
|---|---|
| `run --target=raiser`, `import { blake2bSync } from "std/crypto/blake2b"` | `error: 'blake2bSync' from 'std/crypto/blake2b' cannot run on the Raiser: the module has no Raiser tier; it runs on C and JS` at the import line |
| `run --target=raiser`, `import { cpus } from "std/os"` | `error: 'cpus' from 'std/os' cannot run on the Raiser: its Raiser tier does not declare it; it runs on C` at 1:10 |
| `run --target=raiser`, a call to `extern function msOsHostname(): string` | `raiser error: … 'msOsHostname' cannot run on the Raiser: no host bridge for 'msOsHostname' at 3:13`, nothing printed |
| `run --target=c`, a macro calling `cpus()` | `error: Macro 'probe' body: 'cpus' from 'std/os' cannot run on the Raiser: no host bridge for 'sysctlbyname' (and 5 more); it runs on C` at the `cpus()` call on macOS (m1m, 2026-11-19); the bridge it names is the platform's first C call, `'RegOpenKeyExA' (and 17 more)` on Windows (d87), `'fopen' (and 7 more)` on Linux (rtx) |
| `run --target=c`, a macro calling `utf8String` of `std/core/string/bytes` | `… the Raiser tier of std/core/string/bytes does not declare 'utf8String'; it runs on C` at the call |

Not verified: Windows and macOS hosts, and a std routine whose tier is a shared `.ms` (the message then names C and JS from the file alone).

`String(value)` uses the same checked text-conversion contract on every backend:
the receiver's declared `toString` wins; a value payload otherwise calls the
portable std dump. `msStringFromValue` remains the primitive/value bridge, not
an object-dump fallback. On tree `0a2647053b60d7a5609baf31450c85c691d0d465`
(2026-10-04), the missing Raiser declaration tag previously printed an empty
string for a struct/class; the corrected declaration printed `label:hot` and
`name:node 7 true raw`. The existing `stdValueDump` consumer also matched C/ORC/JS
for direct `String`, method and interpolation forms; engine tier: 315/315.
Host errors distinguish recoverable exceptions from fatal runtime checks (`hostRegistry.ms` `raiseFromHost`, `vm.ms` `vmHandleCallHost`). A failed union-member check is fatal: guest `catch` and `finally` cannot resume execution after an invalid read. Recoverable host errors still unwind normally.

Measured 2026-10-07 on `wt/danger-bound-checks`: `./msc.final run --target=<c|js|raiser> src/test/corpus/programs/asTaggedUnionInTryStops.ms` and `asTaggedMaybeInTryStops.ms` each exit 1 after `before 3` and `before 7`, respectively; neither prints `caught` or `after`. The old Raiser candidate printed both. Both member diagnostics now match across C/JS/Raiser. `./msc.fatal test src/raiser/vm.ms --tests-in-dir` passes 186 tests, including a fatal host error followed by a recoverable one that prints `host failure` and `finally`. This does not verify value-named union conversions such as `Point | string`.

## Embedding — host routines

An embedder (`src/embed/index.ms`) implements a function a script declares as `extern function f(…): T from "<nativeName>"` in one of two forms:

| Form | Signature | Use it for |
|---|---|---|
| `implementRoutineInPlace(nativeName, impl)` | `impl(call: HostCall): void` reads its arguments with `hostArgInt`, `hostArgFloat`, `hostArgBool`, `hostArgString` (`hostArgCount`, `hostArg` for any value) and writes its result with `hostReturnInt`, `hostReturnFloat`, `hostReturnBool`, `hostReturnString` (`hostReturn` for any value) | numbers, booleans and strings: the arguments are read in the caller's registers and the result is written in place, the shape of std's own in-place bridges |
| `implementRoutine(nativeName, impl)` | `impl(call: HostCall, args: RaiserValue[]): RaiserValue` | structs, arrays and nested values, through `unboxValue(call, v)` / `boxValue(call, v)` (a deep copy) |

In both forms a `throw` inside `impl` raises into the script's `catch`; uncaught, it comes back to the host as `Result.err` of `callRoutine`. An in-place routine must not call back into the VM (`callRoutine`), because the registers it reads would move; the VM stops the run with an internal error (`src/raiser/vm.ms` test "an in-place host call that runs the VM again is refused").

A saved program runs its module bodies inside the load, so the routines it calls are handed to the load: `loadProgram(bytes, system, printSink, routines)` and `spawnProgram(interp, printSink, routines)` take a `HostRoutine[]`, each `{ name, signature, routine }` with a `routine` of the boxed form above.

- The list belongs to that interpreter: `reloadProgram` and `reloadProgramInPlace` keep it, another load does not see it, and a spawned interpreter starts from its own list, because a routine may close over the guest it was made for.
- The program records the signature its `extern` declares, and the load or spawn refuses by name a routine that is missing, was given another signature or was given `""`. An extern that std declares, or one that names a bridge the compile holds, records none, so the run names a missing one when it calls it.
- The table of a loaded program holds the runtime bridges and that list; the bridges only a macro uses join it when the interpreter compiles.

Pins: `src/embed/index.ms` ("a saved program's module body calls the routine its own load was given…" and the tests after it) and `src/test/handoff/raiserSharedProgram.ms`.

Per call, measured 2026-11-04 on rtx (Linux x86_64, Ryzen 9 9950X), one run of `examples/embedGameLoop/host.ms` built `--danger`: a script loop of 10⁶ iterations of `acc = f(acc + 2.0)` where `f` is `Math.sqrt`, in ns per iteration:

| `f` | ns |
|---|---|
| std's in-place bridge (`Math.sqrt`) | 28.4 |
| `implementRoutineInPlace` doing `Math.sqrt` | 28.2 |
| `implementRoutine` doing `Math.sqrt` | 34.1 |
| the same loop compiled to C | 4.5 |

## Embedding — many VMs of one program

`spawnProgram` (`src/embed/index.ms`) starts another VM of a loaded program that shares its decoded module, artifact and registry; `closeInterpreter` takes one out. The shape is Dart's isolate group: program structure shared; globals, heaps, host routines and printed output per interpreter; and one in-place reload reaching every VM of the program, each printing to its own interpreter (pins: `src/test/handoff/raiserSharedProgram.ms`).

Measured 2026-12-11 on rtx (Linux x86_64), host built `--release --lto=off` from main `6595eeb2d3db` plus this API, a std-only program whose artifact is 1239 KiB, one process per run, growth of `VmRSS` (probe kept outside the repo at `~/metascript/.scratch/raiser-vm-probe/`):

| 50 VMs through | RSS growth | per added VM | load per VM |
|---|---|---|---|
| `loadProgram` | +1016 MiB | 20.8 MiB | 36 ms |
| `spawnProgram` (the first VM is a load) | +31 MiB | 0.16 MiB | 2.2 ms |

Of `loadProgram`'s ~20 MiB, about 6.5 MiB is the decoded module (a run keeping only the module grew 6.5 MiB per VM) and the rest the artifact and registry each VM kept for its reloads.

Not covered: VMs on different threads (the host registry's active routines and heaps are module globals in `src/raiser/hostRegistry.ms`), and two different programs sharing their identical std and library chunks, such as Alloium's App and Pages guests, which still decode one copy each.

## The program's own C

`msc run --target=raiser` runs a program that calls its own C, through a header import (`import { f } from "./x.h"` with its companion `x.c`) or an `extern function` of an `@include`d header: codegen records each such extern a reached call names (a module outside std, a native name that is a C identifier), `src/codegen/raiser/nativeBridge.ms` writes one C bridge per extern and the `msRaiserBridges` table (ABI: `runtime/raiser/bridge.h`), and `compileRaiser` builds them with every `@compile` source of the program into `<cache>/raiser-native/<hash>.so` at `-O2`, loads it and registers each bridge as an in-place host function by its native name. The call site then resolves it like any std bridge. A bridge carries integers, enums, booleans and floats both ways and a `cstring` argument (a copy valid until the call returns, the C backend's contract); a pointer, struct, span, function or `cstring` result is refused at the call naming the parameter. An embedder registers no bridges this way: `evalModule` still refuses an extern with no registered routine.

Per call, measured 2026-11-04 on an Apple M3 Max (load 12 at start), `src/bench/run.sh raiser 3` with a `--danger --cc=clang` candidate, µs per 1000 iterations of `acc = f(acc + 2.0)`:

| `f` | raiser | c | luajit-joff | luajit-jon |
|---|---|---|---|---|
| `Math.sqrt`, std's in-place bridge | 22.9 | 4.23 | 8.19 | 4.26 |
| `benchNativeSqrt` of the program's own C, generated bridge (LuaJIT: `ffi.C.sqrt`) | 25.8 | 4.23 | 27.1 | 4.30 |

## Native code at the boundary, against the reference VM

Read 2026-11-08 against Nim `15dd34468`. Its code generator picks a call's tier by the callee: a memory builtin by name
(alloc, copyMem, incRef/decRef, seq payload copy, `compiler/vmgen.nim:75-97`); an `importc` routine through libffi with a
call-site record built once (`compiler/vmgen.nim:1991-2021`, `compiler/vmffi.nim:158`); a callback for any routine whose
qualified name is registered, a generic instance found by its generic's name (`compiler/vmgen.nim:1804-1828`); bytecode
otherwise. A callback gets the address of its argument slots and of its result slot (`compiler/vmhooks.nim:28`), and
values sit in VM memory laid out as the C backend lays them out (`compiler/vmlayout.nim:10-24`), so neither a callback
nor a foreign call packs or unpacks a scalar or a string. Its VM memory has its own allocator (`compiler/vmmem.nim`), so
native code never grows a container the VM owns.

Where the Raiser stands against that, on main `25e95678cd3`:

| Part | Reference | Raiser |
|---|---|---|
| which routines can run native | any routine, by qualified name | only an `extern` with a bridge in `hostTable.ms` |
| cost of one native call | the callback call itself | an in-place bridge that spawns no child, once its site has resolved it and outside restricted mode, is called from the dispatch loop and reads only the VM it is handed; then one load checks for a raise. On rtx (load 11–14), us per 1000 calls before and after: Math.sqrt 22.5 to 10.7 (LuaJIT `-joff` 9.6), user C sqrt 25.6 to 13.7. A boxed bridge still goes through `vmHandleCallHost`, which publishes the host heaps and saves floor and suspended runs (not measured alone) |
| program's own C | argument slots handed to libffi, a string by its data pointer, every scalar kind and pointers | a generated C bridge (no per-call libffi setup), each argument copied into a word array, a `cstring` copied twice (`runtime/raiser/bridge.h`), integers, floats and text only |
| value layout | the C backend's | the same for strings and for the `{len, p}` head of a scalar array; object cells give each field an 8-byte slot behind a tagged handle; structs are heap cells (NIM-REF CT-47) |

A prototype on that main (not landed) bound a call to `Map_get` / `Map_set` of `Map<int64, int64>` at link time to the
std `Map<int64, int64>` that msc itself is compiled with: one opcode reads the arguments in the caller's slots and
writes the result in place, and the native map hangs off the VM object. Two runs on rtx, us per 1000 operations, before
and after: Map set 317 and 327 to 13.7 and 14.6 (LuaJIT `-joff` 11.5), Map get 245 and 270 to 43 and 44 (`-joff` 14.5),
same output as the C backend on a probe of get, overwrite, missing keys and two maps. The set loop then runs 6
instructions per iteration with the native call; the get loop runs 13, five of them the packed `int64 | null` result
(ZeroN, MoveN, LoadFrame), which take the slow arm. Not verified: any other Map operation, other key or value types,
freeing a native map.

## Execution budget

The VM stops after `loopLimit` backward jumps (default 10M):

```
raiser runtime error: interpretation requires too many iterations (limit 10000000); if you are sure this is not a bug in your code, raise it with --max-vm-iterations=<n>
```

A 20M-iteration loop fails with that message and prints `20000000` with `--max-vm-iterations=30000000`. The unit is back-edges because a per-instruction budget taxes Tier-2 std by the length of its loop bodies. On 2026-09-04 an identical comptime `startsWith` folded at N = 450k through a host bridge and died at N = 35k as pure MS, which made "foldable" depend on which tier supplied a function (not re-run here).

## Historical observations on `--target=raiser`

This table is a dated ledger, not a current feature blacklist. Its negative cells must be
reproduced on the relevant binary before being treated as present limits. The new documentation
checks in [CONTRACTS.md](CONTRACTS.md#bounded-findings-not-new-features) exercised async rejection,
byte detachment/view reads and array aliasing on C/JS/Raiser; they did not recertify this table.

Measured 2026-09-19 with `msc` v0.2.55 (`~/.metascript/BUILD` `bce99dbf`), each probe also run on `--target=c` as control:

| Probe | Raiser | C |
|---|---|---|
| functions, `for..of`, interface, `match` + enum, `Result` + `try`, class + `new` + field initializer + method, closure capture, generic function | all correct in one program | same |
| struct copy on assignment, array shared by reference, module-level `let` mutated by a function | `1 9 3 3 2` | same |
| `spawn(() => …)` then `await` | `1 5 2 3 42`: the worker runs when the reader parks | same |
| `spawn(namedFunction)` | `spawn expects a closure`, rc 1 | correct |
| try/catch across a call, `return` inside try/finally, `throw "s"` | correct | correct |
| try/finally nested in a try/catch of the same frame | finally runs twice, outer catch lost, rc 0 | correct |
| the same nesting with the inner try in a called function | correct | correct |
| throw in a strand, reader catches and reads `e.message` | `expected an object, got value kind String`, rc 1: the failure crosses as a string | correct |
| throw in a strand, reader catches without reading it | correct | correct |
| discarded `spawn` | rejected by the checker (affine rule), so the orphan-rejection path is reachable only from VM tests | same |
| `process.exit(3)` | prints up to the call, rc 3 | — |
| array index out of bounds | `raiser runtime error: array index out of bounds: 99 (length 3)`, rc 1 | — |
| uncaught `throw` at top level | `unhandled exception: [object]`, rc 1 | — |
| `"42".parseInt()`, `parseFloat`, `fromCodePoint` | `43 1.5 A` | same |
| `substring` | unbridged: warning, then `Unknown host function` | correct |
| `sleepAsync` | correct: a timer queue parks the strand and wakes it in deadline order (measured 2026-10-04, `a b done 2`) | same |
| `Promise.all` | unbridged: `msPromiseAll` (measured 2026-10-04) | correct |
| `new Set<int32>()` then `add` | `true 1` (measured 2026-10-06, stage-2 build of `f0c36575a`) | same |
| for-of over a `Map` (`[k, v]` and keys), a `Set`, a `HashMap`, a `HashSet` and a user `function*` (break, continue, finally, closure capture) | same output as C (measured 2026-10-06, `f0c36575a`): the generators run as the state machine C runs | correct |
| `instanceof` over a subclass chain, a nullable, an `unknown`, a caught exception | same output as C (measured 2026-10-06, `f0c36575a`) | correct |
| a checked `as` to a class the object is not | `raiser runtime error: invalid object conversion: DomNode is not NativeNode`, rc 1 (measured 2026-10-06, `f0c36575a`) | `Error: invalid object conversion: …`, rc 1 |
| `msc run --target=raiser src/index.ms` (the whole compiler) | 16 type errors before codegen: `Undefined variable 'fetch'` ×14, `'Buffer'` ×1, `byteLength` arity ×1 | — |

The three wrong results on strands and exceptions have compiler inbox cards dated 2026-09-19. Codegen-side gaps (`static`, a string index) are listed in `src/codegen/raiser/CLAUDE.md`; `ref`/`out` locations are covered by the newer pointer probes above.

Function-local `static const`/`static let` is a different storage class: on macOS at tree `5c819c80f0f50530aea42639fe142091a8ce0d10`, `./msc-n2s-rebase-hcr run --target=raiser src/test/corpus/programs/255-staticStorage.ms` printed `static-storage PASS` (one RC string initializer, repeated reads, same-spelled sites and per-call `let`). Class static fields and the other status rows were not re-run at that tree; corpus `949-staticIntLiteralExact.ms` retains its separate Raiser exclusion.

Earlier test lanes: `msc test src/raiser/value.ms` 333/333, `src/raiser/vm.ms` 519/519, `src/codegen/raiser/eval.ms` 2449/2449 (each count includes the file's dependencies). These counts were not re-run at tree `5c819c80f0f50530aea42639fe142091a8ce0d10`.

## Performance

The VM runs inside `msc`, so its speed follows how `msc` was built: a `--danger` build drops the VM's `when (mode != "danger")` checks and compiles at `-O3`. `tools/syncLocalBinary.ms` installs only a `--danger` build. The run flag `msc run --target=raiser --danger` sets the program's own `mode` and nothing in the VM. Measured 2026-10-22 on the installed msc (`ae54a85be`), instructions retired without and with the flag: fib bench 5.95e9 and 5.91e9, field bench 9.38e9 and 9.35e9.

Measured 2026-10-22 on macOS arm64, one run each at load 45–90: the public release v0.3.3 (`install.sh`, published 2026-10-14, before the speed work) against `main` `f5d89ee4e` built `--danger --cc=clang`. Command: `msc run --target=raiser --max-vm-iterations=2000000000 <bench>.ms`, benches tw1–tw6 kept outside the repo in the machine-local `paper/raiser-speed-handoff/bench/`. "VM ms" is what each program times with `performance.now()` around its loop. "Instructions" is the whole process, compile included (about 2.3e9 on `f5d89ee4e`), from `/usr/bin/time -l`, and does not depend on load. Every pair printed the same result.

| bench | VM ms v0.3.3 | VM ms `f5d89ee4e` | VM speed-up | instructions v0.3.3 | instructions `f5d89ee4e` | ratio |
|---|---|---|---|---|---|---|
| tw1 loop 5e7 | 35845 | 525 | 68× | 283.8e9 | 7.65e9 | 37× |
| tw2 fib(34) | 14497 | 380 | 38× | 123.4e9 | 5.82e9 | 21× |
| tw4 field loop 2e7 | 34625 | 517 | 67× | 209.8e9 | 9.61e9 | 22× |
| tw5 `new` + virtual call | 15584 | 507 | 31× | 97.4e9 | 6.82e9 | 14× |
| tw6 closure call | 34413 | 726 | 47× | 240.0e9 | 11.21e9 | 21× |

The instruction ratio is lower than the VM ratio because it includes the compile, which the work did not speed up. Not measured here: repeated runs on an idle machine, and LuaJIT on this load.

## Bytecode

Codegen builds `RaiserInstruction` records `{ op, a, b, c, line }`; ABx and Ax are views over them: `Bx = b·256 + c`, `Ax` = signed 24 bits over `a`, `b`, `c`. `createRaiserFunction` packs each record once into an `int64` word (`op` in bits 0–7, then `a`, `b`, `c` in 16 bits each) and the VM reads only the packed words; `assertPacked` refuses a function whose `code` changed after creation. The source line and the `LoadField` / `StoreField` inline cache (field index, `-1` = miss) sit in side tables `lines` and `fieldCache`, one entry per instruction.

`RaiserOpcode` (`bytecode.ms`) has more members than this table lists; it names the families it was written for, not every member:

| Family | Opcodes |
|---|---|
| memory | LoadConst, Move, LoadNil |
| i64 | AddI64, SubI64, MulI64, DivI64, ModI64, NegI64; BeqI64 … BgeI64 (compare-and-skip) |
| f64 | AddF64, SubF64, MulF64, DivF64, NegF64; BeqF64 … BgeF64 |
| bitwise | BitAnd, BitOr, BitXor, BitNot, ShiftLeft, ShiftRight, ShiftRightU |
| control | Jump, Call, CallIndirect, Ret, Halt, Print |
| array | NewArray, LoadIndex, StoreIndex, ArrayLen, ArrayPush, ArraySetLen (truncate or nil-extend: the heap's only shrink) |
| object | NewObject (with the class it is made with), LoadField, StoreField, InstanceOf, ObjConv (a failed checked conversion is fatal, as on C) |
| string | ConcatStr, EqStr, NeStr, LtStr, LeStr, StrLen, StrByteLen, StrCharAt, StrSlice |
| host, nil | CallHost, IsNil |
| strands | Yield, Spawn, Await |
| exceptions | Try, Catch, Finally, FinallyEnd, Throw |
| diagnostics, conversion | Trap, NarrowU, SignExtend, Conv |
| tooling runtime | CopyValue, LoadGlobal, StoreGlobal |

Exceptions follow a safepoint model. `Try` pushes a safepoint. `Catch` is never executed: the unwinder reads its operands (the register to bind, the end of the guarded block). `Finally` pops the safepoint on the normal path. `FinallyEnd` resumes whatever the finally interrupted: the `Throw` still unwinding or the `Ret` still returning. Codegen emits a `Finally` for every `try`, with or without a finally clause, and the catch body jumps past it because the unwinder already popped that safepoint. The surface has one untyped catch clause, so there is no chain of typed handlers.

## Not built

A grep over `src/raiser`, `src/codegen/raiser`, `src/compiler/meta` finds no `Call0`–`Call4` arity-specialized call, no `CallExtern` opcode (a native function of the program is reached through `CallHost` and its generated bridge, §The program's own C), and no IDE eval protocol (`evalForm`, watch opcode); a binary bytecode file format was not searched for. The dispatch loop in `vm.ms` is one `switch` marked `@computedGoto`, which the C backend emits as a table of label addresses.

## Out of scope

| Feature | Why |
|---|---|
| JIT | static types close most of the gap without one |
| tracing GC | breaks destruction parity with C; long-lived roles use ORC |
| threads, sockets, regex | use the C or JS backend |
| file I/O for roles 2–4 | role 1 has fs through Tier 1; the other roles get what the embedder supplies |
| 60 fps render loop | needs a JIT; role 4 is the logic layer above it |

## Probing Raiser

- `msc` loads std and runtime from beside its own binary: editing `std/` in a checkout changes nothing for the installed `msc` (warnings name `~/.metascript/versions/<commit>/std/…`). Probe a std edit with a binary whose root holds the edited std.
- `cmdRunRaiser` prints the program's output only after the VM stops, so a hang shows nothing at all. Run under `timeout`.
- Run the same probe on `--target=c` before blaming Raiser: the prelude is target-agnostic, so a hole in a `.rms` surface breaks unrelated programs with errors that point into `std/`.

## Not verified here

- The Ion generator consumer and the 2026-09-04 `startsWith` budget measurement were not re-run.
- ORC was not exercised by a cycle-collecting probe here; only the code paths were read (`orc.ms`, the `gcMode` gates in `vm.ms`).
- `bytecode.ms` comments still say "32-bit instructions" and justify appending opcodes at the end of the enum by a `vm_dispatch.c` that hardcodes their numbers; `grep -rn vm_dispatch src` finds only that comment, and the packed word is 64 bits. Opcodes are still appended at the end by convention.
