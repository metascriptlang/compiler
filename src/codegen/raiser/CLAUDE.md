# Raiser Codegen — AST → bytecode

Compiles the placed AST into Raiser bytecode: `parse → check → transform → analyze → Raiser codegen → Raiser VM`. `lowerForRaiser` runs `transformForRaiser` then `analyzeForRaiser` (`rgen.ms`), so Phase 4 places lifecycle operations; only C/JS emission is skipped. Preserve that placement boundary when changing lowering, because the VM does not reconstruct AST lifetime decisions. What each node kind emits is in `expressions.ms` and `statements.ms`, the emit helpers in `context.ms`, the opcodes in `src/raiser/bytecode.ms`.

## Files

| File | Holds |
|------|-------|
| `context.ms` | `RaiserFuncMap`, the state of one image (a project, a chunk, the comptime engine), and `RaiserCompState`, the state of one routine; emit helpers, register allocator, loop and scope state |
| `expressions.ms` / `statements.ms` | `compileExpr` / `compileStmt` |
| `rgen.ms` | `generateRaiser`, `generateRaiserProject`, class compilation, tests |
| `eval.ms` | full-pipeline evaluation and its tests |
| `valueCopy.ms` | static `Type` → flat `RaiserCopyPlan`, `CopyValue` emission |
| `layout.ms` | `VmLayout` of a type and a class cell, built once per type |
| `packedValues.ms` / `packedCalls.ms` | packed struct and `Maybe` values in frame blocks and cells; calls that pass and return them packed |
| `drcLower.ms` / `drcRows.ms` | the analyzer's ownership calls compiled to VM operations; the runtime-routine rows they key on |
| `lentFirst.ms` | the first parameter of a `Borrow`-returning routine passed as its place |
| `nativeBridge.ms` | the native routines a program demands and their bridge signatures |
| `exportLink.ms` | links an `extern` to the export of another module that defines it |
| `chunks.ms` | one chunk per module and the linker that builds a `RaiserModule` from them |

## Rules

