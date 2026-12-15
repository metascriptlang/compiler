# Bare Metal / Freestanding Mode

Zig-inspired memory model for MetaScript targeting constrained environments (Solana/SBPF, WASM, embedded, kernel modules). Two orthogonal flags control memory management and platform target independently.

## Two Orthogonal Axes

### `--mm=` (Memory Management)

| Flag | Allocator | RC | Free | Use Case |
|------|-----------|-----|------|----------|
| `--mm=drc` | malloc | ARC + cycle collector (linked when a type of the program can form a cycle) | Yes (scope exit; cycles at collection) | **Default** |
| `--mm=none` | malloc | None | Never | Debug, leak testing |
| `--mm=manual` | hosted target: the runtime of `--mm=none` (malloc, type info, `instanceof`, checked conversions, error text). `--os=bare`, `--os=solana`: a static arena and a trap-only runtime | None | defer / manual free | Libraries, freestanding targets |

`--gc=` is refused with an error that names `--mm`; no flag turns the cycle collector off. Whether
a program links it (`msRegisterCycle` in the symbol table), rtx, Linux x86-64, `--danger`, a
candidate of tree `d85d9c39e350`, `.text` bytes in brackets:

| program | `--mm=drc` | `--mm=none` | `--mm=manual` before 2026-12-09 |
|---|---|---|---|
| `console.log("hello")` | no (3,662) | no (3,662) | no (3,456) |
| a `Map<string, int32>` and a `Set<int32>` | no (22,198) | no (21,163) | no (18,797) |
| two classes, one holding an array of the other | no (16,444) | no (16,104) | no (15,405) |
| a class with a `next: Node \| null` field, two instances pointing at each other | yes (22,109) | yes (21,576) | no (13,437) |
| an `async` function awaiting a `setTimeout` promise | yes (37,836) | yes (36,735), and the program prints nothing | refused at build: no async under the freestanding runtime |

Before this candidate the Map/Set program linked the collector at `--mm=none` (26,619 B): a
failed constructor released its object through the cyclic release. At `--mm=none` a cyclic type
still brings the collector in through its type hooks, which nothing calls there. The async
program exits 139 on macOS arm64 at `--mm=none`:
inbox card `2026-11-12-async-timer-program-segfaults-at-mm-none.md`. Not measured: macOS and
Windows for this table, `--release` and the default build.
A hosted `--mm=manual` build takes `--mm=none`'s runtime since 2026-12-09 (`memoryModeOnTarget`,
`src/compiler/defines.ms`): it keeps the type info, so `instanceof`, a checked down conversion and a string
or number literal conversion work, and a throw or a failed check prints `Error: ...` and exits 1 as under
`--mm=drc`. Before it, a hosted manual build used the trap-only runtime of the bare targets: those programs
ended in a trap with no text, or did not build. It costs size (`--release` `.text`, rtx, Linux x86-64,
candidate of this change against its parent, `zprobe` programs of the arc):

| program | `--mm=manual` before | `--mm=manual` now (= `--mm=none`) | `--mm=drc` |
|---|---|---|---|
| `console.log("hi")` | 312 | 20,438 | 23,437 |
| a `Map<string, int32>` and a `Set<int32>` | 7,959 | 31,312 | 33,111 |
| string operations (`p13strings`) | 23,431 | 45,254 | 47,216 |
| two classes (`p15classes`) | 1,895 | 32,647 | 34,707 |

The `--danger` figures of the first two rows are 312 -> 21,174 and 7,031 -> 31,824. Async is no longer
refused on a hosted `--mm=manual` build, because the runtime it takes has the dispatcher; a bare or Solana
build still refuses it. `--os=bare` and `--os=solana` keep the trap-only runtime and their bytes did not
move (`bareWasmReuse` wasm 15,692 B, the four Solana guard programs identical).
`--os=bare` defaults to `--mm=drc` like every other target (since 2026-11-06; it implied `manual`
before); `--os=solana` is always `manual` (or `none` when asked), whatever `--mm=` says
(`targetMemoryMode`, `src/compiler/buildConfig.ms`).

### `--os=` (Platform Target)

| Flag | Entry Point | libc | Globals | Mode | Use Case |
|------|-------------|------|---------|------|----------|
| `--os=auto` | `main(argc, argv, env)` | Yes | Yes | Full | Default, desktop |
| `--os=bare` | `main(void)` → `MsMain()` | No | Yes | Freestanding | Embedded, kernel |
| `--os=solana` | `entrypoint(uint8_t*)` | No | No | Contract | Solana/SBPF |
| `--os=wasm` | WASM export | No | No | Contract | NEAR, Cosmos, ICP |
| `--os=emcc` | emcc default | Yes (emcc's) | Yes | Full | Browser WASM via Emscripten |
| `--os=linux` | `main(argc, argv, env)` | Yes | Yes | Full | Cross-compile |
| `--os=macos` | `main(argc, argv, env)` | Yes | Yes | Full | Cross-compile |
| `--os=windows` | `main(argc, argv, env)` | Yes | Yes | Full | Cross-compile |

### Valid Combinations

| | `--mm=drc` | `--mm=none` | `--mm=manual` |
|---|---|---|---|
| `--os=auto` | **Default** | Debug/leak test | Performance, game engines |
| `--os=bare` | **Default**: hooks, cycle collection, frees into the bare heap; async refused (E01) — measured below | Not useful | Opt-in, explicit free only |
| `--os=solana` | Not supported (resolved to manual) | Not useful | Blockchain contract |
| `--os=wasm` | Not supported | Not useful | Blockchain contract |
| `--os=linux/macos/windows` | Cross-compile | Cross debug | Cross manual (the `--mm=none` runtime) |

Key insight: three axes — `--mm` (memory management), `--os` (platform), and **mode** (full / freestanding / contract). Contract mode is triggered by blockchain `--os` targets and means: no mutable globals, no init guards, no TypeInfo, flat DCE'd codegen.

### `--os=emcc` vs `--os=wasm`

Both select `Backend.Wasm` (`src/compiler/compile.ms`) but drive different toolchains:

| | `--os=wasm` | `--os=emcc` |
|---|---|---|
| Compiler / linker | the prepared bundle's clang with `runtime/wasm32-wasi.cfg`, which owns the target; `zig cc -target wasm32-wasi` only under `--cc=zig` (`cliCompileFlags`). A bundle that lacks a target's config refuses the build by name and never reaches for zig (`selectNativeToolchain`; rtx, main `325607447f9`, 2026-11-20, a bundle without the macOS runtime: `error: native toolchain: prepared runtime for macos/arm64 is not installed in …`, and no `~/.metascript/zig` appears). M3 Max, bundle `8d7d908f2630`, msc `1b493b622aca`, 2026-11-13: `hello.ms --os=wasm` compiles with triple `wasm32-unknown-wasip1`, 40,110 bytes, and prints `matrix-hello 42` under wasmtime | `emcc` (`compile.ms:931-934`) |
| Output | `.wasm` | **`.js` + `.wasm` pair** — suffix forced at `compile.ms:949` |
| Link flags | `-Wl,--gc-sections -Wl,--strip-all` | `-sWASM=1 -sALLOW_MEMORY_GROWTH=1` (`cc.ms:363-367`) |

### Standalone / custom-host wasm on the emcc path — works today, no compiler change

Verified 2026-08-10. A module for a host that provides its own ABI (SpacetimeDB, wasm component hosts) builds with existing flags:

```bash
msc build mod.ms --os=emcc --app=lib --output=mod.wasm \
  --passL="-sSTANDALONE_WASM=1 --no-entry -sALLOW_MEMORY_GROWTH=0"
```

Why each part is needed, and why no compiler patch is:

- **`--output=x.wasm`** — the `.js` suffix at `compile.ms:949` only applies when `outputPath === ""` (`compile.ms:938`). An explicit `--output` bypasses it, so emcc never runs the jsifier. Without this the jsifier hard-errors `undefined symbol: <name>` on any import it can't resolve to JS glue, including legitimate `import_module` imports from a non-`env` module.
- **`--app=lib`** — sets `noMain` (`compile.ms:1285`), so no POSIX `main` is emitted and `MsMain()` stays exported for the host to drive. Safe on this target specifically: `cliCompileFlags` and `cliLinkFlags` return early for emcc (`cc.ms:318`, `:366`) *before* the `-fPIC` / `-shared` branches that lib mode would otherwise trigger.
- **`--passL="…"`** — appended after the built-ins (`cc.ms:363-367`), so `-sALLOW_MEMORY_GROWTH=0` overrides the hardcoded `=1`. Leaving it at `1` emits an `env.emscripten_notify_memory_growth` import no non-browser host provides.

#### Init chain — and why you should not call `MsMain()`

A native shared library on a desktop target (`--app=lib` on linux, macos, freebsd or windows)
needs none of this: it runs `MsMain`'s body itself when the loader maps it, through a constructor (`DllMain`
on Windows), and a host that also calls `MsMain` runs nothing a second time, because each module
init is guarded and the second `MsMain` registers no module table again. The load-time init
claims no loop thread, so a host that loads on one thread and calls `MsMain` on another is not
aborted: the loop goes to `MsMain`'s thread or to the first thread that opens one. The library's
surface is `<p>MsMain`, `<p>MsDestroyGlobals`, `msDrainAtExit`, `msReportOrphanFailures` and the
author's `@exportName` exports; module inits are not exported, because a library loaded into a
MetaScript executable would bind them to the executable's own copies and leave its std modules
zero. A static library (`--app=staticlib`) has no loader: the host calls `MsMain()`, or
`<p>MsMain()` when it was built with `--main-prefix=<p>`, and may call the entry module's inits,
which stay linkable inside the archive. The rest of this section is the targets whose host owns
the entry (`emcc`, `wasm`, `bare`, `solana`, `ios`, `android`), which get no load-time init: a
mobile host prepares what the top level uses (the JVM, the JNI cache, the loop, the assets) and
then calls `MsMain`, and a loader would run the top level at `dlopen`, before `JNI_OnLoad`. Measured output is in
`docs/PACKAGE.md` §A dynamic library node.

