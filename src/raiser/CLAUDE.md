# Raiser VM — bytecode executor

The VM that runs Raiser bytecode: `@comptime` blocks and macros, and whole programs under `msc run --target=raiser`. AST → bytecode is `src/codegen/raiser/` (its own CLAUDE.md). Roles, memory model, std tiers, measured status and what is not built: [`docs/RAISER.md`](../../docs/RAISER.md).

## Files

| File | Holds |
|------|-------|
| `bytecode.ms` | `RaiserOpcode`, `RaiserInstruction`, ABC / ABx / Ax operand helpers |
| `value.ms` | `RaiserValue`, array, object and string heaps (rc, color, free list), `rcIncref` / `rcDecref`, `copyGraph` |
| `valueCopy.ms` | `copyTypedValue`: runs the copy plans `CopyValue` carries |
| `module.ms` | `RaiserFunction`, `RaiserModule` |
| `regs.ms` | register layout: class inference and the operand verifier; a register number is its slot in the frame, and a call site names where its arguments sit; the callee frame starts at the caller's frame end and takes a copy of them |
| `memory.ms` / `vmString.ms` / `vmSeq.ms` | VM memory at host addresses (regions, size-class heap, ref cell header), the string cells and the typed array cells (`{len, p, meta, base}` over a `{cap, data}` payload, element width in `meta`, a view pointing into its base payload) built on it |
| `ledger.ms` | live-0 audit: finds heap items whose count exceeds the references that remain |
| `vm.ms` | dispatch loop, strands and scheduler, futures, safepoints, loop budget |
| `orc.ms` | `orcRegisterCandidate` / `orcCollect`: the registered-root cycle collector |
| `context.ms` | persistent context across module executions: the embedding API |
| `hostRegistry.ms` / `marshal.ms` | `CallHost` name → function table; box / unbox at the host boundary |
| `hostTable.ms` | the std host bridges every run registers |
| `bigint.ms` / `bigintHost.ms` | bigint operations over the canonical hex text; their host bridges |
| `nativeBridge.ms` / `nativeMap.ms` | loading a library's native bridge table (`msRaiserBridges`); native Map and Set callbacks for scalar keys and values |
| `layout.ms` / `objectCell.ms` | where a class's fields sit in its cell (`VmLayout`); the object cell: reference header, then the laid-out fields |
| `layoutC.ms` | tests that `VmLayout` equals the C compiler's layout |
| `artifact.ms` / `chunk.ms` / `fingerprint.ms` | a saved program: the chunk manifest, the per-module chunks and their linker, the runtime fingerprint it records |
| `registry.ms` | a running program's symbols across in-place reloads: call cells, global slots |
| `wire.ms` | the Node wire metadata keys shared by the wire writer and the child-traversal bridges |
| `disasm.ms` | bytecode printer |

## Rules

- **The VM knows no AST** — `src/raiser/` never imports a node type; codegen hands it a `RaiserModule`.
- **Dispatch is one `switch (op)` in `vm.ms` over packed instruction words, one arm per opcode** — the `while (true)` around it is marked `@computedGoto`, so the C backend jumps through a table of label addresses.
- **Every program runs placed** — the bytecode carries every count (`RcInc`, `RcDec`, `WasMoved`, `DestroyValue`); the VM only holds and releases box shells. `comptime` (the macro engine, the default of `createVM` and `execModule`) skips timers, spawn and the ledger audit; the CLI and `createContext(false)` run with the audit, which in a build that keeps the ledger collects the registered cycle roots once right before it.
- **A string is an msString value in VM memory** — its handle is the address of the (len, payload) pair with the heap kind in the low bits; run-time strings are counted cells on the strand's `VmMemory`, constants sit in the process-wide constant segment, and read-only operations run the C string runtime on the stored value in place. A boxed host function gets text through `unboxString` (a copy) and returns it through `boxString`.
- **An in-place bridge reads a string's bytes or a numeric array's elements where the VM keeps them** — `hostArgText` / `hostArgElems` / `hostArgBytes` give `(address, length)` with no copy, and `hostReturnBytesToFill` / `hostReturnTextToFill` hand it a fresh result to write into. An array of another class or width is a fatal error naming the bridge, never a silent copy. A view is valid only until the bridge returns, so an in-place bridge that tries to run the VM again (`vmCallFunction`, `vmReleaseHeaps`) is refused before any instruction runs.
- **A bigint is a string cell whose header carries `BIGINT_TYPE_INDEX`** — it holds the canonical text `bigint.ms` computes on; counting, copying and freeing treat it as a string cell, while `handleKind` reads it as `RaiserValueKind.BigInt`, so `typeof`, a union member check, a union's destroy and a comptime result tell it from a string, as C's `msBigInt` cell carries its own type info. A host bridge reads it with `heapBigIntText` and builds one with `heapAllocBigInt` (`bigintHost.ms`; corpus `bigintUnionKeepsItsKind`).
- **Strands share the program's heap and global slots, so a crossing adds no copy** — a spawned strand runs on the heaps and globals of the strand that started it and reads its closure env in place, as a C task reads the one module state (`vm.ms` tests "a global a spawned strand writes is what its parent reads next", "a spawned strand reads its parent's captured env, not a copy"). A value settles into a future and is read back through `futureCarry`, which hands a reference over as it is and copies only a value-type object that was not moved, because value semantics asks for that copy. `copyGraph` stays for the host boundary (`marshal.ms`) and for a carry between two different heaps.
- **A parked strand rewinds to its `Await` and runs it again on resume** — no partial-instruction state is saved anywhere.
- **`Halt` with `b = 1` skips the strand drain** — that is `process.exit`; a plain `Halt` lets the remaining strands finish first.
- **The budget counts back-edges, not instructions** — `loopLimit` (default 10M, `--max-vm-iterations=<n>`) counts backward jumps; recursion is capped by `MAX_CALL_DEPTH`; `vmCallFunction` resets the count, so each macro call gets a fresh budget.
- **A std operation lands in the lowest tier that can express it** — VM opcode for representation only, host bridge in `src/raiser/hostTable.ms` only with a written reason, portable MS otherwise.
- **`cmdRunRaiser` prints the program's output after the VM stops** — a run that hangs prints nothing; `timeout` it before reading silence as a crash.

## Tests

```bash
msc test src/raiser/value.ms           # heaps, RC, copyGraph
msc test src/raiser/vm.ms              # hand-built bytecode through the VM
msc test src/codegen/raiser/eval.ms    # parse → check → transform → codegen → VM
```