- **AST knowledge lives here, the VM has none** — this directory imports the types of `src/raiser/bytecode`, `value` and `module` and hands over a `RaiserModule`; `src/raiser/` never sees a node.
- **A site known bad at compile time queues an error and emits `Trap`; in the program's own code the error stops the build, in a std body it stays a `raiser warning`** — unresolvable identifier, unsupported node kind, `new` without a constructor, unsupported compound-assign or update target (`queueRaiserCompileError`, `context.ms`). The program's own code fails as a C codegen error does, so the author meets the site at build time instead of on the path that reaches it; a std body (a std module, or a body compiled on demand from a call into std) keeps the warning and the `Trap`, because a demanded std body can hold a site its run never reaches. A call the Raiser cannot run is refused even from std, at the outermost call into std (`docs/RAISER.md`). Reaching a `Trap` at runtime is a fatal vmError, not a catchable raise.
- **Collection order defines `funcIdx`, and `projectDecls[funcIdx]` must describe that same declaration** — functions and enums of all modules first, then classes (methods before their constructor); bodies compile on demand (`resolveRoutine → demandBody(funcIdx)` fills `functions[funcIdx]` in place), so a body nobody demands is never compiled and its warnings never fire.
- **Routines and locals are found by the Symbol the checker bound** — a function, a method, each overload, a class's `<Class>_new` and `<Class>_init` by the class Symbol for its first constructor body, each later body's own pair by that body's routine Symbol, and `<Class>_init` also by the constructor's Symbol `super(...)` binds, a local by its declaring Symbol; a name with no routine Symbol finds nothing, and a call through a name a local or parameter binds is a closure call, whatever routine shares the spelling (corpus `258-classMethodOverload`, `localNamedLikeAnExtension`, `constructorBodiesAreRanked`).
- **Each module-level variable owns one VM global slot** — initializers run in dependency order, an imported module initializes once per project run, the entry module last.
- **`CopyValue` gives arrays and structs value semantics** — every compiled function carries a flat copy-plan table, applied at assignment, argument, return and container-store boundaries; shared references and `Span` are preserved. A value union (`struct X = match`) plans as one arm plan per discriminant value and is copied by the arm its runtime discriminant selects; an assignment over one rebinds to a copy, because the arms differ in shape. An ordinary union of a struct and a class (no `match` declaration) whose arms share a string or boolean literal field plans as `Literal`: the copy picks the arm whose literal equals the runtime field, so the struct arm is copied and the class arm stays shared.
- **A by-value struct parameter is snapshotted at routine entry** (`lowerValueParamSnapshot`, the pass the JS backend runs): `p = p` rebinds the parameter to a copy, so a write through a `ref` argument, a global, an element or a field cannot reach it; a body that cannot run other code keeps the caller's object.
- **An assignment into a location that already holds a struct or an array writes into that object** (`emitValueAssign`, NIM-REF CG-40) — an element, a field, a global or local binding, `p[]` and a `ref` parameter, so every pointer to the location keeps seeing it; an array takes the source length first; a parameter or a for-of binding is a view and rebinds; an empty location takes a copy.
- **A pointer or `ref` to anything else is a location value** (`RegAddr`, `GlobalAddr`, `ElemAddr`, `FieldAddr`; the reference VM's `rkRegisterAddr` / `rkNodeAddr`, vm.nim:927-979): `HiddenAddr` takes it (`AddrReg` … `AddrField`), and `HiddenDeref`, `p[0]`, an assignment, `+=` and `++` go through it (`LoadDeref`, `StoreDeref`). `transformForRaiser` runs `insertVarParamDerefs` last, so a `ref`/`out` argument arrives as `HiddenAddr`; a host call still receives the value. A location keeps the array or object it points into alive under ORC (`heldHandle`).
- **The first parameter of a routine that returns a `Borrow` passes as its place** (`lentFirst.ms`, the lent-first convention the C backend follows in `shouldIndirectParam`): after the analyzer, every call hands over argument 0 as `HiddenAddr`, a value that is no place through a frame temporary of the caller, and the body reads the parameter through `HiddenDeref`, so the borrow it returns points at the caller's value and never into the callee's frame (corpus `borrowOutlivesCalleeFrame`, `1135-borrowReturnByValueFirst`).
- **Every strand reads and writes the one set of global slots** — as a C task reads the one copy of module state, so a write after `spawn` is what the task reads (`src/raiser/vm.ms` test "a global a spawned strand writes is what its parent reads next").
- **A spread is compiled where it stands** — its source runs once, in source order, and only on the branch that holds it (corpus `spreadArgumentEvaluationOrder`); array insertion goes through the VM `push` builtin.
- **Loops and generators arrive lowered** — `for` and `for..of` go through the loop lowering C uses, and a `function*` through C's generator lowering, before lambda lifting, so ranging a `Map` or a `Set` runs their generators as state machines, and a closure made in a loop body gets the env of its own iteration; a labelled `break` or `continue` jumps to the loop carrying the label. The native `for` / `for..of` compilation serves only the untransformed `rgen.ms` path.
- **Pending generic instances attach to their owning module before macro expansion and Raiser lowering** — on-demand compilation is scoped to the project image and restored afterwards.
- **A function value is a closure pair `{ fn: funcIdx, env }`, `env = -1` when nothing is captured** — `compileClosureCall` branches on it at runtime and appends the env as the LAST argument, so it lands at `R[arity]`; a function identifier inside an expression stays a raw integer.
- **A method is a top-level function that takes `this` as parameter 0** — a call is a `CallDirect` of it, or of the transform's `msDisp_<method>` dispatcher when the method has overrides (`buildDispatcher`, `methodDispatchLower.ms`: one `BrNotInstance` and one `CallDirect` per override, most derived first, the base method last; handoff `raiserVirtualDispatch`); `<Class>_new` creates the object, stores default properties, runs the constructor body and returns `this`, a bare `return` in that body included (corpus `ctorEarlyReturn`).
- **An object keeps the class it was made with** — `<Class>_new` makes it with an entry of its function's class-type table (class key and the keys of its bases, the per-function idiom of the copy plans); `instanceof` and a checked `as` test that entry, a strand copy and a value copy keep it, and a failed checked `as` is fatal as on C.
- **`super(...)` calls the parent's `<Class>_init(this, args)`** — the parent's default properties and constructor body on the same object; a call to a method that has overrides goes through the dispatcher (NIM-REF CG-17), other method calls stay direct.
- **A condition jumps, it does not become a bool** — `condJumps` (`expressions.ms`) serves `if`, `while`, `for`, `do..while` and `?:`: a comparison is its compare-and-skip opcode plus one `Jump`, `!` flips the sense, `&&` and `||` chain jumps, and any other value is tested by its ToBoolean (`BTruthy`: nil, 0, empty string, NaN and 0.0 are false). Skip polarity is never inverted, so a float compare with NaN keeps the meaning of its value form. The reference materialises the bool and takes a conditional jump on it; the VM here has compare-and-skip instead, and the value form of `&&`/`||` is unchanged.
- **A value bound for a known register is computed into it** — `landResult` (`context.ms`) aims the last instruction of the expression at a call argument slot, a local assignment target or a branch result when that instruction reads its operands before writing and no jump of the expression lands past it; otherwise it emits the `Move`. A body whose last instruction is `Ret` and which no jump reaches past gets no second `Ret nil` (`emitImplicitReturn`). Both scans list their opcodes by name: a new compare-and-skip opcode joins `skipsInstructions` and a new result-writing opcode joins `writesResultAfterReading`, because a skip left out lets a merge of branches be retargeted.
- **Registers are a bump allocator reset after every statement** — `resetTemps` after each statement of a block, a switch case and the module's top level keeps the locals in scope and the registers the enclosing statement holds and reclaims the rest; the value of a `return` inside a `try` stays taken while that finally is compiled, because the Ret runs again after it (corpus `registersOutliveTheirStatement`). So a frame grows with the locals a block declares rather than with every temp of the body (corpus `wideBodyReusesStatementTemps`). The reset is one watermark for all classes: the registers of other classes a local skips over stay taken until its block ends (void's `shaderBuild` macro body: 3034 registers, 10769 before, for at most 296 live locals, measured 2026-11-03).

## Not handled

Each probed on `msc run --target=raiser`:

- `static` fields — `cannot evaluate '<Class>' at comptime: symbol kind is Class` (not re-probed since static methods were fixed). A static method compiles with the class that declares it (`declaringClassOf`, `eval.ms`): corpus `comptimeCallsStaticMethods` prints `x! y! o!k | x!` on the raiser cell and at comptime (2026-11-07).
- A string index — `s[1]` stops with `expected an array, got value kind String` (a `for..of` over a string runs: `abc`, measured 2026-10-06).

## Tests

```bash
msc test src/codegen/raiser/rgen.ms    # parse → codegen → VM
msc test src/codegen/raiser/eval.ms    # parse → check → transform → codegen → VM
msc test src/test/handoff/raiserProjectImage.ms   # checked module graph → project image → VM
```

## Not verified here

The three test commands pass. The rules from "Each module-level variable" to "Pending generic instances" are carried over from the previous text and were not exercised one by one.