With `--no-entry` nothing calls `main`, so the init chain never runs on its own. Bind it to whatever entry the host does call — for SpacetimeDB, an export matching its `__preinit__*` scan.

**What `MsMain()` actually is** (`src/codegen/c/index.ms`): `MsPreMainInner()` → every **alive module's** `__DatInit000()`; `MsMainInner()` → every alive module's `__Init000()`; then `msTestErrorFlag()`, and `msOrcCollect()` only in a build with the DRC ledger (`-DMS_DRC_LEDGER`), since exit leaves garbage cycles uncollected. It is not "initialize me", it is "initialize the entire program".

`MsMainInner` contains **only** `__Init000()` calls — there is no `main` invocation to suppress. The implicit auto-call of an unreferenced `main` was removed 2026-08-16 (`15df69d`); `genProjectDispatcher` no longer takes `autoCallMain`/`mainRetType`, and a function named `main` is an ordinary function with no special C name. Verified by probe: a program that defines `main` and never calls it prints only its top-level output and exits 0, on both the C and JS lanes. The program body is now whatever the entry module's `__Init000()` runs, so an entry whose top level does nothing still gets init without a body — that part is free, as before.

The expensive part is the module list. `computeAliveSet` (`src/checker/reachability.ms`, called at `compile.ms:1167`) is symbol-level and seeded from the entry path — and it does **not** see code introduced by `@emit`. For a do-nothing entry the alive set is still the whole prelude: 32 modules including `std/meta/node`, `std/serialize/json/*`, `std/core/fetch/*`, `std/core/websocket/*`, `std/net`, `std/crypto`. Rooting `MsMain()` from an exported function retains all of it.

Calling only the entry module's two init functions instead avoids that. They are emitted non-`static` and forward-declared in `_dispatch.c`, so they are directly callable:

```ms
@emit("extern void <mangled>__DatInit000(void);");
@emit("extern void <mangled>__Init000(void);");
@emit("__attribute__((export_name(\"__preinit__50_msinit\"))) void __preinit__50_msinit(void) { <mangled>__DatInit000(); <mangled>__Init000(); }");
```

Read `<mangled>` out of the generated `_dispatch.c` (`out/<mode>/.cache/_dispatch.c`).

**Measured 2026-08-10**, identical module otherwise:

| Entry point rooted | Size |
|---|---:|
| nothing (no init call at all) | 11,874 B |
| entry module's `__DatInit000` + `__Init000` only | **11,894 B** |
| `MsMain()`, entry defines no `main` | 550,519 B |
| `MsMain()`, entry has empty `main` | 550,554 B |
| `MsMain()`, entry `main` calls `console.log` | 555,047 B |

**46× on one line of C.** Note the last two rows: `console.log` costs ~4.5 KB, i.e. essentially none of the 538 KB is the program — it is prelude init.

⚠ **Correctness caveat**: targeted init initializes *only* that module. Any prelude module whose globals you actually touch needs its own `__Init000()` call added. The 11.9 KB figure is the floor for a module that uses nothing; a real module pays for what it uses. This is the same module-level DCE gap Phase 3b describes for Solana — it does not block a wasm build, it just means the init root is all-or-nothing unless you hand-pick.

⚠ **A raise left pending at a module init** is reported and exits 1 inside that `__Init000()`, so the host never resumes (each init ends with `msTestErrorFlag()`, `genModuleInitFns`; HCR images excepted, their engine reads the status). Measured 2026-10-15 on tree `5cb77466d`, macOS `--app=lib` dylibs driven by C hosts: a host calling the entry's `__DatInit000()` + `__Init000()` whose top level throws printed `Error: unhandled exception: solo failed`, exit 1, and not its next line (before: it resumed with `msErr=1` and no report); a host calling `MsMain()` on main → a → b, b throwing, stopped at b's error (before: a's and main's top levels ran on zero-valued exports and the last error was reported).

#### Two other costs

1. **WASI imports appear and must be shimmed.** Rooting the runtime pulls `wasi_snapshot_preview1.{proc_exit, fd_close, fd_write, fd_seek}`. Defining `__wasi_*` in a `@compile`-ed `.c` resolves them internally and the imports disappear — verified, back to exactly the host imports you declared. Same strategy as `spacetimedb-bindings-cpp/src/abi/wasi_shims.cpp` (~190 LOC, nearly all stubs returning success; `fd_write` forwards to the host log).
2. **`-sJSPI` is linked when a runtime sleep, timer or owed-operation entry is reachable after DCE** (`msSleepMs`, `msSleepAsync`, `msSetTimeout`, `msSetInterval`, `msIoOpsAdd`, matched by the C name of a live extern), and nothing else is: a wait from sync code suspends the wasm stack only through a sleep, a pending timer or an operation the browser still owes (a std/core/websocket or `fetch` call, which counts itself in `msIoOpsAdd` until the browser's callback settles it), because `spawn` runs inline on emcc. The compiler itself links JSPI, because its Raiser VM sleeps until its next timer. A JSPI build does not load in a host without JSPI (Chrome/Edge 137, Firefox 153, Safari 27 and later have it; node 24.1 needs `--experimental-wasm-jspi`). Measured 2026-10-18 by `src/test/nativeBuildBoundary.ms` group `emcc-jspi`: an awaited `new Promise` plus a `spawn` links neither JSPI nor Asyncify and prints `49`; six sync waits on `setTimeout` link JSPI and print `total=21`; a direct `msSleepMs` extern links JSPI and prints `slept`. Measured 2026-12-16 by guard `emccBrowserWebSocket` on rtx (candidate of tree 69fc3fa9bae0, emcc 5.0.5, node 24.1): a top-level `await connect(...)` with no timer in the program links JSPI through `msIoOpsAdd` and runs to `END`. Not measured for this `--app=lib` custom-host build.

**`--mm=manual` is not usable here yet** (recorded under its old spelling `--gc=manual`, not re-probed after the `--mm` rename): it fails to compile three prelude modules (`std/core/websocket/state.ms`, `std/net/index.cms`, `std/core/websocket/client.cms`). Underlying C error not yet captured. Until that is fixed, custom-host wasm runs on the default memory mode.

## Stylus proof tooling — Arbitrum Sepolia

The independent consumer is `examples/onchainCounter/arbitrumProof.mjs`; run it with
`--help` after `npm ci --ignore-scripts` in that directory. Its Solidity consumer is
`counterCaller.sol`, not a replacement implementation of the MetaScript counter.

Browser-wallet signing uses `cast`, rather than handing key material to the deployment
tool. Packaging follows the upstream
[deployment prelude](https://github.com/OffchainLabs/cargo-stylus/blob/v0.6.3/main/src/deploy/mod.rs).
`cargo stylus check --wasm-file` is necessary but not byte-for-byte deployment evidence:
its [compression path](https://github.com/OffchainLabs/cargo-stylus/blob/v0.6.3/main/src/project.rs)
normalizes WASM and strips custom sections. The consumer separately checks activation
of the exact bytes it will deploy. Already-active code is a version observation, not an
invented activation transaction.

Measured 2026-09-27 in `wt/std-arbitrum`, with tooling additions over baseline tree
`b32f9dd9267ebcf6665bfa99ed4f7a15218590c7`:

```text
node examples/onchainCounter/arbitrumProof.mjs doctor
chainId: 421614; stylusVersion: 3
solc: 0.8.30; callerCreationBytes: 3725
cargo-stylus: 0.6.3; cast: 1.5.1-stable
```

Nine unsigned smoke checks passed: execution of the packaging prelude in local EVM
with exact Brotli round-trip; Solidity constructor/immutable binding; rejection of a
non-Sepolia RPC, invalid WASM, simulation-only/forged completion, a missing simulation,
a changed artifact and a nonexistent receipt; and recognition of the real ArbWasm
unactivated-code error. The local EVM checks executed no counter methods. Receipt and
activation-status rejection checks used the public Sepolia RPC.

**Not verified by these checks:** browser-wallet signing, execution of the MetaScript
WASM, Nitro counter behavior, public deployment, cross-transaction persistence, or
rollback. A simulation result is not a confirmed-transaction proof. The transaction
verifier re-fetches receipts, checks deployed bytes and reads counter state at receipt
blocks; successful L2 receipts do not establish L1 finality. Other target claims in
this document were not re-audited by this tooling run.

### MetaScript counter in Nitro — measured 2026-09-28

The generic target is `--os=bare --cpu=wasm32 --gc=manual --app=lib`, not
`--os=wasm` or a chain-specific compiler target. The commands below are the 2026-09-28 record;
`--gc=manual` is spelled `--mm=manual` since 2026-10-20, and `--os=bare` no longer implies it
(2026-11-06): `std/arbitrum` refuses any other mode, so the build passes `--mm=manual` (the wasm32
build was not re-run under the new spelling). The ordinary LLVM Clang/wasm-ld
toolchain emits the contract; no Rust contract or WASI host is involved.

On source tree `aa2a89d6118531a64f7a4b4be98102df1e3d1973` (based on landed
`a363a27c`), Clang 22.1.1 and cargo-stylus 0.6.3:

```sh
./out/arbitrumProbe/mscFinal build examples/onchainCounter/arbitrum.ms \
  --os=bare --cpu=wasm32 --gc=manual --app=lib \
  --cc=/opt/homebrew/opt/llvm/bin/clang --release \
  --output=out/arbitrumProbe/counterFinal.wasm
node examples/onchainCounter/arbitrumProof.mjs prepare \
  out/arbitrumProbe/counterFinal.wasm \
  0x1234567890123456789012345678901234567890 \
  out/arbitrumProbe/nitroFinalProof.json
node examples/onchainCounter/arbitrumProof.mjs simulate \
  out/arbitrumProbe/nitroFinalProof.json
```

The address above is a simulation sender with a balance override, not an approved
wallet. `mscFinal` was self-hosted from this tree with `--gc=drc --danger --cc=clang`.
The old provisioned builder rejected `NaN`/`Infinity` in the current compiler sources;
bootstrapping used the fixing session's newer builder, then one candidate-built
self-host. Nothing was synced to `~/.metascript`.

Observed:

```text
Built 14 module(s) → out/arbitrumProbe/counterFinal.wasm
WASM: 9047 bytes; exact packaged code: 2967 bytes
SHA-256: 1d8d2f8c18e49138be0e812abbdb7176e43beb4ab6c17a4f70be0ab32b9f1154
code hash: 0xe75ae214693a32cf82e07392b50bbadac7d20461bc75544bf023963d53cca935
Sepolia block: 313448260; Stylus version: 3
activation fee: 51356019610341 wei
simulation.passed: true; finalValue: 1000000
confirmed.complete: false; confirmed.transactions: 0
```

`CounterSimulation` executed CREATE, activation and the real MetaScript WASM through
`CounterCaller`: `0 → 7 → 12`, Solidity `msg.sender`, exact custom-error payloads,
write-then-revert rollback, malformed ABI and domain rejection, and the upper boundary.
All calls were inside one Nitro `eth_call`; this proves child-frame rollback, not
cross-transaction persistence or a public deployment. The earlier bootstrap-stage
artifact also passed the same consumer; the final artifact was checked separately,
not assumed equivalent from a successful build.

Additional focused checks: scalar WASM `probeAdd` returned `5`, `0`, `42` for
`(2,3)`, `(UINT64_MAX,1)`, `(40,2)`; freestanding heap sort matched expected order
for 16 count/pattern combinations plus three-byte records; allocation alignment,
linear-memory growth, realloc preservation, calloc overflow and overlapping memmove
passed in WASM. Shared domain tests passed 300/300 on C and 63/63 on JS including
transitive dependency tests. The separate Solana adapter built 15 modules without C
errors and passed the eight local LiteSVM simulation scenarios recorded by its probe;
those simulations do not establish committed Solana state.

Still unverified: browser-wallet signing, confirmed testnet deployment and calls
across separate transactions. No corpus, gate, full lane, land or installed-binary
sync ran for this measurement.

### Unchanged Solana math demo on Stylus — measured 2026-09-28

The external demo `~/metascript/talks/solana-meetup/demo/math.ms` ran unchanged:
source SHA-256 `643e8e79672df06618539efc54215c21a0c3e7af6612c83aaea83e44e548c5bd`.
On tree `579d5e55759b4afca161087dee2858095db7869b`, the console runner generated
an entry module importing that source and `std/arbitrum`, then built it with the
generic bare-wasm flags. No `--os=arbitrum` or compiler recognition of a chain
define was added. This is explicit library-adapter selection, not yet a generic
package/profile selected by `-d:arbitrum`.

```sh
node examples/onchainCounter/arbitrumConsole.mjs \
  "$HOME/metascript/talks/solana-meetup/demo/math.ms" \
  out/arbitrumProbe/mathNitroProof \
  --msc out/arbitrumProbe/mscFinal \
  --cc /opt/homebrew/opt/llvm/bin/clang
```

Use a fresh output directory; the runner refuses to overwrite an existing proof.
The script checks the source hash before and after execution. It uses
`eth_simulateV1` to deploy, activate and invoke the program twice, recording the
actual event payloads returned by Nitro. The default PublicNode Sepolia endpoint
was measured working. The official Sepolia endpoint rejected this simulation
request with an internal error; neither endpoint exposed `debug_traceCall`.
No automatic fallback or mock logging is used.

The host maps string console output to anonymous EVM events with UTF-8 data and
zero topics, using the documented
[`emit_log` host ABI](https://github.com/OffchainLabs/stylus-sdk-c/blob/main/include/hostio.h).
It does not buffer output into the contract return value. Event transport differs
from Solana syscall logs; decoded line content is identical.

Observed:

```text
Native == LiteSVM == Nitro invocation 1 == Nitro invocation 2: all 18 lines
FAILED lines: 0
WASM: 5402 bytes; exact packaged code: 2256 bytes
WASM SHA-256: a0b2691aa84bf5551c1a611144eef6278a6dff88b311e2f70435574c794f4ea9
Base block: 0x12af14ee; simulated block: 0x12af14ef; Stylus version: 3
SVM: 4044 CU; Nitro invocation gas: 42761, 33083
```

Those resource units are not comparable benchmarks. All arithmetic checks,
including integer division and int64 multiplication, passed; compile-time
factorial, Fibonacci, primes and squares output matched as well. The demo's
printed “0 CU” and “200k CU” text is preserved Solana-oriented prose, not a measured
Arbitrum cost claim. Empty strings, UTF-8 text and multiple string arguments also
matched their expected events on two Nitro invocations.

Scope: local unsigned LiteSVM plus real public Nitro simulation with balance/nonce
overrides; no wallet, signature, broadcast or persisted deployment. The runner's
`passed` records successful execution, not arbitrary program correctness; the math
consumer additionally compared every output line and rejected `FAILED`.

**Known unimplemented boundary:** runtime formatting of default `number` values.
`console.log("value", 42)` linked the numeric formatter and failed on missing
`__multi3`. A temporary wide-multiply builtin got past linking, after which official
Stylus validation failed with `No implementation for floating point operation
RelOp(F64, Eq) in user`. That experiment was reverted; no partial numeric-formatting
fix or soft-float implementation is included. This does not affect the unchanged
math demo, whose runtime console arguments are strings. Do not generalize the
18-line proof to floating-point programs.

The companion `~/metascript/talks/solana-meetup/demo/abt.sh` now presents the
same source → build → execute flow as that directory's `demo.sh`. On tooling
tree `e0dc768d2c2329568ea4d43e50c86c97244f3750`, running `./abt.sh --math` and
`./abt.sh` directly, with no environment overrides, exited 0:

```text
math: 5400-byte WASM; 18 matching events in each invocation; gas 42761, 33083
hello: 2566-byte WASM; ["hello solana"] in each invocation; gas 31213, 21921
```

The math results were compared against every line of the saved native/LiteSVM
comparison; the original source SHA-256 above still matched. The shell wrapper
pins the tested worktree compiler, not the unsynced installed binary. Its
local README owns replacement-toolchain instructions. `arbitrumConsole.mjs
--demo` changes presentation only: identical repeat output is summarized,
while both complete results remain in the proof file.

The user chose this no-faucet simulation for the video instead of public
transactions. It still needs network access to the RPC; it is not an offline
localnet, and these runs establish no persisted public deployment.

## Phase 1: `--mm=manual` (No RC, malloc available) — DONE

The mode's source owners are `analyzeProgram` (`src/analyzer/index.ms`) and
`runtime/manual.h`. Skipping lifecycle injection changes the emitted program; do not assume
byte-identical C with only a different runtime header. The dated measurements below retain
the flags used then, not necessarily current command spellings.

**What was built:**

| File | Lines | Purpose |
|------|-------|---------|
| `runtime/manual.h`, `manualMm.h` | ~300 | The runtime of a target with no OS (`MSOS_BARE`: static arena); a hosted build is refused by name. No-op RC, lifecycle stubs, locker/future stubs, `msPrintln` |
| `src/codegen/c/index.ms` | +8 | Conditional include: `runtime/manual.h` when `gcMode === Manual`, `runtime/core/system.h` otherwise |
| `src/analyzer/index.ms` | +1 | Skip DRC for `GcMode.Manual` (alongside existing `GcMode.None` skip) |
| `src/checker/context.ms` | +2 | `GcMode.Manual` enum value |
| `src/compiler/options.ms` | +4 | `--gc=manual` CLI flag parsing |

**How it works:**

```
MetaScript → Parse → Check → Transform → [Skip Analyzer] → Codegen → C source
                                                                ↓
                                              #include "runtime/manual.h"
                                                   (malloc alloc, no-op RC)
                                                                ↓
                                                             clang
                                                                ↓
                                                           binary (libc linked)
```

**Verified working:** `hello.ms` re-measured 2026-09-06 (mscF6, Windows/zig): `build --gc=manual`
→ exit 0, binary runs, prints. **Not re-measured**: testStructParams (24/24), test_enum,
testArrayPush, testJson, httpConcurrent — inherited from the original write-up.

## Bare DRC — the default bare mode (measured 2026-11-06)

A bare DRC build runs the same DRC runtime as a desktop build (`runtime/drc.h`, `drc.c`,
`core/system.c`), single-threaded: thread-local storage is plain storage, the lock and futex
helpers are no-ops, and the drop stack never probes an OS stack. Every allocation goes to the
bare heap (`runtime/allocator.c`): `-include runtime/bareHeap.h` redirects `malloc`, `calloc`
and `free` to `msHeap*` and refuses a `realloc` without its old size, the redirect `manualMm.h`
shares; a freestanding wasm32 build reaches the same heap through `runtime/freestanding/libc.c`.
Under ASan the heap is libc's (`MS_HEAP_USE_MALLOC`), so LeakSanitizer sees every free.

| guard | what it pins | Linux rtx | macOS m1m | Windows d87 |
|---|---|---|---|---|
| `bareDrcRunsHooks` | a scope's object runs `onDestroy` (plain run + ASan) | green | green | green |
| `bareDrcCollectsCycles` | `collectCycles` destroys a ring (plain + ASan) | green | green | green |
| `bareArenaReallocCopy` | Array/Map/Set/string growth, ASan with LSan on | green | green | green |
| `bareWasmDrcReleasesScopes` | wasm32, 4096 scoped blocks over 1 KiB in a 1 MiB memory, no imports | green | green | green |
| `bareRefusesAsync` | async refused with E01 | green | green | green |
| `bareWasmUnownedEdges` | wasm32: a read through a dead `Unowned<T>` edge traps, 16 384 husks fit 1 MiB | green | not run | green |

All on the candidate of tree `wt/runtime-allocator` on 2026-11-06, except `bareWasmUnownedEdges`: candidates of
`wt/unified-drc` on 2026-11-09, red on the installed build (no Unowned count on 32-bit then) and red with the husk
free disabled. On the installed build of
that day (bare default manual) `bareDrcRunsHooks`, `bareDrcCollectsCycles` and
`bareWasmDrcReleasesScopes` were red (Linux); the manual ASan cell of `bareArenaReallocCopy`
leaked 3721 B in 13 objects (rtx, 2026-11-06), because manual never disposes. Not verified: hardware execution of an
ARM bare object, and a long-running bare DRC program's peak heap against the manual arena.

## Phase 2: `--os=bare` (Freestanding, no libc) — mechanism DONE, end-to-end link RED on this host

When `--os=bare` is combined with `--mm=manual`, the runtime uses a static arena instead of malloc. All runtime `.c` files route through the arena via preprocessor redirects. No libc dependency.

**Approach:** Same `.c` files for all modes, behavior switches via preprocessor. `manual.h` defines `#define malloc → msArenaAlloc` when `MSOS_BARE` is set. The build system passes `-DMSOS_BARE -include runtime/manual.h` to clang (`src/compiler/compile.ms:587-591`; `--os=solana` passes `-DMSOS_SOLANA -DMSOS_BARE`), forcing arena redirects before each `.c` file's own headers. Codegen additionally emits `#define MSOS_BARE` as line 6 of **every** generated module TU (`src/codegen/c/index.ms:46-55`) — verified by `--emit=c`, 9 of 10 emitted files carry it (`_dispatch.c` does not).

**What was built:**

| File | Change | Lines |
|------|--------|-------|
| `runtime/manual.h` | `MSOS_BARE` sub-mode: static arena buffer, `#define malloc/calloc/realloc/free → arena` | ~30 |
| `runtime/manual.h` | `MS_MANUAL_MODE` flag to skip `.c` function bodies (manual.h provides inline versions) | 1 |
| `src/compiler/compile.ms` | `initCBuildState`: add `-DMSOS_BARE -include runtime/manual.h` when `--os=bare` | 3 |
| `src/codegen/c/index.ms` | `genProjectDispatcher` takes `osTarget` param, generates per-OS entry points | ~30 |
| `runtime/core/system.c` | Skipped for a bare manual build (manual.h provides all functions inline); bare DRC compiles it | 2 |
| `runtime/promise/dispatchFull.c` | Wrapped in `#if !defined(MSOS_BARE) && !defined(MSOS_WASM) && !defined(MSOS_EMCC)` | 2 |
| `std/core/promise/index.cms` | Imports `./combinator` only under `when (drc && !bare && !solana)` | 1 |
| `runtime/promise/pool.c` | Same three-way guard | 2 |

**Dynamic entry points per `--os`:**

| `--os` | Entry Point | Init |
|--------|-------------|------|
| `auto` (default) | `main(int argc, char** argv, char** env)` | Full POSIX: stack init, env, signal handlers |
| `bare` | `main(void)` | Calls `MsMain()` → `MsPreMainInner()` + `MsMainInner()` |
| `solana` | `uint64_t entrypoint(const uint8_t* input)`, emitted in `_dispatch.c` | `msSolStart(input, accounts, instructionData); MsMain(); return msSolanaResult();` |

**`MsMain()`** is the init function: calls `MsPreMainInner` (DatInit for every alive module) then
`MsMainInner` (Init for every alive module). It does **not** call a user `main` — the
implicit auto-call was removed 2026-08-16 (`15df69d`); see CONTRIBUTING.md "Entry point: there is no
`main()` auto-call". Measured 2026-10-03, `msc build --os=bare --emit=c` on `console.log("hello");`:

```c
static void MsPreMainInner(void) {
}
static void MsMainInner(void) {
  <std/core/object>__Init000();
  <entry module>__Init000();
}
void MsMain(void) { MsPreMainInner(); MsMainInner(); msTestErrorFlag(); }
int main(void) { MsMain(); MsDestroyGlobals(); return msProgramResult; }
```

`MsPreMainInner` is empty for this program and `MsMainInner` carries two `__Init000()` calls —
`std/core/object`'s and the entry module's. The program body IS the entry module's init function.

⚠ **`_dispatch.c` is the one TU with no bare define**: the same emit shows it including
`runtime/drc.h` + `runtime/core/system.h` and carrying no `#define MSOS_BARE`, while all 9 module
TUs carry it at line 6. It compiles because `-DMSOS_BARE -include runtime/manual.h` is on the
clang command line for every `.c`. Whether the dispatcher SHOULD emit the define (and the drc.h
include under manual) was **not investigated** — recorded as observed, not as intended.

**Arena configuration:** Default 256KB (`MS_ARENA_SIZE`, `runtime/manualMm.h`). Override via
`--passC="-DMS_ARENA_SIZE=N"`.

**Measured 2026-09-06 (mscF6, Windows/zig host) — the three modes are NOT equally green:**

| Command (`hello.ms` = one `console.log`) | Result |
|---|---|
| `build hello.ms` (ORC default) | exit 0, runs, prints |
| `build --gc=manual hello.ms` | **exit 0, runs, prints** |
| `build --os=bare hello.ms` (implies `--gc=manual`) | **exit 1 — does not link** |
| `build --os=bare --emit=c hello.ms` | exit 0, 10 TUs emitted |
| `build --os=solana hello.ms` | exit 1 — `--os=solana requires a clang with the sbf target registered` (host gap, not a code gap) |

The `--os=bare` failure is two stacked problems, both from the same cause — **a hello world's
alive-module set still contains `std/net`, `std/crypto` and `std/core/websocket/*`** (10 emitted
TUs, see the Phase 3b module-DCE TODO, which is the same gap):

1. (Measured before the port, not re-measured since.) `runtime/io/engineSelect.c` `#include`d `engineIOCP.c`, which under
   the bare defines lost the future-type machinery: 22 `error:` lines, `call to undeclared function
   'msFutureCreateT'`, and the freestanding skip dropped the object. Both files are gone: the Windows engine is
   `std/io/engineIocp.cms` under `when (windows && !manual)`, so whether `std/net` still pulls anything of the engine
   into a bare build is open.
2. The link then dies on what survived: `lld-link: error: undefined symbol: BCryptGenRandom`,
   referenced from `vendor/mbedtls/tf-psa-crypto/drivers/builtin/src/platform_util.c:303`. That
   object is on the link line only because `std/crypto/index.cms` `@compile`s mbedtls and std/crypto
   is in the alive set.

So Phase 2's mechanism (arena, defines, entry point, codegen) is real and emits correctly; what is
**not** verified is an end-to-end bare binary on this host. The 2026-08-29 "hello world" claim for
the third row is not reproducible here and is left standing only as history. **Not measured**: this
same command on macOS/Linux, where the engine is `engineReadiness`/`engineUring`
rather than IOCP — the failure may well be Windows-specific.

## Phase 3: Blockchain / Contract Mode

Blockchain VMs (Solana/SBPF, WASM chains, Move) share constraints that go beyond `--os=bare`:

| Constraint | bare | blockchain |
|---|---|---|
| libc | No | No |
| Mutable globals | OK | Not allowed (sbpf-linker, some WASM linkers) |
| Module init system | OK | Unnecessary (single entry, runs once) |
| TypeInfo | OK | Unnecessary (no DRC) |
| Float operations | OK | Not on BPF |
| Entry point | `main(void)` | Target-specific (`entrypoint`, WASM export, etc.) |

The root cause: `--os=bare` generates the same multi-module code as desktop, just with a different allocator. Blockchain targets need **flat, minimal code** — no dead modules, no unnecessary globals.

### Phase 3a: Infrastructure — DONE

Toolchain integration, entry points, freestanding headers, CLI automation.

**What was built:**

| File | Change |
|------|--------|
| `runtime/core/system.h` | `MSOS_SOLANA` sub-mode: `msPrintln` → `sol_log_()` syscall (the `MSGC_MANUAL` branch of §I/O; the syscall hash is `MS_SOL_LOG_STATIC_SYSCALL_MURMUR3` in `runtime/manualMm.h`) |
| `runtime/freestanding/` | Stub headers (stdio.h, string.h, math.h, ctype.h, stdarg.h, stdlib.h) for BPF |
| `src/codegen/c/index.ms` | `#define MSOS_SOLANA`/`MSOS_BARE` in generated C (`:46-55`); `entrypoint()` in dispatcher; skip libc headers |
| `src/codegen/c/literals.ms` | `static const` string literals (`.rodata`, COW-safe) — correctness fix for all targets |
| `src/checker/context.ms` | `osTarget` field on CheckerContext |
| `src/compiler/compile.ms` | Solana toolchain setup (auto-detect BPF clang + sbpf-linker), force `--mm=manual` + release mode, graceful @compile failures, LLVM bitcode pipeline, BPF validation via `llc` |
| `src/compiler/cc.ms` | `resolveBpfClang()`, `resolveSbfLinker()`, `linkSolana()` (`ld.lld`, after the LTO merge below), `cliCompileFlags` BPF early-return with `-emit-llvm` |
| `src/compiler/options.ms` | `--os` target validation |
| `src/index.ms` | Exclude bare/solana from zig cc auto-detection |
| `std/process` | Critical fix: `exec()` now returns actual exit codes |
| `examples/helloSolana.ms` | Hello world example |

**Build pipeline:** `msc build --os=solana examples/helloSolana.ms` — single command.

**What works:**
- MetaScript → C → LLVM bitcode → llvm-link → sbpf-linker → `.so`
- BPF clang auto-detected (homebrew LLVM on macOS, system clang on Linux)
- sbpf-linker auto-detected (PATH or `~/.cargo/bin/`)
- BPF-incompatible modules gracefully skipped
- `console.log` → `sol_log_()` syscall (transparent to user code)

**What's blocking deploy:** The prelude pulls in 13 modules for a hello world. Dead modules (json, buffer, promise, struct) contain mutable globals (TypeInfo, init guards) and BPF-incompatible code (floats, aggregate returns). sbpf-linker rejects `.data` section relocations from these globals. Only 2 of 13 modules are actually needed.

### Solana deploy artifact is stripped — measured 2026-10-03

`msc build --os=solana` links to `<out>.debug` and writes `<out>` as `llvm-objcopy --strip-all` of it
(`linkSolana`, `src/compiler/cc.ms`); `--strip` deletes the `.debug` copy and leaves `<out>` unchanged.
The pin is `src/test/guard/solanaStripDeployArtifact.ms`.

- **Reference.** `cargo-build-sbf 4.1.0` (platform-tools v1.54) ships its deploy artifact stripped. Its
  source is not on this machine; the binary carries the strings `llvm-objcopy`, `--strip-all` and
  `postprocessed`, and `--help` says `--debug` writes `target/deploy/debug/program.so.debug` with all
  debug information while `program.so` is "a stripped version for execution in the VM". Three artifacts
  it built here (`rust_counter.so`, `solana_vrf_program.so`, `hello_world.so`) list no `.symtab` or
  `.strtab` under `llvm-readelf -S`; `hello_world.so` lists exactly `.rodata .text .shstrtab`, the table
  an `msc` build now has. The unstripped copy exists in the reference only under `--debug`; here it is
  always written unless `--strip`, because a build writes one file and nothing else keeps the names.
- **Measured** on the base `4574b2a1c` plus this change, platform-tools v1.54, `--os=solana`:

  | program | before | after | `.sections` before → after |
  |---|---|---|---|
  | `logU64(instructionData().length)` | 4,816 B | 1,888 B | `.rodata .text .symtab .strtab` → `.rodata .text` |
  | `examples/escrow/program.ms` | 76,328 B | 58,352 B (−23.6%) | same |

  `tools/solana/escrow.mjs` replays the escrow on LiteSVM against both files: 25 output lines, every
  instruction and CU count identical. The `--strip` file is byte-identical to the default one (`cmp`).
- **Not measured.** A deployment to a validator (only LiteSVM ran the stripped file); a Windows host;
  whether `ld.lld --strip-all` alone gives the same bytes as the objcopy step. The 15% for Hibernal
  (67,598 of 453,520 bytes) is the figure the reporting session measured, not re-run here.
- **Cache.** The solana link flags carry `debug-copy=on|off`, so toggling `--strip` relinks. A `.debug`
  deleted by hand is not restored by an unchanged rebuild: the link cache sees the program as current.

### Solana entry holds the account table in its frame — measured 2026-10-04

The emitted `entrypoint` (`genProjectDispatcher`, `src/codegen/c/index.ms`) declares
`uint64_t accounts[MS_SOL_MAX_ACCOUNTS]` and hands it to `msSolStart` (`runtime/solana/solana.h`)
before `MsMain()`. The accessors read the table through the context and parse nothing, so no
instruction takes its account table from the 32 KiB heap. Pins:
`src/test/guard/solanaEntryAccountTable.ms` (the emitted entry; a maximum the runtime cannot send
fails the build) and `solanaEntryHostTable.ms` (the host simulator).

- **Reference.** Pinocchio 0.9.3 `program_entrypoint!` declares `[MaybeUninit<AccountInfo>; $maximum]`
  in the entry and calls `deserialize::<$maximum>` (`src/entrypoint/mod.rs:165-193`, `:304-433`); the
  default maximum is `MAX_TX_ACCOUNTS`, `u8::MAX` = 255 (`src/lib.rs:253`), and accounts past a
  smaller maximum are skipped, not an error (`mod.rs:76-80`, skip loop `:398-413`). The runtime sends
  at most 255 accounts: a 256th is `MaxAccountsExceeded` before the program runs
  (agave `program-runtime/src/serialization.rs:23,201-202`).
- **Here.** `MS_SOL_MAX_ACCOUNTS` is 255 unless `--passC=-DMS_SOL_MAX_ACCOUNTS=n` says otherwise
  (the reference's second macro argument); `0` and `256` and up are a build error. `msSolStart`
  keeps the first `n` accounts; when the runtime leaves r2 empty it walks past the rest to the
  instruction data. The host simulator
  parses accepted inputs the same way into a static table, but `run` refuses more than 255 accounts
  with `REFUSED` and `MaxAccountsExceeded` before calling the program, as the runtime does.
- **Measured** on the base `4e78ec143` plus this change, platform-tools v1.57, LiteSVM 1.4.1,
  `--os=solana`, the control built from the base tree at a path of the same length:
  - Frame: the entry's table is `r10-4096` to `r10-2056`, 2,040 bytes of the 4,096; the parser is
    out of line and touches no stack, and the entry calls the program's `Init000` (`MsMain` is
    inlined into the entry), which has its own frame (`llvm-objdump` of the `.debug` copy).
  - Heap position at the first user allocation, `msSolAlloc(0)` in a probe, for 1, 2, 8, 17, 64 and
    255 accounts: base `0x300000048`, `…050`, `…080`, `…0c8`, `…240`, `…838` (64 + 8 per account);
    now `0x300000040` for every count, and for 0 accounts.
  - 12 instructions of 0 to 255 accounts (up to 30 distinct, the rest duplicates) read every
    account's key, the instruction data and the program id correctly, and read nothing past the
    count; 256 and 300 accounts are `MaxAccountsExceeded` on both builds. Built with
    `MS_SOL_MAX_ACCOUNTS=8` and `=1`, instructions of 9, 17, 64 and 255 accounts see 8 and 1, with
    the data and the program id right behind the skipped records.
  - `examples/escrow/program.ms`: `.so` 52,592 → 49,056 B, `.text` 51,960 → 48,512 B; make 35,695 →
    35,156 CU, take 32,647 → 32,139, refund 23,450 → 23,113, the refused make 611 → 552;
    `tools/solana/escrow.mjs` passes. `heapExhausted.mjs` passes all 173 checks.
  - Host refusal rechecked with the HEAD-matched `e62958002` compiler and the corrected
    `solanaEntryHostTable.ms` guard: 3 and 255 accounts preserve the table/data/program id;
    256 returns `REFUSED` without entering the program. Command:
    `/tmp/std-solana-control-e62958002 run src/test/guard/solanaEntryHostTable.ms`; output `GUARD-OK`.
- **Not measured.** A Windows host; a validator (LiteSVM only). LTO, which could have inlined the
  program's `Init000` into the entry, is measured in the next section.

### Solana LTO follows the optimization flags — measured 2026-10-07

`--os=solana` alone does not enable LTO. `--release` selects it unless an explicit
`--lto=off` disables it; `--lto=full` and `--lto=thin` also select the whole-module
SBF merge. `--danger` is a compile error on this target: it drops the bound, range,
object and checked-division checks, and Solana input is adversarial (an out-of-range
client index overwrote an account's authority field under `--danger` and was refused
under `--release`). The measurements below that say `--danger` predate the refusal;
`--release --lto=thin` cost 0-56 CU more than `--danger` on them. The decision lives in `resolveLto`, and the two-step merge in
`linkSolana` / `mergeSbfBitcode` (`src/compiler/cc.ms`).

On tree `2afa173472c6e47a6cf4b62f011e5364eed4d116`, installed compiler and support
`369dbc18a`, platform-tools v1.57: a copy of
`examples/anchorBench/helloworld/program.ms` built from `/tmp/borsh` with
`msc build hello.ms --os=solana --output=hello-synced-default.so` was **12,768 B**;
adding `--danger` was **7,920 B**. Only the latter produced the merge's
`.lto.bc` / `.lto.o` intermediates. This comparison changes both optimization
level and LTO; it does not isolate LTO's size gain or measure compute units.
The measurements below retain their original tree and then-default flags.
Explicit flag neighbours on the same source and installation: `--danger --lto=off`
produced **11,768 B**, while `--lto=thin` and `--lto=full` without `--danger`
both produced **7,928 B** and completed the merge. Their compute units were not measured.

- **Reference.** Anchor v2 benches its programs with `lto = "fat"` and `opt-level = 3`
  (`anchor-next` `ff0514b6` `bench/Cargo.toml:48-52`).
- **Why two steps.** One `ld.lld` link of the bitcode and `compiler_builtins` refuses every
  builtins member (`libcompiler_builtins-….rlib(….rcgu.o) is incompatible with …`): lld's own LTO
  code generator writes `Machine: Solana Bytecode Format`, while platform-tools' `compiler_builtins`
  and the SBF clang's `-c` output are `EM_BPF`, flags `0x3` (`llvm-readelf -h`, platform-tools
  v1.57). clang picks the input language by extension, so the merged file is named `.bc`.
- **Why `-O2`.** A prototype that took the level from the environment, `.so` bytes and CU on
  LiteSVM: `examples/anchorBench/helloworld/program.ms` 8,280 B / 2,249 CU at `-O2`, 9,576 / 2,368 at
  `-Os`, 12,936 / 3,032 at `-Oz`; `vault.ms` 6,120 / 1,943 + 601, 6,672 / 2,098 + 662, 9,512 /
  2,723 + 1,248; the escrow 31,592, 31,408 and 36,816 B (its CU at `-Os` and `-Oz` not measured).
  `-Os` saves the escrow 184 bytes and loses bytes and CU on both bench programs.
- **Frames.** An SBF function has 4,096 bytes of stack. clang reports a larger frame as
  `Error: Function … overflows the maximum allowed frame space …` and still exits 0, so `runCc`
  reads the message (`reportsSbfError`) and the build fails, merge step included. Inlining across
  modules adds a callee's frame to its caller's: before the marks below, the magicblock core
  `scheduled` overflowed by 896 bytes in `solanaAccountLists`, `solanaCpiFrame` and
  `solanaOverloadedAggregateReturn`, and `entrypoint` by 64 in `solanaMemBuiltins`. The std cores
  that build a CPI or an event on the stack are `@noinline` (`invokeList` in `std/solana/core.ms`,
  `logEvent` in `core.ms`, `scheduled` in `magicblock.ms`, `requestRandomness` in `vrf.ms`). The
  emitted `MsMain` was `__attribute__((noinline))` under `--os=solana`, so the entry's frame was
  the account table alone (the escrow's `entrypoint` the same 11 instructions with and without
  LTO: the table at `r10 - 0x1000`, a call to the parser, a call to `MsMain`). It is now inlined
  into `entrypoint` by the LTO merge, and when that overflows the entry frame the build prints
  `note: the entry frame overflowed with MsMain inlined; rebuilding MsMain out of line` on stderr
  and recompiles the dispatcher with `-DMS_SOL_MAIN_NOINLINE`, which restores the attribute
  (`solanaMainInlines.ms`; measured numbers in `docs/BUILD-PERF.md` "Measured 2026-10-11 — MsMain
  inlined"). A CPI's account infos
  live in the fixed 64-slot frame of `msSolInvokeMetas`, so a 64-account CPI written beside a
  one-byte buffer builds (`solanaCpiFrame.ms`) and the 65th is the macro's error. `solanaGenericSize.ms` reads per-copy
  symbol sizes and builds with `--lto=off`.
- **Measured** on tree `e5ba345dad02` with a compiler built from it, platform-tools v1.57,
  LiteSVM 1.4.1 with the features inactive on mainnet turned off
  (`tools/solana/mainnetInactiveFeatures.json`), `--lto=off` → default:

  | program | `.so` bytes | compute units |
  |---|---|---|
  | `examples/escrow/program.ms` | 45,984 → 31,600 (`.text` 45,312 → 30,992) | make 22,614 → 20,771, take 11,532 → 8,739, refund 8,344 → 6,522, the refused make 402 → 250 |
  | `examples/anchorBench/helloworld/program.ms` | 12,832 → 8,288 | init 2,655 → 2,250 |
  | `examples/anchorBench/vault/program.ms` | 10,264 → 6,128 | deposit 2,309 → 1,945, withdraw 885 → 602 |

  `node tools/solana/escrow.mjs` passes on both escrow builds. The same `anchorBench.mjs` run on
  Anchor v2's and Pinocchio's builds (`anchor-next` `ff0514b6`, `target/deploy`): helloworld v2
  7,400 B / 1,438 CU, Pinocchio 9,000 / 1,735; vault v2 6,168 / 1,595 + 406, Pinocchio 5,072 /
  1,229 + 57 (Pinocchio's vault checks no account).
- **Not measured.** Hibernal's program; a validator; a Windows host; `-O3` in the merge step.

### Phase 3b: Module-Level DCE for Blockchain — TODO

The compiler already computes a DCE alive set (Phase B in `cmdBuildC`). But it only marks dead *symbols* — all *modules* are still compiled. For blockchain, dead modules must be skipped entirely.

**What needs to change:**

1. **Skip dead modules in Phase C** — if no symbol from a module is in the alive set, don't compile it. This eliminates json, buffer, promise, struct for a hello world. Benefits all targets (faster builds). **Done** for the modules a program does not reach; measured 2026-10-04 on tree `fa27682b2a79` (the candidate built from it against base `da84849e`, one fresh HOME each, platform-tools v1.57): `console.log(0)` with `--os=solana` built 9 modules (system, array, meta/node, json, promise, struct, math, object, the program) and now builds 1; `.text` 19,312 → 19,296 B and the unstripped link 23,112 → 22,112 B, so the saving is compile time and the symbol table, not code: `--gc-sections` already dropped the dead functions. `examples/escrow/program.ms` with the std/solana of that minute went 21 → 14 modules and 53,056 → 53,040 B of `.text`; `node tools/solana/escrow.mjs` passes on both. Two accidental roots had kept the modules alive (every exported class's `<Class>_init`, and the `nodeCache` init of `std/meta/node.ms`), and an alive set that had marked no name was read as "DCE off". Not measured: the other Phase 3b items, a host `--os=bare` build, a Windows host.

2. **Skip TypeInfo for `--mm=manual`** — TypeInfo structs are mutable globals used only by DRC. In manual mode they're dead weight. Skipping them eliminates the main source of `.data` relocations.

3. **Skip init guards for blockchain** — `DatInit`/`Init` guard booleans are mutable globals preventing re-entry. Blockchain programs run once — guards are unnecessary. Remove them when `--os` is a blockchain target (solana, wasm).

4. **Minimal dispatcher** — for blockchain, the dispatcher should inline: no `MsMain()`, no `MsPreMainInner`/`MsMainInner`, just direct calls to the live modules' init. Measured 2026-10-03 (`--os=solana --emit=c`, a program defining `main` and calling it at top level): `_dispatch.c` still carries `MsMain()` and `entrypoint` calls `msSolanaEnter(input); MsMain(); return msSolanaResult();`; `main` is a `static` function the entry module's `__Init000()` calls. Not re-measured: the sbpf link and the sample below.

After these changes, `helloSolana.ms` generates:
```c
#include <stdint.h>
#define MSOS_SOLANA
#define MSOS_BARE
#include "runtime/manual.h"

static const struct { int64_t cap; char data[13]; } STR_1 = { MS_STRLIT_FLAG | 12, "hello solana" };

int32_t main(void) {
    msPrintln(MS_STRING_LIT(&STR_1, 12));
    return 0;
}

uint64_t entrypoint(const uint8_t* input) {
    (void)input;
    main();
    return 0;
}
```

Zero mutable globals. sbpf-linker accepts it. Deploys to Solana.

**This design is generic** — the same DCE improvements work for any blockchain target:

| Target | Entry point | Syscall mapping | Extra |
|--------|-------------|-----------------|-------|
| `--os=solana` | `uint64_t entrypoint(uint8_t*)` | `sol_log_` via `msPrintln` | sbpf-linker |
| `--os=wasm` | `export _start(): i32` | `env.log` via `msPrintln` | wasm-ld |
| `--os=near` | `export main(): void` | `env.log` | wasm-ld |

### Phase 3c: Solana SDK Types — TODO

After 3b makes deploy work:
- `std/solana/` module: `Pubkey`, `AccountInfo`, `ProgramResult` types
- Typed `main()` signature: `main(programId: Pubkey, accounts: AccountInfo[], data: uint8[]): ProgramResult`
- Deserialization: parse raw `uint8*` input into typed args
- Account data read/write helpers

### Known BPF Constraints

These are hardware/VM limitations, not bugs in our toolchain:
- No floating point — use `int32`/`int64`/`uint64` instead of `number`
- No aggregate returns — structs can't be returned by value
- No function pointers — closures/callbacks won't work on older BPF versions
- 512-byte stack limit — large locals must use heap (arena)
- 32KB heap (Solana) — arena size must respect this

## Phase 4: Compile-Time Enforcement

| Pattern | Status |
|---------|--------|
| `async` / `await` / `spawn` | **DONE — hard error, FREESTANDING E01** (below) |
| Heavy string concat in loop | TODO — "repeated concat allocates from arena without free"; suggest a pre-sized buffer |
| Very large arena usage | TODO — "estimated arena usage exceeds MS_ARENA_SIZE" |

The two TODO rows are advisory only; programs work without them.

### FREESTANDING E01 — async is an error, not a warning

The freestanding runtime carries no dispatcher, no thread pool and no await slots, so async
constructs cannot lower there at all. Rather than let them reach codegen and fail as unreadable C,
the compiler refuses in-pipeline with a line/col diagnostic per site:

```
error: async/await is unsupported under the freestanding runtime: no dispatcher,
no thread pool, no await slots (FREESTANDING E01)
--> …/async.ms:1:16
```

Collection lives in `src/checker/freestanding.ms` (`collectFreestandingAsync`,
`FREESTANDING_ASYNC_MSG`), driven from `src/compiler/compile.ms` — sites are collected pre-transform
and reported post-DCE, so a module that is dead under the alive set costs nothing.

**Measured 2026-09-06 (mscF6)** on a 3-site probe (`async function` at 1:16, `await` at 4:15,
`await spawn` at 9:15):

| Command | E01 errors | exit |
|---|---:|---|
| `build async.ms --gc=manual` | **3** (1:16, 4:15, 9:15) | 1 |
| `build async.ms --os=bare` (gc implied) | **3** | 1 |
| `build async.ms --os=bare --gc=drc` | 0 | 1 — proceeds to the pre-existing bare+drc engine gap |
| `build async.ms` (host default) | 0 | 0, builds |

Since 2026-11-06 the gate keys on the target as well as the mode (`refusesAsync`,
`src/checker/freestanding.ms`): every `--os=bare` and `--os=solana` build refuses async, because
bare DRC has no dispatcher either, and `--mm=manual` refuses it on any target. The third row above
is history: guard `bareRefusesAsync` (bare, default mode) reports E01 on both marked lines, and the
same probe under `--mm=drc` on the installed build of 2026-11-06 (25b184cf867) reported none.

The language server reports the same sites as **warnings** (severity 2) when `build.ms` declares a
freestanding target via `lsp = { os, mm }` — see docs/PACKAGE.md "`lsp` — editor-only target" for
matrix. A project with no `lsp` section resolves to the host os and never to `manual`, so it gets
zero new diagnostics.

## Historical explicit-allocator proposal — not a current API

The following is an unverified design sketch, not a shipped allocator family, approved
implementation plan or current default-allocation policy. `ArenaAllocator`, the example
constructors and `msAllocWith` below must not be copied as available APIs. Actual mode/host
allocation is defined by the mode owners above; desktop manual allocation and bare static
arena allocation are different cases.

Allocator passed via constructor, stored as field — TypeScript-natural, not Zig-style pass-everywhere.

```ms
const arena = new ArenaAllocator(buffer);
defer arena.reset();

// Allocator passed once at construction, used internally
const pool = new ConnectionPool(arena, 10);
pool.connect("localhost");  // no allocator param needed
pool.connect("remote");     // pool.arena handles allocation

// Different allocators for different lifetimes
const globalArena = new ArenaAllocator(largeBuffer);
const tempArena = new ArenaAllocator(smallBuffer);

const config = new AppConfig(globalArena);       // lives for program lifetime
const request = new RequestParser(tempArena);     // freed after each request
defer tempArena.reset();
```

**How it differs from Zig:**

| | Zig | MetaScript Phase 5 |
|---|---|---|
| Allocator passing | Every method: `list.append(gpa, item)` | Constructor only: `new List(arena)` |
| Default allocator | None — must always pass | Global arena (Phase 1, implicit) |
| Syntax | `arena.create(T)` | `new T(arena)` |

Phase 5 adds the option for explicit control. The implicit global arena from Phase 1 remains as the default for code that doesn't need fine-grained allocation.

In C codegen terms:
- No explicit Allocator → `msAlloc()` (global arena, Phase 1)
- Explicit Allocator field → `msAllocWith(self->arena, ...)` (user-provided)

## What Already Works (no changes needed)

⚠ **Not re-measured 2026-09-06.** The 2026-09-06 pass measured the Phase 1 / Phase 2 / E01 rows
only; every row below is inherited from the original write-up and none of them was individually
probed. `console.log` + `string` are covered transitively by the green `--gc=manual` (now `--mm=manual`) hello build
(Phase 2 table); the rest are unverified.

| Feature | Why it works under --mm=manual |
|---------|------------------------------|
| `Result<T,E> + try` | Value type, no allocation, same as Zig error unions |
| `struct` (value types) | Stack-allocated, copied by value, no RC |
| `enum` | Integer constants, zero overhead |
| `match` expressions | Lowered to switch/if-else in Transform, pure control flow |
| `defer` | Already emitted as scope-exit cleanup in codegen |
| `move` | Bitwise copy + zero source, no RC |
| `Span<T>` | Already pointer+length, same concept as Zig slices |
| `extern` FFI | Direct C function calls, works on any target |
| `when (c) { … }` | Conditional compilation (`@target` retired 2026-08-09) |
| `@comptime` | Compile-time evaluation, zero runtime cost |
| Sized integers (`int32`, `uint64`, etc.) | Direct C types, no overhead |
| `unreachable` | Emits `__builtin_unreachable()` or abort |
| `interface` (heap ref type) | Arena-allocated, same pointer layout as the RC mode |
| `string` operations | Same `msString` type, arena-backed allocation |
| `Array<T>` operations | Same array types, arena-backed allocation |
| `console.log` | `msPrintln` provided by the `MSGC_MANUAL` branch of `runtime/core/system.h` (weak symbol, overridable) |

## Target Matrix

| Target | `--mm` | `--os` | Mode | Phase Required |
|--------|--------|--------|------|----------------|
| Desktop (current) | `drc` | `auto` | Full runtime | Already works |
| Desktop (manual) | `manual` | `auto` | Full runtime | Phase 1 (done) |
| Game engines | `manual` | `auto` | Full runtime | Phase 1 (done) |
| Cross-compile Linux | `drc`/`manual` | `linux` | Full runtime | Already works |
| Cross-compile Windows | `drc`/`manual` | `windows` | Full runtime | Already works |
| Embedded (ARM Cortex) | `manual` | `bare` | Freestanding | Phase 2 (mechanism done, link unverified — see Phase 2) |
| Kernel modules | `manual` | `bare` | Freestanding | Phase 2 (mechanism done, link unverified — see Phase 2) |
| Solana/SBPF | `manual` | `solana` | Contract | Phase 3a (infra done), 3b (DCE TODO) |
| WASM chains (NEAR, Cosmos) | `manual` | `wasm` | Contract | Phase 3b + WASM entry |
| Move (Sui/Aptos) | — | — | New backend | Future |

**Three runtime modes:**
- **Full runtime**: RC with the cycle collector, libc, module init system, mutable globals OK
- **Freestanding**: No libc, static arena, module init with guards, mutable globals OK
- **Contract**: No libc, no mutable globals, no init guards, no TypeInfo, flat DCE'd codegen

## RC ↔ Manual Interop (Mixed-Mode Libraries)

A library compiled with `--mm=manual` is importable from RC (`--mm=drc`) code. Types are layout-compatible (same `msString`, `msRefHeader` struct layout). The compiler auto-generates bridge code at import boundaries.

**Direction 1: RC → Manual (passing in)** — FREE. `msString` already has `ptr+len` inside.

**Direction 2: Manual → RC (returning)** — COPY. Compiler wraps arena-allocated return values into RC'd types via `msStringNew()`.

**Implementation**: Future phase, ~150 additional lines.

## Runtime owners

The native runtime lives under `runtime/`; use the tree itself instead of a copied file map.
Memory mode owners are `runtime/drc.h`/`drc.c` and `runtime/manualMm.h`, picked in `runtime/mm.h`; `runtime/manual.h` is the entry a manual build includes, and the rest of its runtime is the `MSGC_MANUAL` branches of `runtime/core/system.h`; HCR architecture is in
[HCR.md](HCR.md). A source path identifies implementation, not a host/ABI or safety certificate.
For retained addresses, callbacks and mixed ownership, use the independent obligations in
[Advanced contracts](CONTRACTS.md).

## References

- Standard reference `--gc:none`: same .c files, `#ifdef nogc` branches
- Standard reference `--os:any`: skips main(), stack init, thread init
- Zig allocator: `std/mem/Allocator.zig` — vtable pattern, explicit passing
- Zig arena: `std/heap/arena_allocator.zig` — bump pointer + linked buffer list
- Zig slices: `[]const u8` — non-owning view, zero-copy ops
- Solana SBPF: 32KB heap, 200K-1.4M compute units, `entrypoint()` ABI
- sbpf-linker: ELF → SBPF V0 bytecode transformation
