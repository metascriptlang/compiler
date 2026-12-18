# MetaScript Metaprogramming

Compile-time code execution and AST manipulation. Macros are **normal MetaScript code** that imports from `std/meta` and runs in the Raiser bytecode VM during compilation. No special macro API — the compiler's own typed AST is the macro author's API.

## Expansion boundary, not a compile-time-only Node type

`Node` (from `std/meta`) is the type a macro receives and returns, and a macro runs only while compiling: the expansion reaches codegen, the macro does not. The type is an ordinary class, not a compile-time-only one: a program that calls `createNodeAt(NodeKind.NumberLiteral, …, makeLoc(7, 9))` and prints `n.location.line` builds and prints `7` on C and on `--target=js` (measured 2026-10-04 on tree `fa27682b2a79`), and the compiler itself holds `Node` values at run time, so a leftover `Node` is not refused at codegen. What holds is the cost: a program that uses `std/meta` only inside macro bodies emits nothing from it on C, on the host and on `--os=solana`, while a program that calls a `std/meta` function at run time emits the module (guard `src/test/guard/metaModuleEmitsNothing.ms`). The JS bundle still carries `std/meta` (22,978 of 179,511 bytes of `console.log(0)`, measured 2026-10-04): the JS backend has no dead-module elimination (NIM-REF CG-15). The rest of this section preserves the historical intended model; only this paragraph was re-measured at that tree.

Multiple sources produce `Node` values — all follow the same rules:

```ms
import { Node, NodeKind, createNode } from "std/meta";

// All of these produce Node — all compile-time only:
const el = <View><Text>hello</Text></View>;           // JSX → Node
const tmpl = quote { const x = 42; };                 // quote → Node
const node = createNode(NodeKind.BinaryExpr, ...);    // manual → Node

// Macros consume Node and return runtime AST. Macros are called BARE —
// `@name(...)` in expression position is a parse error (measured 2026-09-08):
const app = jsx(el);               // Node → runtime code
const code = inject(tmpl);         // Node → runtime code

// Same Node, different macros, different output:
const webApp = webJsx(el);         // → DOM calls
const nativeApp = nativeJsx(el);   // → UIKit calls

// Direct application (most common):
const app = jsx(<View><Text>hello</Text></View>);

// Macro pipelines — a macro can return Node (still compile-time), not just runtime:
const raw = <View><Text>{count()}</Text></View>;   // Node
const validated = addAria(raw);                     // macro returns modified JSX → still Node
const optimized = staticAnalysis(validated);        // macro returns modified JSX → still Node
const app = render(optimized);                      // macro returns runtime code → Element
```

`@name` is reserved for two other things: decorators on a declaration (see "Decorators" below) and compiler directives (`@include("x");`, see Tier 3).

The old “zero Node at codegen” goal is not an enforced universal contract; the measured
paragraph above explicitly demonstrates runtime Node use. The following is the **historical
intended erasure model**, not an additional checker guarantee or current support checklist.
Use the authoring standard's [macro recipes](LANG-PREFERENCE.md#13-compile-time-code-macros-and-jsx) and
[bounded evidence rules](CONTRACTS.md) when changing this boundary.

### Historical intended erasure model

1. **Checker** recognizes `Node` type as compile-time only (like in standard reference implementations)
2. **Propagation** — any function/interface containing `Node` in its signature becomes compile-time only
3. **Macro expansion** (top-to-bottom) — when a macro argument is a const identifier whose initializer is a `Node` value, the initializer AST is inlined as the macro's argument
4. **Chaining** — if a macro returns a `Node` value (e.g. modified JSX), the result stays as a Node const, available for the next macro. If it returns runtime code, the result becomes runtime.
5. **Re-expansion** — after each macro expansion, the output is re-walked for nested macros/JSX (depth-limited)
6. **Erasure** — after all macros expand, `Node`-only const declarations are erased from the AST
7. **Safety net** — any `Node` surviving to codegen = compile error: *"compile-time Node not consumed by a macro"*

**Ordering**: a module-level Node const (`const el = <View/>`) is classified when declarations are collected, so a macro argument may name one declared later in the module. Inside a function body declarations are checked in source order, so a local Node const must precede the macro call that consumes it.

A stored AST template and a runtime value are different uses. Explicit macro calls such as
`jsx(el)` consume the template; ordinary runtime use must not be advertised as forbidden
merely because the type is also used by the macro engine. The former reference-parity and
line-count table did not establish that boundary and is retired.

## Architecture

```
macro.ms  -> [Parse] -> [Check] -> [Transform] -> Raiser VM (compile-time)
                                                       |
                                                 receives target Node
                                                 returns modified Node
                                                       |
app.ms    -> [Parse] -> [Check] -> [MacroExpand] -> [Transform] -> [Analyze] -> [Codegen]
                                       ^
                                  find @macroName on declaration
                                  inline Node const arguments
                                  load macro .ms -> eval in Raiser
                                  pass target Node -> get back modified Node
                                  splice result into AST
                                  erase consumed Node consts
```

Macros live in **phases 1-3 only**. Fully type-checked MetaScript, never reaches C/JS codegen. The Raiser VM is dynamically typed at runtime, but the source was already validated by the checker — same model as TypeScript (and Haxe).

`std/meta/node.ms` is the **source of truth** for `Node`, `NodeKind`, `NodeData`, all `*Data` type aliases, `Type`, `TypeKind`, `Symbol`, `SymbolKind`. The compiler's `src/ast/node.ms` re-exports from it via `export * from "../../std/meta/node"`. Macro authors import from `std/meta`, which re-exports `./node` plus the compile-time queries below. `currentFile`, `readFile`, `exec` and `error` are declared there but not exported: `import { currentFile } from "std/meta"` fails with `Module 'std/meta' has no export 'currentFile'` (measured 2026-09-24). Compile-time file access goes through `std/fs`.

### Build inputs and build settings (measured 2026-09-24, `src/test/nativeBuildBoundary.py` group `comptime-cache`)

- **A file read at compile time is a build input.** Every `readFile` path a `@comptime` block or macro touches enters the project cache, whether the read succeeded or not. Editing, creating or removing the file rebuilds; an unchanged tree stays `Up to date`.
- **`-d:name=value` is part of the build identity.** Changing a value rebuilds, so a `when (tier == 2)` branch and a compile-time `define` read never go stale.
- **`define(name)`** returns the `-d:` value of `name`, or `""` when it is not set.
- **`expansionFile()`** returns the absolute path of the module being expanded: in a macro body, the file that calls the macro, not the file that declares it; in a `@comptime` block, that block's own file. A macro resolves a path its caller wrote relative to that caller with `join(dirname(expansionFile()), path)`, whatever directory msc runs from.
- `define` and `expansionFile` exist only at compile time. Calling either from runtime code is not diagnosed yet: the C build fails in `std/meta/index.ms` on an undeclared `msMetaDefine`, and the JS build succeeds and breaks when the call runs.

This direction (std/meta → src/ast) means the AST type definitions ship with the compiler distribution — `src/` is not deployed.

## Tier 1: @comptime — Compile-Time Evaluation

**Status: DONE (MVP)**

Evaluate a block at compile time; the result replaces the block in the AST as a literal.

```ms
const SIZE = @comptime { return 4 * 1024; };           // -> 4096
const GREETING = @comptime { return "hello world"; };  // -> "hello world"

const TABLE = @comptime {
    const items: number[] = [];
    let i = 0;
    while (i < 10) { items.push(i * i); i = i + 1; }
    return items;
};
// -> [0, 1, 4, 9, 16, 25, 36, 49, 64, 81]
```

Supports: number, string, boolean, null, array, object returns. Each maps to the corresponding literal AST node.

The block runs on the Raiser with the Raiser's std whatever the build target. A `Map` or `HashMap`
built and ranged inside it folds on C/ORC/danger/JS/ESM/Raiser. Measured on Windows x64,
source tree `100fe9f96348`: `comptimeMapOnEveryTarget` prints
`total=1 weighted=44 hashed=7 keys=a,bb` on all six lanes; its SAN cell exits 0 without
an ASan/ledger report. Together with generic type-parameter and imported-helper scope
variants, the focused matrix is `21 pass · 0 fail · 0 xfail · 0 xpass`.
The prior C `Map.set` failure (`Ambiguous call to overloaded extension method 'push'`)
came from instantiating a VM std helper in the target backend's module context.
The existing engine body-context callback now selects the VM's own prelude for std
modules; user-module defining contexts are unchanged.
A separate native `Set<int32>([3, 3, 4])` comptime probe still stops during lowering at
`extension call '.add' reached lowering without its resolved symbol`; Set constructors
and other `this`-extension constructors were not verified on the other backends here.

A `@comptime` block also gets the checker context a macro body gets, so the typed queries of Tier 2 answer inside one (landed 2026-09-12). Measured 2026-09-13 against a class `Later` declared in the same module: `getTypeImpl(bindSym("Later"))` → `Struct` (the `Ref` is peeled), `getImpl(bindSym("Later"))` → its `ClassDecl`, `resolveType("Later | null")` → `TypeUnion`, and `typeKind(resolveType("int32"))` → `Int32`.

### `@comptime` functions

A function marked `@comptime` runs only while compiling: each call is evaluated where it is written and replaced by its value, so `export const PROGRAM: uint64 = digitSum("2222");` is the constant `198535` in the emitted C and JS and builds under `--os=solana`. Every argument must be a compile-time value — a literal, a module-level `const` built from literals, or an expression of those; a parameter, a local or a module `let` is an error at the call. Calls inside other compile-time code (a `@comptime` function body, a `@comptime` block, a macro) run in the evaluator and are not checked this way. An overloaded `@comptime` function is refused, because the evaluator keys routines by name.

Measured 2026-10-03 on `wt/comptime-calls`: corpus `1054-comptimeCallFolds` prints `program=198535 named=198535 joined=198535 key=7,14 weight=30 nested=20 chain=18 local=42` on the c, orc, danger, js, esm and raiser lanes, with no call left in the emitted C. Not done: a `@comptime` function that stays reachable (exported from the entry module, or used as a value) is still emitted as run-time code.

A folded call passed to a macro keeps the call's type when the macro hands it back, as the same program without the macro does: with `macro same(x: Node): Node { return x; }`, `lengthOf(keyOf(1))` reads `keyOf`'s `Key.bytes` as `uint8[4]`, `let wide = same(big())` with `big(): int64` takes `5000000000`, and `same(small())` with `small(): float32` stays `float32` (`number` into it is refused). The value is re-checked against that type, so a macro may still edit it; an edited copy is checked as a new node. Measured 2026-10-06 on `wt/solana-checker-15`: corpus `foldedValueThroughMacro` prints `4 5000000000 0.75 6000000000 200` on C, JS and the Raiser.

### Planned enhancements

1. **Scope capture** — read surrounding `const` declarations (immutable values only)
2. **Type inference** — propagate result type back to checker
3. **Statement-position** — `@comptime { assert(SIZE > 0); }` as compile-time assertions
4. **@compileError** — static error reporting from compile-time code

## Tier 2: Macros — Typed AST Manipulation

**Status: DONE** — parsing + eager expansion in `checkCallExpr`, cross-module macros, `quote`/splice, and JSX consumption all landed. JSX macros are verified end-to-end to native (`jsxMacroNative.ms` / `jsxDomNative.ms`, `std/meta/jsxDom.ms`); macro bodies navigate JSX array fields (`for..of`, indexing, `.length`).

Macros receive `Node` values (AST), walk them node-by-node, analyze/reclassify/restructure, and return transformed AST. The compiler's own typed `Node` is the macro's input and output. `node.nodeType` gives type info after phase 2. Exception: a bare module-level statement that calls a macro imported from an already-checked module expands while declarations are collected, so the declarations it emits are visible everywhere in the module; its arguments arrive untyped (no `nodeType`, no `resolvedSym`). Read types there through `getTypeImpl`, `getType` or `bindSym`, and literal values through `intValue` / `floatValue` / `stringValue`.

### Macro body scope

An imported macro's type annotations use its declaring module's checked scope.
A caller's `import { Node as DomNode }` does not replace the macro's `std/meta.Node`,
whether the imported class is ordinary or `extern`. Explicit expansion-site queries
remain distinct; see [binding symbols](#binding-symbols-from-a-macro-body-bindsym).

Measured 2026-10-05 with the candidate for `365a9bbb`: corpus
[`1028`](../src/test/corpus/programs/1028-macroBySymbolAcrossModules/main.ms)
prints `1 2 2 2 1 2 7` on C and JS, covering both aliases, a typed macro local,
bare statement/expression/generic calls, and the caller's own runtime class value.
The previous compiler rejects the same program with five macro-body type errors.
Existing private/generic bound-symbol, export-star and nested-decorator consumers
also pass C/JS; the nested decorator's dynamic caller query still prints `scoped=4`.
Not measured here: packed/standalone prelude scope, ESM, ORC, SAN or a full language suite.

Integration check, 2026-10-05 on compiler `3fab156a`: macro-body checking rejects
an unguarded computed binding used as a non-null callee, and a raw integer used
for an enum-valued declaration field. These are invalid producer inputs, not
loss of the declaring module's private-field access. The API contracts remain
in `std/meta/index.ms` and `std/meta/node.ms`; do not bypass their nullable or
enum types to make an expansion test pass.

With the producer inputs corrected, the same compiler runs a declaration splice
at module scope and inside a function on C and JS (`4`, then `7`); a guarded
caller-visible computed binding prints `8` on both, while the absent binding
reports the macro's single explicit error. Handoff `bindSymGeneric` is 3/3 and
`fieldVisibility` 13/13, including the ordinary-caller private-access refusals.
This focused check is not a fresh full-suite or SAN verdict.

The flag wire is a set, not an enum ordinal. `valueToNode` in
`src/compiler/meta/bridge.ms` preserves the allowed `StaticStorage` member of
`Node.flags`; it does not copy processing flags from macro output. Reading the
old ordinal protocol dropped a typed static flag, so the generated initializer
ran once per call rather than once per site.

Measured 2026-10-05 with the corrected decoder: corpus 704/705/706 prints each
unchanged PASS oracle on C DRC, C ORC and JS; private-field corpus prints its
unchanged oracle on those three cells and Raiser. The macro boundary handoff is
5/5, including refusal of generated expressions carrying forged processing
flags. Raiser still fails the existing static-hoist oracles (704 builds=5,
705 builds=17, 706 builds=9); those existing xfails were not removed. Full SAN
and the integration gate are separate checks.

### The Core Concept: AST In -> Manipulate -> AST Out

A macro is a function that receives `Node`, inspects it however it wants, builds new `Node` trees, and returns the result. The returned AST replaces the original in the compilation pipeline.

```
User writes:        const el = <View style={s}><Text>hello</Text></View>;
                    const app = @jsx(el);
                                      |
                              Macro expansion inlines el's JSX AST
                                      |
                                      v
                    +-------------------------------------------+
                    | User's macro receives JSXElement node     |
                    |                                           |
                    |  1. Walk JSX children                     |
                    |  2. Identify <View> -> platform element   |
                    |  3. Extract style attribute                |
                    |  4. Detect "hello" is static text         |
                    |  5. Build: makeElement("View")            |
                    |     + bindProps(el, {style: s})           |
                    |     + insertChild(Text, el)               |
                    |  6. Return non-JSX AST (runtime code)     |
                    +-------------------------------------------+
                                      |
                              el const erased (was only macro input)
                                      |
                                      v
Compiler continues: [Transform] -> [Analyze] -> [Codegen]
                    (zero Node values remain)
```

### Macro Invocation Forms

Macros can receive any `Node` type as argument — functions, expressions, JSX. Every form is a bare call, except a macro whose first parameter is `this` (below):

| Form | User writes | Macro receives |
|------|------------|----------------|
| Function | `effect(() => { body })` | `ArrowFunction` node (params + body) |
| Expression | `validate(x + y)` | `BinaryExpr` node |
| JSX | `jsx(<View>...</View>)` | `JSXElement` node |
| Const ref | `jsx(el)` where `const el = <View/>` | `JSXElement` node (inlined) |
| Computed key | `styles({ [screen.wide]: { width: 280 } })` | `ObjectLiteral` whose property is a `ComputedProperty` node |

A computed key whose expression is not a string literal is kept for the macro (measured 2026-10-15 on C, JS and the Raiser, corpus `macroReadsComputedKey`): `keys[i]` is `"__computed__"` and `properties[i]` is `{ kind: NodeKind.ComputedProperty, computedKey, computedValue }`. `computedKey` is the expression as checked, so `getImpl(computedKey.object)` on `[screen.wide]` returns the `VariableDecl` of `screen`, at the top of the argument and nested two objects deep; two computed keys are two properties. Outside a macro argument such a key is an error (`docs/LANG.md`, Structs, Computed keys), so a macro that keeps a `ComputedProperty` in its output gets that error at the key. `["lit"]` is the plain key `lit` and arrives as one.

A macro whose first parameter is written `this src: Node` is also reached by a dot call: `cards.whereM(fn)` is `whereM(cards, fn)`, the receiver is argument 1 and `getType(src)` answers its checked type. A method of the receiver, or a function-typed field of the same name, wins; a non-function field of that name does not block the macro; an extension function of the same name on the same receiver is an error ("both a macro taking this receiver and an extension"), not a pick. A macro without `this` stays bare-call only. Measured 2026-11-12 on C, `--danger`, JS, ESM and the Raiser (corpus `methodCallReachesMacro`, `methodCallMacroReadsCalleeSymbol`; handoff `macroMethodCall`): `cards.whereM(c => ...)` prints `method macro ran`; the macro's `getType(src)` is `Table<Card>` for an identifier, a member chain (`holder.cards`), a call result (`makeCards()`) and a generic class `Box<Card>`; a struct or class receiver arrives as an object type with its field list (`{column,owner}`); the method and the function-typed field print `real method` and `field fn`; `client.run(moveCard, {...})` expands to a generic call and prints `sent moveCard`. `this` is only the first parameter and only as `this name`: `this ref`, `this typeof T` and `this:` on a macro are parse errors.

A macro declares type parameters like a function, `macro where<R, K>(this t: Table<R, K>, f: (row: R) => boolean): Node`, and a macro argument is checked against its declared formal before expansion when that formal is a function type or mentions a type parameter. The parameters bind in argument order, the receiver first, so `cards.where(c => c.column == "todo")` types `c` as the row of `cards` and `cards.where(c => c.colum == "todo")` is the ordinary "no property" error at `c.colum`; context-sensitive arguments (an unannotated lambda) are checked after the others, as a generic call orders them. An argument whose type cannot bind a parameter, or a lambda of the wrong result type, is an "Argument type mismatch in 'where' arg N" error. Inside the body such a formal is a `Node`, as every parameter is, and `getType` of the lambda's parameter answers the row type. The formal is resolved in the macro's own module, so the caller need not import what it names; one that does not resolve is an error at the call. Any other declared parameter type keeps its meaning (the body's parameter type, no expected type for the argument), and an untyped `fn: Node` argument is checked with no expected type as before. A call inside a generic function whose arguments are still parametric defers and expands once the function is instantiated, its lambda unannotated until then. Pins: corpus `macroLambdaContextualType` (C, JS, Raiser), handoff `macroLambdaContext.ms`, fmt `macroReceiver`. Not covered: a declared parameter type that is neither function-typed nor mentions a type parameter is still the body's type, not a Node, where the reference makes every macro parameter a node.

Two forms that older revisions of this table listed do **not** exist (measured 2026-09-08): `@log class Foo {}` does not pass the class to `log` (`Macro 'log' expects 1 args, got 0`), and `@routes { … }` parses as a decorator on a block statement and passes nothing. Attaching behaviour to a declaration is the job of decorators, below.

The function form is particularly useful — the macro gets **parameter context** along with the body:

```ms
effect((count: number) => {
    console.log("Count changed: " + String(count));
    document.title = String(count);
});
// Macro sees: arrowParams = ["count"], arrowParamTypes = ["number"]
//             arrowBody = the two statements
// -> analyzes body for reactive deps on `count`
// -> wraps in createEffect with dependency tracking on the count signal
```

### Full Example: JSX Transform Macro

JSX in MetaScript is **pure AST** (`Node` values) — the compiler produces JSXElement/JSXText/etc. nodes but does NOT transform them. The developer writes a macro that decides what JSX means. This is more powerful than JavaScript, where the compiler hardcodes `React.createElement`.

**The developer defines a macro:**

```ms
import { Node, NodeKind, createNode, JSXElementData } from "std/meta";

// This macro receives JSX AST and returns imperative code AST
macro jsx(node: Node): Node { /* see "How it works internally" below */ }
```

**What the user writes:**

```ms
// Store as compile-time Node (reusable template)
const ui = <View style={styles.container}>
    <Text>Count: {String(count())}</Text>
    <Button onPress={increment}>
        <Text>Add</Text>
    </Button>
</View>;

// Transform for different targets
const webApp = @webJsx(ui);      // → DOM manipulation code
const nativeApp = @nativeJsx(ui); // → UIKit calls

// Or direct (most common)
const app = @jsx <View><Text>hello</Text></View>;
```

**What the macro produces (returned AST, before later pipeline phases):**

```ms
const app = () => {
    const el = makeElement("View");
    bindProps(el, { style: styles.container });

    // {String(count())} — detected as REACTIVE (contains count() call)
    // -> wrapped in createEffect for automatic re-render
    const textEl = makeElement("Text");
    const dispose = createEffect(() => {
        updateTextContent(textEl, "Count: " + String(count()));
    });
    onCleanup(dispose);
    insertChild(textEl, el);

    // <Button> with static <Text>Add</Text> — no effect wrapper needed
    const btnEl = makeElement("Button");
    bindProps(btnEl, { onPress: increment });
    const btnText = makeElement("Text");
    updateTextContent(btnText, "Add");
    insertChild(btnText, btnEl);
    insertChild(btnEl, el);

    return el;
};
```

### How it works internally

The reference JSX consumer ships as **`std/meta/jsxDom.ms`** — a macro that rewrites JSX into `el()/txt()/attr()` runtime calls, verified end-to-end to native (`src/test/native/programs/jsxMacroNative.ms`, `jsxDomNative.ms`). Two constraints are load-bearing; both fall out of the compile-time-`Node` model:

**1. Flat field access.** Inside a macro, JSX data is read as flat fields directly on the `Node` — `node.jsxTag`, `node.jsxAttrs`, `node.jsxChildren`, and on children `child.jsxText` / `child.jsxExpr`. There is no `node.data as JSXElementData` step; `for..of`, indexing, and `.length` over the arrays all work.

```ms
export macro jsxDom(node: Node): Node {
    let kids: Node[] = [];
    for (const c of node.jsxChildren) {
        if (c.kind === NodeKind.JSXText) {
            kids.push(/* build a txt(c.jsxText) CallExpr node */);
        } else if (c.kind === NodeKind.JSXElement) {
            // nested element — recurse via RE-EXPANSION (constraint 2)
            kids.push(/* build a jsxDom(c) CallExpr node */);
        }
    }
    return /* build an el(node.jsxTag, [...attrs], kids) CallExpr node */;
}
```

**2. Navigation only in the macro body → recursion via re-expansion.** Only the macro body's return position is special-typed to build flat `Node` literals. A helper function cannot navigate JSX or build node literals, so a `processJSXElement(child, ...)`-style helper recursion does **not** type-check. Nested elements recurse by emitting a fresh `jsxDom(child)` call that the expander re-walks (depth-limited). See `std/meta/jsxDom.ms` for the full, compiling source.

Because the macro sees `{expr}` containers as AST (not runtime values), a richer target can do selective compile-time analysis — e.g. detect that `{String(count())}` contains a reactive `count()` call and wrap it in `createEffect`, while leaving static `"Add"` text with zero overhead.

### Why this can't be done with functions

- **AST access**: The macro sees `count()` as a `CallExpr` node. A runtime function only sees `"Count: 5"` — can't know which parts are reactive.
- **Selective wrapping**: Static children get zero overhead. Reactive children get `createEffect`. Requires compile-time analysis.
- **Attribute reclassification**: `style`, `onPress`, `opacity` silently route to different runtime APIs. A function can't restructure the call site.
- **Zero-cost abstraction**: JSX compiles away entirely into `makeElement`/`insertChild`/`bindProps` calls. No virtual DOM, no diffing.
- **Developer control**: Unlike JS where the compiler decides JSX semantics, in MetaScript the developer writes the macro — same JSX syntax can target React-style vDOM, SolidJS-style reactivity, native platform calls, or anything else.

### quote / unquote (syntactic sugar)

Building AST manually via `createNode()` is verbose. `quote { }` provides a template shorthand:

```ms
// Manual:
createNodeAt(NodeKind.VariableDecl, { declName: "x", declKind: DeclKind.Const, ... }, loc);

// quote — parsed into AST template, ${} splices values:
const node = quote { const ${varName} = ${initValue}; };
```

`quote` produces a `Node` value (compile-time only, same as JSX and `createNode`). Everything it does can be done with `createNode()` directly. `${}` interpolation splices computed Node values into the template.

## Decorators — TypeScript-compatible, compile-time

**Status: IMPLEMENTED** — symbol model 2026-09-09, typed queries and declarations nested in function bodies 2026-09-10, decorators on actors and typed queries inside `@comptime` 2026-09-12, inherited metadata and the isolation intrinsic as an imported symbol 2026-09-13. Every row below was re-measured on 2026-09-13 with a compiler built from the tree; the probes are pinned in `src/test/c/typeIntrospection.ms` (E2E), `src/test/guard/decorator*.ms`, `src/test/guard/nonisolated*.ms` and corpus `760-decoratorNested`.

### Boundary (TypeScript measured with tsc 5.9.2 on 2026-09-08; MetaScript re-measured 2026-09-13)

Not re-measured on 2026-09-13, and carried over from the 2026-09-10 pass: the `7` / `1` / `1` outputs in the first three rows, and the tsc side of every row — the TypeScript column is the 2026-09-08 tsc 5.9.2 measurement throughout, including the static ordering quoted under Contract.

Every position where MetaScript accepts `@` and TypeScript does not is a TypeScript **syntax error**. A valid TypeScript program can therefore never reach a MetaScript-only path, and only the TS-valid positions have to match TS semantics exactly.

| Position | TypeScript | MetaScript (measured output) |
|---|---|---|
| `@x class`, `@x method()`, `@x field`, `@x static field` | valid | applied at compile time — static field + method probe prints `7` |
| `export @x class` and `@x export class` | valid (TS 5.0+) | both orders apply (`1` / `1`) |
| `@ns.x` | valid | applies (`1`) |
| `@(expr)` | valid | `Parse: Unexpected token: )` — still open |
| `@x class` inside a function, a method or an arrow body | valid | applied where the declaration is checked, in the enclosing scope — corpus 760 prints `extra=43 twice=42 counted=5,5 hits=2 scoped=4 method=45 arrow=49` |
| `@x actor` and `@x` on an actor member | no `actor` in TypeScript | applied like a class: `context.kind` is `"class"`, the decorator may push members onto `actorBody`, and a member decorator still rewrites the initializer — guard `decoratorActor` prints `GUARD-OK decoratorActor`. `context.addInitializer` is the one refusal: `addInitializer on actor members is not supported` |
| `@nonisolated` on an actor field | no analogue | the isolation intrinsic — a symbol imported from `std/actor`, see the Contract below |
| `const A = @x class {}` | valid | no class expressions at all |
| getter / setter kinds on a class | valid | applied: `context.kind` is `"getter"` / `"setter"`, `context.name` the property name; the decorator may keep, edit or replace the routine, and a replacement must stay a getter (setter) of the same name — `decorator 'rename' on a getter 'n' must return a getter 'n' or nothing, got getter 'm'`. Corpus `decoratedAccessorKeepsAccessor` prints `getter:x setter:x 6 2 102 14` on C and JS (2026-10-18) |
| `@x get` on a **struct** getter | no `struct` in TypeScript | applied as on a class getter: `context.kind` `"getter"`, the value is the getter routine (`fnBody`, `fnName` `get_<name>`), and a replacement must stay that struct's getter. Corpus `structGetterDecorated` prints `getter:label 6 3 getter:area` on C and JS (2026-10-19), an `export struct` included. Refused: `context.addInitializer` (`addInitializer on struct getter 'sum' is not supported: a struct has no constructor to run it`) and writes to `context.metadata`. Not working: a struct getter declared inside a function body, decorated or not (inbox card `2026-10-19-struct-getter-in-function-body`) |
| `accessor x: T = init` fields | valid | a private storage field `x_accessor_storage` plus a getter and a setter `x`; reads, writes and `+=` go through them. A decorator gets `context.kind` `"accessor"`, the value `{ get, set }` (`ClassAccessorDecoratorTarget`) and may return `{ get?, set?, init? }` (`ClassAccessorDecoratorResult`); `init` rewrites the initializer. Corpus `accessorFieldDesugars` prints `accessor:x \| 1 3 13 ab! \| 6 dirty=1 \| 6.5 dirty=2` on C and JS (2026-10-18). Refused: `static accessor` (`cannot be static`), `readonly accessor` (TS1243 wording), an untyped `accessor x = 1` (`needs a type annotation` — untyped get/set do not compile yet, inbox card `2026-10-16-untyped-accessor-reaches-codegen`), `accessor` on an actor or an extern class. `accessor` stays a plain field name (`accessor: int32` compiles) |
| a class decorator on a class with accessors | valid | the class keeps its getters, setters and `accessor` fields — corpus `classDecoratorKeepsAccessors` prints `5 7 hi` on C and JS (2026-10-18); before that a class decorator dropped them (`Property 'n' does not exist on type 'C'`) |
| `@x function` / `const` / `enum` (top level or nested) | **TS1206** Decorators are not valid here | `Decorators are not valid here` — the positions are **reserved for compiler intrinsics** (`@builtin`, the FFI pragmas) |
| `@x(...);` standalone | **TS1146** Declaration expected | directive statement (`@include`, `@passC`, …), never a decorator |
| `@x` on a parameter | TS1206 | `Parse: Expected '{'` (TC39 dropped parameter decorators) |
| `const v = @x(1)` (expression position) | error | parse error; macros are bare calls |
| unknown name `@nope class` | **TS2304** Cannot find name | `Cannot find name 'nope'` |

### Contract

A decorator is an ordinary function found by normal scoping: `@x` is an identifier lookup. Two compiler-recognised groups sit beside user decorators, and the two are recognised by opposite mechanisms — measured 2026-09-13.

**Directives and compiler decorators** are matched by **spelling** against
`passThroughDirectives` (`src/checker/decoratorHelpers.ms`). There is no symbol behind them, nothing to import, and a local binding does **not** shadow them: `import { include } from "./mine"` followed by `@include("stdio.h")` still runs the directive and reports `'include' is imported but never used`.

**The isolation intrinsic** `nonisolated` is the opposite. It is a symbol exported by `std/actor` (`@builtin("nonisolated") export extern function nonisolated(): void`) and recognised by `sym.builtinKind`, so it must be imported — without the import the actor field is a hard error, `Cannot find name 'nonisolated'`. Because recognition is by symbol it survives renaming (`import { nonisolated as noniso }` is accepted), and a same-named local function is *not* it: a hand-written `export function nonisolated()` imported from a user module is run as an ordinary decorator and fails with `decorator 'nonisolated': Too many arguments: expected at most 0, got 1`. `std/actor` is not in the prelude — `globalImports` is `std/core/*` — so the import is always explicit.

Signature: `(value: Node, context) => Node | void`, where TS has `(value, context) => value | void`. `@f(args)` calls `f(args)` first and uses the result as the decorator, the TS factory rule. The Raiser VM already runs closures and closure-returning factories, so this rule is implemented literally. The body runs at compile time.

`context` is `{ kind: "class" | "method" | "field", name: string, static: boolean, private: boolean, access, addInitializer, metadata }`, the TC39 field names verbatim (`static` and `private` are legal field names in MetaScript, measured). `private` is always `false` while there is no `#x`. `access.get(recv)` / `set(recv, v)` / `has(recv)` return `Node` expressions against a receiver Node instead of touching a runtime object. `metadata` is one object per class shared by every decorator on that class, and a subclass reads its parent's. Measured 2026-09-13: `metadata.keys` lists only what the class itself wrote — a grandchild whose own decorators write nothing reads `keys.length == 0` while still resolving its grandparent's key — and `metadataGet` / `metadataHas` fall through the chain, nearest class first, so a key rewritten by the middle class answers `9` rather than the root's `1`. A parent declared *after* the subclass answers the same, because its decorators are applied on demand when the subclass asks rather than in source order. The 2026-09-13 record observed imported inheritance failing with `cannot declare 'P_init': the parent constructor signature is not reachable from this module`, also without decorators. That historical failure is not a current same-module-only rule; the current [class reference](LANG.md#classes) and a focused cross-module consumer own the question. It exists **only during compilation** and is never emitted.

Return rules follow TS ("replace only with the same kind") plus MetaScript's superset: class → a `ClassDecl` Node, which may rewrite fields, types and members (the checker runs on the result); method → a method Node (the original is lifted to a hidden member, and `value` spliced in expression position calls it); field → `(init: Node) => Node` as in TS, or a replacement field Node.

Order, measured with tsc: decorator expressions evaluate top-to-bottom, once. Application order is static methods, instance methods, static fields, instance fields, then the class; on one element bottom-to-top.

`addInitializer` emits statements where TS would run the callback **for instance members**: instance method → start of the constructor before any field init; field → right after that field's own init. Guard `decoratorInitializerOrder` pins that trace exactly: `P-ctor,m-init,init-a,init-b,fb-extra,init-c,fc-extra,init-d,K-body`.

Static work follows the same TS positions: a static method's extra runs before the first static field, a static field's extra right after that field's own initializer, the class extra last. Guard `decoratorInitializerOrder` pins the trace `sm-init,s-init-a,sa-extra,s-init-b,sb-extra,s-init-c,class-init,`; it printed `GUARD-OK` on C and on JS on 2026-09-19. The full static model is under [Static members](#static-members--static---order-and-this).

Deliberate divergences: decorator expressions must be compile-time evaluable (`@(isDev ? a : b)` is an error); no runtime `Symbol.metadata`; decorators return AST, not values, so a TypeScript decorator *library* does not drop in. Only decorator *use sites* are source-compatible.

Decorator ≠ macro ≠ directive. Macros are bare calls and may emit new top-level declarations. Directives are `@name(args);` statements that decorate nothing.

### Measured contract (2026-09-10; "Still open" re-measured 2026-09-13)

- **Order.** `@tagA @tagB class X {}` where each decorator appends a field initialised to the member count it sees prints `a=1 b=0`: `tagB` ran first (bottom-to-top), `tagA` saw its field.
- **Same kind.** A class decorator returning a field: `decorator 'toField' on a class must return a class or nothing, got field`. A replacement class must keep its name: `decorator replacement must keep the name 'Local'` — top level and nested alike.
- **Symbol model.** The class symbol is created in source order during collection and filled in after its decorators ran, so exports, the extension registry and every `resolvedSym` point at one object. A class whose decorators have not finished is still forward: asking for its type from its own decorator (`getTypeImpl(bindSym("Wid" + "get"))` inside `@selfQuery class Widget`) is a compile error `'Widget' is still being decorated - its type is not available until its decorators finish`; seen through another type (`Holder { w: Widget }`) it renders as the name-only `Identifier "Widget"` and the field added by its decorator type-checks afterwards (`h.w.extra`).
- **Nested declarations.** A decorated class inside a function, method or arrow body is decorated where the statement is checked: the class and member decorators rewrite it, `context.addInitializer` statements are checked and hoisted into the enclosing block, and they run each time the definition is evaluated (`hits=2` after two calls of the enclosing function). The decorator resolves in the enclosing scope, so a dynamic `bindSym` sees the enclosing function's locals (`scoped=4`).
- **What a decorator reads.** `value` is the declaration AST as written; `propType`, `fnReturnType` and parameter types arrive as strings. `resolveType("Later | null")` turns such a string into the type-AST through the checker's own annotation resolver (`TypeUnion`; `resolveType("int32")` → `Identifier int32`). `getImpl(bindSym("Later"))` returns a copy of the declaration (`ClassDecl` with its members). `error("boom", value)` inside a decorator body is reported as `decorator 'check': boom` at the decorator's location.
- **Queries chain.** Every query takes `Node | null`, so `typeKind(getType(bindSym("Color")))` type-checks without narrowing (measured 2026-09-11): `getType`, `getTypeImpl` and `getImpl` pass a `null` node through as `null`, while `typeKind`, `symKind` and `sameType` keep a non-null result and report it — `node carries no type`, `node is not a symbol`, `sameType needs two type nodes`. Pinned in `src/test/c/typeIntrospection.ms`.
- **A `@comptime` block reports its own checker errors (2026-09-14).** A key that exists on no `NodeData` variant is rejected inside a `@comptime` block (`@comptime block: 'bogusKey' does not exist in type 'Node'`); it was silent before, and is pinned by the proven-red guard `comptimeBogusField`. Checking a macro's *nested* literals to the same depth landed 2026-09-15 (below); checking its *return* literal is still not landed.
- **Nested literals are checked; the first attempt was reverted for the wrong reason (2026-09-15).** A key that exists on no `NodeData` variant is now rejected at every depth, not only in the outermost literal — `Macro 'blk' body: 'bogusKid' does not exist in type 'Node'` fires for a key two levels down and for one inside an array element. Pinned by the proven-red guard `macroNestedBogusField`. The check shipped 2026-09-14, was reverted the same day after it rejected `caseGuard: null` in a real macro (a downstream UI library's style macros), and returned once the cause was measured — the cause was **not** the check. `MatchCaseData` declared `caseGuard: Node` while a guardless match arm carries no guard, so the record type rejected a value the wire legitimately produces: `addNodeField` always emits the key, and a null child marshals through `nodeToASTLiteral` to `mkNull`. The declaration now reads `caseGuard: Node | null`; nothing else changed, and the two downstream lines compile unmodified. **An earlier version of this bullet claimed the fix had to make `null` acceptable for a `Node`-declared field in engine-check mode, over "98 plain `: Node` fields against 9 nullable". Both halves were wrong** — the table really holds **155 plain `: Node` slots (77 distinct names) against 9 nullable (6 distinct)**, and no checker change was needed at all. Measured cost of the declaration change: `OK no type errors in 336 module(s)`, zero errors, with the method calibrated first by flipping a field that genuinely is never null (`left` → 110 errors). Bare `null` written into a wire Node slot, scanned across every downstream `.ms` tree: two sites, the ones above. Carrying the macro's declared *return* type into the body wrapper is a separate change and is **not landed** — it rejected the compiler's own `error()` sentinel and every macro whose declared return type is not `Node`.
- **Gate for the nested check.** Build 308 modules, self-check `OK no type errors in 336 module(s)`, suite `179 files / 3693 tests`, guard lane all green, and a downstream UI library's browser lane `Tests 75 passed (75)` with the library unmodified. Seven macro-related `fixedbugs` files pass individually; `fixedbugs/index.ms` stops earlier on a pre-existing `new Box() requires explicit type arguments`, identical on the parent commit. **NOT verified:** the full corpus lane, other downstream projects, and whether the other 53 fields the compiler null-checks are genuinely nullable — of those, only four flip at zero cost (`caseGuard`, `typExprIndexKey`, `typExprIndexValue`, `typExprReturn`) and only `caseGuard` has a producer that assigns a nullable value (`parser/expressions/match.ms:102`).
- **Still open.** `@(expr)` — re-measured 2026-09-13, still `Parse: Unexpected token: )`. User decorators on functions, enums and constants. `getType` on an enum and on a tuple alias answers with the name only — measured `enum=Identifier tuple=Identifier fn=TypeFunction`, so a function does render as a `TypeFunction`. A null node into `typeKind` / `symKind` / `sameType` is an error rather than a "none" kind, because the macro engine boxes a value-or-null result (`TypeKind | null` comes back as an object). And `@nonisolated` outside its one meaningful position is accepted with no effect and no diagnostic: on a plain class field and on an actor *method* the program compiles and runs silently (measured 2026-09-13) — the intrinsic is only consumed on an actor field.

## Static members — `static { }`, order and `this`

Measured 2026-09-19 with `msc` built from `98886eb2`, on C and JS; the TypeScript column is tsc 5.9.2 run the same day.

**Order.** A class's static run-part is its static field initializers and `static { }` blocks, in class-body order, as in TS (ES2022). Decorator extras sit at their TS positions (above). A block may assign the class's own `static readonly` fields; code outside the class may not (`cannot assign to 'k' because it is a read-only property`). Guard `staticBlock` pins `a,block1,c,block2,` and a block that sets a readonly to `7`.

```ms
class K {
	static a: int32 = mark("a");
	static b: int32 = 0;
	static { mark("block1"); K.b = K.a + 1; }
	static c: int32 = mark("c");
	static { mark("block2"); }
	static readonly frozen: int32 = 0;
	static { K.frozen = 7; }
}
```

**Use before initialization** is a check error, the TS2729 rule. tsc: `error TS2729: Property 's' is used before its initialization.`; `msc`, both backends: `property 's' is used before its initialization`. Guard `staticBlockUseBeforeInit`.

**`this`** in a static initializer, a `static { }` block and a static method names the class, so `this.a` means `K.a`. It also works inside a closure in a static method, in `this.bump()`, in `new this()` and in a class declared in a function body (guard `staticThis`). One divergence from TS: a static method is emitted as a free function on both backends, so `this` is always the declaring class, never the subclass it was called through.

```ms
class K {
	static a: int32 = 1;
	static b: int32 = this.a + 10;
	static { this.a = this.a + 1; }
	static bump(): int32 { this.a = this.a + 1; return this.a; }
}
class Sub extends K {}
const r = Sub.bump();
console.log(`${K.b} ${r} ${K.a} ${Sub.a}`);
    msc, C and JS:        11 3 3 3
    tsc + node (same TS): 11 3 2 3      Sub.bump() wrote an own 'a' on Sub
```

Not working yet: `this` in a *generic* static method (`Undefined variable 'this'`; `K.a` works), static getters, and static methods on actors on C — see `KNOWN-ISSUES.md` L39–L41.

**A class declared in a function body.** Its statics initialize differently per backend:

```ms
let runs: int32 = 0;
function tick(): int32 { runs = runs + 1; return runs; }
function make(): int32 {
	class L { static a: int32 = tick(); }
	return L.a;
}
console.log(`before=${runs}`);
const x = make();
const y = make();
console.log(`x=${x} y=${y} runs=${runs}`);
    C:  before=1  x=1 y=1 runs=1     once, at module init
    JS: before=0  x=1 y=2 runs=2     each time the class is evaluated
```

Because C runs them before any call, a static initializer of such a class cannot read the enclosing function's locals or parameters: `a static initializer cannot read the enclosing local 'k' — a class declared in a function body initializes its statics once, before any call runs` (and `… the parameter 'n'`), on both backends. Guards `staticInitReadsEnclosingLocal`, `staticLocalClass`. Methods of such a class reading an enclosing local are not rejected and do not compile on C (`KNOWN-ISSUES.md` L36).

**Actor statics.** An actor's static is shared by every instance on every thread, so it must be `static readonly` and hold plain data, `string`, `Arc<T>` or `Locked<T>` (ULTRALOCK V7). Both are check errors on both backends:

```
actor A { static n: int32 = 0; … }
    an actor's static 'n' is shared by every instance across threads, so it must be 'static readonly'
    — keep mutable state in an instance field, or share it through 'static readonly n = new Locked<T>(…)'
actor A { static readonly xs: int32[] = [1, 2]; … }
    'int32[]' can still be mutated through the readonly static 'xs', and its refcount is not atomic
    — an actor's static must be plain data, Arc<T> or Locked<T>
```

The focused guards are `actorStaticRules`, `actorStaticReadonly` and `actorStaticLocked`.
Their names are verification entry points, not a new pass claim. The former C-only/JS-absence
assertion relied on historical KNOWN-ISSUES L44 and is not a current restriction.
`Arc<T>` statics and native sharing/lifetime parity were not re-measured in this repair.

## Tier 3: Directives — Backend-Specific Control

**Status: DONE** (`@emit` expansion verified 2026-08-10, see table below)

```ms
when (c) { extern function malloc(size: number): number; }
when (js) { function allocate(size: number): number { return 0; } }
@emit("#include <stdio.h>");
@emit("#include <stdio.h>");
@include("mylib.h");
@compile("mylib.h");
@link("libcrypto.a");
@passC("-DDEBUG=1");
@passL("-lssl");
```

| Directive | Status |
|-----------|--------|
| `@include` / `@link` / `@passC` / `@passL` | DONE |
| `@target("backend")` | RETIRED 2026-08-09 — use `when (c) { … }` |
| `@emit("code")` | Dated expansion record above; source owners are `genTopLevelEmit`/`emitToSection` in `src/codegen/c/declarations.ms` and the `macroName == "emit"` arms in C/JS `statements.ms` |

`@emit` at top level routes each line by section marker (`emitToSection`): `/*TYPESECTION*/` → Types, `/*VARSECTION*/` → GlobalVars, `/*INCLUDESECTION*/` → Headers, otherwise ProcHeaders. Arbitrary C attributes survive to the object file — verified 2026-08-10 by emitting `__attribute__((import_module(...), import_name(...)))` / `__attribute__((export_name(...)))` and reading them back out of the linked `--os=emcc` wasm:

```wasm
(import "spacetime_10.0" "console_log" (func $fimport$0 (param i32 i32 i32)))
(export "__describe_module__" (func $2))
```

This is what makes custom-host wasm ABIs (SpacetimeDB modules, wasm component hosts) reachable without a compiler patch.

## Tier 4: Intrinsics & Runtime Mapping

**Status: DONE**

While Tier 2 macros are user-defined, Tier 4 handles **compiler-intrinsic** logic and direct backend symbol mapping. This layer ensures that high-level MetaScript constructs are lowered into backend-primitive structures before reaching the "DUMB" codegen layer.

### @runtime("symbol") — REMOVED 2026-09-10

`@runtime` never mapped a function to a backend symbol: `@runtime("myHelloSym") function hello()` built and ran with the normal mangled name, zero `myHelloSym` in the emitted C, and no compiler pass consuming the name. It was only whitelisted for pass-through (`isBuiltinDirective`), the same way `@target` looked supported for months. The whitelist entry was removed, so `@runtime` is now an unknown-name error. The working mechanism for symbol mapping is `extern function f(): T from "symbol"` / `static extern log(...): void from "msPrintln"` (see `std/core/system/index.ms`).

### @builtin("kind") — Structural Intrinsics

Identifies "magic" functions that require structural AST transformation rather than simple renaming.

- **Behavior**: `builtinLower` checks the `builtinKind` on the resolved symbol and performs a complex AST rewrite.
- **Example**: `Result.ok(val)` is marked `@builtin("msResultOk")`. The transformer expands this into an `ObjectLiteral` node: `{ ok: true, value: val }`.
- **Implementation parity**: Equivalent to standard reference `magic` system (e.g., `mResultOk`).

### Builtin Lowering (`src/transform/native/builtinLower.ms`)

The "Magic" expansion pass. It is the primary bridge between high-level semantics and backend primitives.

1. **Renaming**: not done here — `extern … from "sym"` stores `nativeName` on the symbol and C codegen (`src/codegen/c/declarations.ms`) emits it directly.
2. **Normalization**: Flattens extension methods (`obj.method()` → `method(obj)`) via UFCS.
3. **Structural Expansion**: Inlines specialized AST structures for `@builtin` calls.

By performing these rewrites in the **Transform** phase (AST-to-AST), we keep the **Codegen** layer strictly "DUMB"—it only needs to know how to emit syntax for basic nodes like `CallExpr` or `ObjectLiteral`, without needing to understand high-level types like `Result`.

### What the compiler provides to std and user code

The compiler carries a mechanism only when std cannot reach the same result with the tools below, and every such mechanism is keyed on a shape, a flag or a decorator, so std is one of its users rather than its only one. The table is the contract; the code it names is the implementation.

| Tool | Who may use it | What triggers it | What the compiler does | Code · pin |
|---|---|---|---|---|
| `@inline` | any module | module-level function with a body | a `static inline` copy in every calling module, so the C compiler sees the callee and the closure it is passed | `collectPass.ms` `inlineMisuse` · `src/test/guard/stringDestroyInline.ms` |
| `@noinline`, `@comptime`, `@throws` | any module | the decorator on its shape | out-of-line routine; compile-time evaluation; raising routine | `decoratorHelpers.ms` `extractDecoratorInfo` |
| `@iteratorHelper` | any module | a module-level generator with a body whose first parameter (the `this` parameter of an extension) is the source `Iterator<T>` and which returns `Iterator<T>` | closing the helper before its first `next()` closes the source once and never pulls it; C: the entry state's close check, nothing per element; JS: one closure per stored helper | `collectPass.ms` `iteratorHelperMisuse` (shape) and `resolvePass.ms` `refuseIteratorHelperTypes` (the resolved source and return types, so an alias of `Iterator<T>` counts), `generatorLower.ms` `helperSource`, `iteratorHelperJs.ms` · `src/test/lang/iteratorHelpers.ms`, guard `builtinDeclaredOutsideStdRejects` |
| `@builtin("kind")` | std only | the kind string | a structural rewrite or a type head the checker resolves (`Iterator`, `Result`, `Promise`, …) | `collectPass.ms` `stdBuiltinKind`, `builtinLower.ms` · `src/test/guard/builtinDeclaredOutsideStdRejects.ms` |
| `@compilerFunc` | any module, used by std | a declared name | the runtime procedure a lowering calls by that name (`transform/util.ms` `compilerProcRef`) | `collectPass.ms` `registerCompilerFunc` |
| `extern … from "&sym"`, `this typeof X` | any module | the `&` prefix; a static extension parameter | the receiver passes by address; a static call | `nativeLower.ms`, `parser/util.ms` |
| for..of over an `Iterator<T>` | any value of that type | the type | a loop on `next()` reading `done`/`value`, and `return()` when it is not null on every early exit | `forOfLower.ms` `closeOnAbruptExit` · corpus `forOfClosesIteratorOnEarlyExit` |
| In-place iteration | any generator, any consumer | shape only: a generator, or a plain function forwarding to one, called as the iterable of a `for..of`, as the iterator argument of another such call, or as the iterator argument of a plain function that takes an `Iterator` and returns something else, read once outside a loop; a non-exported `const` holding such a chain and read once | the chain becomes one loop with no iterator object and no indirect call | `iterInline.ms` `matchIterable`, `inlinable`, `matchConsumer`, `singleUseChain` · its inline tests, corpus `iteratorChainInlinedInPlace` |
| Lifecycle and actor hooks | any type | the method names `onDestroy onCopy onMove onMoved onClone onTrace`, `onTerminate onExit onDown onIdle` | called by the generated hooks and the actor runtime | `checker/context.ms` `LIFECYCLE_HOOK_NAMES`, `ACTOR_HOOK_NAMES` |

**Why in-place iteration is in the compiler and not a library macro.** The reference expands an inline iterator at every loop in its compiler (`compiler/transf.nim` `transformFor`, `transformYield`, `putArgInto`, devel 15dd34468), not in a library; its library-level fusion (`sequtils.mapIt`, `sugar.collect`) is templates the author must call by their own names, and its inline iterators cannot be chained lazily (an `iterable[T]` parameter compiles only in a template, so the benchmark's `06-chainForOf` fuses map, filter and take by hand). A macro form here would fuse only the helpers written as macros, only inside one expression, and would not reach a user's `function*`; every helper would also need a second, generator form for a chain that is stored, returned or passed. Measured on oci-u 2026-10-30 (N=1e7, min of 5, `out/itf-l0/perf` kit): a user generator 6.4 ms in place against the reference's inline iterator 8.1, its closure iterator 59.6 and Rust 6.8; a chain returned from a user function 8.6 ms against the reference's closure chain 71.3 and Rust 7.1.

**Why `@iteratorHelper` is a compiler flag.** A generator cannot run code when it is closed before it starts, so a std helper written as a generator could not close its source there as TS's iterator helpers do. Writing the helpers as hand-made iterator objects instead (what the JS engines do) keeps the compiler out but leaves every helper outside in-place iteration, which expands generators only. The flag keeps both.

**Where the compiler still keys on a name.** These are the agreement between std and the compiler, listed so a change to one side finds the other: the type names `Iterator`, `Result`, `Promise` (`checker/types.ms` `isIterator` and its neighbours, and `resolvePass.ms` `builtinTypeHead`, which falls back to the written name when no `@builtin` symbol is declared); `stdSymbol` lookups of `Error`, `Map`, `HashMap`, `String`; the `@compilerFunc` names a lowering calls (`promiseFromThenable`, `promiseFromExecutor`, `restFrom`, `hashMapFromPairs`, `mapFromPairs`, and the runtime procedures behind `compilerProcRef`); `toString` and `console.log`/`warn`/`error` on the Raiser; and `lockedUpdate`/`lockedRead`, which count as a locked section only when they come from std (`checker/sendable.ms` `isLockedSection`).

## Node Serialization — The Bridge

Macros run in the Raiser VM but manipulate compiler `Node` structs. Bidirectional conversion:

```
Node  --nodeToValue()-->  RaiserValue (Object with named fields)
      <--valueToNode()--  (extends existing comptime.ms literal converter)
```

The checker validates macro code statically. The Raiser executes it dynamically with field access. Type safety at compile time, not runtime.

### nodeToValue() — DONE

`nodeToValue(node, objHeap, arrHeap)` in `src/compiler/comptime.ms` serializes any `Node` into a `RaiserValue` Object on the Raiser heap. Covers all 62 NodeKinds: literals (6), identifier (1), expressions (24), patterns (4), statements (19), declarations (14), testing (2), program (1).

Each Node becomes an Object with fields:
- `kind` — integer (NodeKind enum ordinal)
- `line` / `column` — source location
- Kind-specific data fields (matching NodeData type aliases)
- Child nodes serialized recursively, arrays via `heapAllocArray`/`heapArrayPush`

DRC-safe helpers: `serializeNodes`, `serializeStrings`, `setStr`, `setBool`, `setNode`, `setNodes`, `setStrs`.

## Historical implementation plan — not current feature status

The stages below preserve an earlier sequence and rationale. Their DONE/NEXT labels and
“What macro authors can write now” wording describe that plan, not today's capability list;
they do not override the invocation forms or scoped measurements above. Build history is
`git log -- src/compiler/meta`; unverified neighboring forms need a focused consumer.

### Phase 0: Module System Foundation — DONE

Prerequisite for `std/meta` re-exports and clean macro authoring.

| Task | Description | Status |
|------|-------------|--------|
| 0.1 | `export * from "path"` — re-export all symbols from another module | **DONE** |
| 0.2 | `import * as ns from "path"` — namespace import (qualified lookup) | **DONE** |
| 0.3 | `SymbolKind.Module` — namespace symbol kind for `ns.X` resolution via ExportRegistry | **DONE** |
| 0.4 | C codegen Module MemberExpr handler (mangled names + cross-module forward decls) | **DONE** |
| 0.5 | JS codegen native ES6 emission (`import * as`, `export *`) | **DONE** |
| 0.6 | `closureCallMarker` exception for `ns.func()` (always direct call, never closure) | **DONE** |
| 0.7 | `expandStarExports` + `isTypeExport` follow-through for re-export chains | **DONE** |
| 0.8 | Move `Node` definitions to `std/meta/node.ms`, `src/ast/node.ms` re-exports | **DONE** |

### Phase A: Node Serialization (Node <-> RaiserValue) — DONE

**Prerequisite for all macro expansion. Load-bearing for macro chaining** — without complete round-trip serialization, macros that return modified AST (not just runtime code) silently corrupt the tree.

| Task | Description | Status |
|------|-------------|--------|
| A1 | `nodeToValue()` — recursive Node -> RaiserObject for all NodeKinds | **DONE** |
| A2 | `valueToNode()` — full reverse of A1, all 68 NodeKinds | **DONE** |
| A3 | Round-trip tests: node -> value -> node preserves structure | **DONE** (~15 tests) |
| A4 | `typeToValue()` — READ path: `node.nodeType` + `getTypeImpl(T)` in macro bodies | **DONE** (2026-07-27). `valueToType()` (write path) still unscheduled — macros consume type info, they cannot synthesize types. |
| A5 | Extract bridge into `src/compiler/meta/bridge.ms` (split from comptime.ms) | **DONE** |
| A6 | Move comptime evaluator into `src/compiler/meta/comptime.ms` | **DONE** |
| A7 | Audit fix: serialize `MatchCase.caseGuard` (was silently dropped) | **DONE** |
| A8 | Audit fix: handle null Node fields safely in `setNode` | **DONE** |
| A9 | Maintenance comments at both dispatcher entry points | **DONE** |

**Files:** `src/compiler/meta/bridge.ms`, `src/compiler/meta/comptime.ms`

### Phase B v1: Macro Expansion Pass — DONE

**Core macro execution. Depends on Phase A. Working end-to-end.**

| Task | Description | Status |
|------|-------------|--------|
| B1 | Macro registry: store body + params on CheckerContext, populated by collectMacro | **DONE** |
| B2 | `expandMacros(program, ctx)` — public entry point | **DONE** |
| B3 | `walkExpand` — recursive AST walker covering 30+ NodeKinds (in-place mutation) | **DONE** |
| B4 | `hasUserMacroInvocation` — quick predicate to skip pass when no macros present | **DONE** |
| B5 | `expandMacroInvocation` — build wrapper Program, run in Raiser VM, deserialize | **DONE** |
| B6 | `nodeToASTLiteral` — Node → ObjectLiteral AST for parameter binding | **PARTIAL** (~14 of 68 NodeKinds; sufficient for simple macros) |
| B7 | Re-expansion with depth limit (=16) — macros generating macros | **DONE** |
| B8 | Built-in directive pass-through (`@emit`, `@include`, etc.) | **DONE** |
| B9 | Heap cleanup after each macro (clearObjectHeap/clearArrayHeap) | **DONE** |
| B10 | Pipeline integration: 4 call sites in compile.ms before evaluateComptimeBlocks | **DONE** |
| B11 | Audit fixes: walker coverage for IfStmt cond, WhileStmt cond, For, Switch, TryCatch, Match, Class, Method, etc. | **DONE** |

**Files:** `src/compiler/meta/expand.ms`, `src/checker/context.ms` (registry), `src/checker/collectPass.ms` (population), `src/compiler/compile.ms` (pipeline)

**v1 limitations**:
- Macro body must produce results as object literals matching Node serialization shape (no `createNodeAt(...)` calls — Raiser doesn't import std/meta yet)
- Macros invoked via `@name(...)` only — bare `name(...)` invocation comes in Phase B+
- Macros can only be defined and used in the same file (cross-module deferred to Phase E)

### Phase B+: Bare-Call Macro Invocation with Eager Inline Expansion — DONE

**Drop the `@` prefix for user macros in expression/statement position.** Macros are called like normal functions, the compiler runs them inline during semantic analysis (semMacroExpr → semAfterMacroCall flow).

| Task | Description | Status |
|------|-------------|--------|
| B+.1 | Add `SymbolKind.Macro` to std/meta/node.ms | **DONE** |
| B+.2 | `collectMacro` sets symbol kind to `Macro` | **DONE** |
| B+.3 | `checkCallExpr` detects callee = Macro → eagerly expand inline via `expandMacroInvocation`, mutate node to be the result, re-check for type | **DONE** |
| B+.4 | Add `macroExpansionDepth: int32` to CheckerContext to bound recursion (limit 16) | **DONE** |
| B+.5 | Export `expandMacroInvocation` from `src/compiler/meta/expand.ms` so the checker can call it | **DONE** |
| B+.6 | E2E tests: `const x = answer()` (no annotation), `const y = echoBack(99)` (no annotation), macro returning BinaryExpr | **DONE** |

**Why eager inline expansion?** The deferred (post-check) expand pass had a fatal flaw: variables initialized by macro calls were typed as `unknown` during checkVariableDecl (because the checker couldn't predict the macro's return type). The post-check expansion replaced the AST node with the expanded result, but the variable's symbol type was already fossilized as `unknown`, leading to `void* x = 42` in C codegen. Eager expansion fixes this by running the macro DURING checking — the type is inferred from the actual expansion result, not the placeholder.

**Decoder rule** (unchanged): `@name` is **only** used in decorator position before a declaration (`@log class Foo {}`, see "Decorators") and for built-in directives (`@emit`, `@include`). Everywhere else, macros are called as `name(args)`. `@derive` appears in older notes but is not implemented.

**Files**: `std/meta/node.ms` (1 line), `src/checker/collectPass.ms` (1 line), `src/checker/context.ms` (2 lines), `src/compiler/meta/expand.ms` (1 line: export), `src/checker/checkExprPass.ms` (~50 lines for eager expansion + import)

**Recursion safety**: `macroExpansionDepth` on CheckerContext bounds eager expansion. If a macro returns a call to another macro that returns another, etc., the depth limit (16) catches infinite recursion with a clear error.

**Post-check `expandMacros` pass still runs** — needed for `@`-prefixed macros (decorator position, standalone directives) that don't go through `checkCallExpr`.

### Phase C: quote / unquote Interpolation

| Task | Description |
|------|-------------|
| C1 | Parser: `quote { ... }` block, parse `${ expr }` as interpolation hole | **DONE** |
| C2 | Lower `quote { ... }` → `nodeToASTLiteral` AST at expansion time | **DONE** |
| C3 | Substitute `${expr}` placeholders with evaluated expressions at expansion time | **DONE** |
| C4 | Test: `return quote { ${left} + ${right} };` produces a BinaryExpr | **DONE** |

### Phase D: Macro-Author Sugar — DONE

**The problem**: macro bodies execute in the Raiser VM, which only sees the wrapper Program built by `expandMacroInvocation`. The VM doesn't have access to `std/meta/node.ms` exports — so macro authors couldn't use `NodeKind.X` constants from inside macro bodies. They had to write raw integer ordinals: `return { kind: 7, ... };`.

**Note**: `createNodeAt` is NOT a Raiser-specific function. It's the same `createNodeAt` defined in `std/meta/node.ms` that the compiler itself uses. The issue is reachability: the VM can't import it.

| Task | Description | Status |
|------|-------------|--------|
| D1 | Preprocessing pass: rewrite `NodeKind.X` MemberExpr → integer literal at macro body preparation time | **DONE** (76 NodeKind variants mapped) |
| D2 | Same for `DeclKind.X` | **DONE** (Const/Let/Var) |
| D3 | Wire `preprocessMacroBody` into `expandMacroInvocation` | **DONE** |
| D4 | E2E test: macro using `kind: NodeKind.BinaryExpr` works | **DONE** (`double(21)` returning a BinaryExpr) |
| D5 | Unit tests for ordinals + rewriter | **DONE** (5 new tests in expand.ms) |
| D6 | `createNodeAt(K, D, L)` call rewrite | **DONE** — rewrites to `{ kind: K, line: L.line, column: L.column, ...D }` at preprocessing time |
| D7 | `ExternKind.X`, `NodeFlag.X` rewrites | DEFERRED — add on demand |

**Why preprocessing instead of VM changes**: Preprocessing is a small source-to-source rewrite that happens in `expandMacroInvocation` before building the wrapper Program. Zero changes to the Raiser VM — just walk the macro body AST and rewrite the recognized patterns. Real cross-module imports for the VM (`import { createNodeAt } from "std/meta"` at the VM level) is a much bigger change that comes in Phase E.

**Implementation**: `preprocessMacroBody` in `src/compiler/meta/expand.ms` walks the body AST in place, mutating MemberExpr nodes that match `NodeKind.X` or `DeclKind.X` into NumberLiteral nodes with the corresponding ordinal. The rewrite is idempotent — running on already-rewritten code is a no-op, so the body in `ctx.macroBodyRegistry` can be preprocessed once and reused across invocations.

**Files**: `src/compiler/meta/expand.ms` (~250 lines added — 80-line `nodeKindOrdinal` lookup table + 50-line walker + 70 lines of unit tests)

**v1 limitations** (acceptable, document them):
- `NodeKind` cannot be used as a value: `const k = NodeKind.X; return { kind: k };` won't work — only direct member access in expression position
- `createNodeAt(K, D, L)` rewrite requires `D` to be an inline ObjectLiteral at the call site. Variable references (`const d = {...}; createNodeAt(K, d, L)`) are NOT rewritten — the call survives into the Raiser VM and yields a silent `<object>` placeholder at runtime (no hard error). Verified empirically 2026-05-22. Workaround: keep the object literal inline, or use helper macros.
- No helper functions like `mkNumber`, `mkString` — those need real cross-module support (Phase E)

**What macro authors can write now**:

```ms
import { Node, NodeKind } from "std/meta";

macro double(x: Node): Node {
    return {
        kind: NodeKind.BinaryExpr,    // ← was: kind: 7
        line: x.line,
        column: x.column,
        operator: "+",
        left: x,
        right: x,
    };
}

const y = double(21);   // → 21 + 21 = 42
```

The `NodeKind.BinaryExpr` is rewritten to the integer `7` (or whatever ordinal) at preprocessing time, then the Raiser VM sees the wrapper Program with the ordinal already substituted.

### Phase E: Cross-Module Macros — DONE

| Task | Description | Status |
|------|-------------|--------|
| E1 | Macro body + params carried through ExportedSymInfo | **DONE** |
| E2 | `import { myMacro } from "./macros"` — discover and use cross-module macros | **DONE** |
| E3 | `export macro` syntax in parser | **DONE** |
| E4 | Macro hashing for incremental builds — re-expand only when macro source changes | DEFERRED |
| E5 | `nodeToASTLiteral` full coverage (all 68 NodeKinds) for complex macro args | DEFERRED (21/68 covered) |

### Phase F: Directives Expansion

`@emit` code injection, `@comptime` functions, statement-position `@comptime`. Independent of macro expansion. Mostly already wired in checkExprPass. (Backend-conditional code is `when` — see LANG.md "Conditional Compilation".)

### Dependency Graph

```
0 (module system) ─┐
                   ├─→ A (serialization) ─→ B v1 (expansion) ─→ B+ eager ─┐
                                                                            ├─→ D (macro sugar: NodeKind/createNodeAt rewrite)
                                                                            ├─→ C (quote sugar)
                                                                            └─→ E (cross-module + nodeToASTLiteral full)
F (directives) ─── independent, mostly already wired
```

**Done**: 0, A, B v1, B+ eager, C (quote + `${}`), D (NodeKind/DeclKind + createNodeAt rewrite), E (cross-module macros)
**Next**: F (directives: `@emit`), nodeToASTLiteral full coverage (21/68 → 68/68)

## Key Design Decisions

- **`Node` is compile-time only** — same proven model as standard reference implementations. JSX, `quote`, `createNode` all produce `Node`. Zero `Node` at codegen.
- **No special macro API** — compiler's own AST types are the API. Same proven approach as Haxe (10+ years production). No `MacroContext`, `ASTBuilder`, or `MacroTarget`.
- **Type-checked macros** — checker validates Node access, createNode() calls, `as` casts to `*Data` types before macro ever runs. IMPLEMENTED for macro bodies 2026-07-26: params carry their declared types into the engine compile (`macroParamTypesRegistry`), the body compiles against its OWN module scope (`macroDeclModuleRegistry` → seed symbols — the invoker no longer needs to import `Node`), and engine checker errors surface at the invocation as `Macro '<name>' body: ...` (Severity.Error only; the synthetic wrapper's unused-hints stay quiet). Flat Node-field reads follow the DU access rule (LANG.md "unique field name"): unique across `NodeData` variants → typed direct read (`n.jsxTag: string`); same name with different types (`n.value`) → error demanding a kind-narrow; unknown field → error. The VM wire format is FLAT — `.data` is not populated in macro bodies; construction literals (`{ kind, line, column, ... }`) are key-checked against the same table **at every depth** since 2026-09-15 — a literal nested under a flat wire key is typed through `engineNodeVirtualKeyType`, which returns nothing when the key's type differs across variants, so the DU access rule still holds. A macro's *return* literal remains unchecked (see the decorator section). `@comptime` bodies do report their own checker errors as `@comptime block: …` instead of discarding them. Roadmap: `NodeData` as a real `match (kind)` DU + nested `data` on the wire.
- **Module-scope Node consts** — extends standard reference models to allow `const el = <View/>` at top level, enabling reuse across multiple macros. Erased after expansion.
- **node.nodeType over Context.typeof()** — type info already on every argument Node after phase 2 (module-level statement macros from other modules run before it and see untyped arguments). No separate API call needed (simpler than Haxe).

### Reading types from a macro body (A4)

Three entry points, and picking the wrong one is the usual mistake:

| you have | use | you get |
|---|---|---|
| an argument Node with a type | `arg.nodeType` | the type-AST of that VALUE — class/interface arrives **Ref-wrapped**, so peel `TypeGeneric → typExprArgs[0]` |
| a type the MACRO knows by name | `getTypeImpl(Style)` | that type's implementation, Ref already peeled — `TypeObject` directly; resolved when the body is baked |
| a typed value or reflected field type | `getTypeImpl(value)` | the concrete implementation; Ref/Alias/generic wrappers are expanded at the query root, while nested generic field types retain their identity and can be queried separately |
| a type the CALLER picked: `m<T>(...)` | `getTypeArg()` | the call site's `<T>`, resolved in the CALL SITE scope, Ref peeled |
| a bound symbol (`bindSym`, either mode) | `getType(s)` / `getTypeImpl(s)` | syntax view / implementation view of its checked type; the implementation AST retains the original type identity; no type → `getType` answers `null`, `getTypeImpl` is the compile error `node has no type` (measured 2026-10-25, C and `--target=js`, `src/test/lang/typeImplementationQuery.ms`: a node the macro built; not measured: a `getTypeImpl` of it); a `null` node → `null` |
| a bound symbol | `getImpl(s)` | a copy of its declaration (`ClassDecl`, `FunctionDecl`, …), `null` when the symbol has none; not a symbol → `node is not a symbol`; a `null` node → `null`. A `StructDecl` / `InterfaceDecl` carries `interfaceFields`, `interfaceFieldTypes` and `interfaceFieldDecorators` — one list of `MacroInvocation` nodes (`macroName`, `macroArgs`) per field, empty for an undecorated field — and `baseExprs`, one node per `extends` entry bound to the base the declaring module meant (a generic base is a `TypeGeneric` whose `typExprBase` `getImpl` reads), so a namesake where the macro is called is not the base; measured 2026-10-20 on C, JS and the Raiser, corpus `getImplBaseSymbols` |
| a type written as a string (`propType`, a param type) | `resolveType("A \| null")` | the type-AST the checker resolves for that annotation at the expansion site |
| a type-AST from any query above | `typeKind(t)` | the original checked `TypeKind`, independent of the rendered AST shape; `getTypeImpl` can render a `TypeObject` while retaining a Ref or GenericInstance identity; no type handle → `node carries no type` |
| two type-ASTs | `sameType(a, b)` | the checker's type identity (`resolveType("int32")` twice → true, against `"string"` → false); a non-type node → `sameType needs two type nodes` |
| a bound symbol | `symKind(s)` | its `SymbolKind` (`Class`, `Enum`, `Function`, …); not a symbol → `node is not a symbol` |

A node that a macro returns inside a call to another macro (`callee: bindSym("inner"), arguments: [value]`) arrives with its checker type, so the inner macro's `getType(value)`, `typeKind(value)` and `value.nodeType` answer as they do for an argument written at the call. Measured 2026-10-04 on tree `fa27682b2a79`, C and `--target=js`: one macro deep, two deep, an expression (`n + 1`), a string, and an element of a forwarded list (`src/test/lang/typeImplementationQuery.ms`, corpus `1091-macroForwardedArgumentKeepsItsType`); before, `getType` failed with `node has no type` while `nodeType` still answered. A call that a macro returns keeps its explicit type arguments — `make<int32>(4)`, `holder.build<int32>()`, either under `try`, and `new Cell<int32>()` — and the re-check binds `T` from them (`src/test/lang/macroSourceForms.ms`, corpus `1090-macroForwardsExplicitTypeArguments`); before, `cannot instantiate: 'T'`. Not measured: a macro that builds such a call itself by setting `typeArg` in its return literal.

A call to an overloaded function arrives with its callee typed as the overload the call resolved to: `call.callee.nodeType` and `getType(call.callee)` describe that routine, wherever it was declared in the set, whether the set is local or imported, and whether it is generic (a generic winner shows its instance). Measured 2026-10-04 on tree `d8d99f4d79de`, C and `--target=js`: sets of two and three overloads declared shorter-first and longer-first, a generic overload declared before and after the concrete one, and a set imported from another module (`src/test/lang/macroOverloadWinner.ms`, corpus `1092-macroSeesTheOverloadWinner`); before, the callee showed the first routine declared. The callee a macro returns does not pin that overload: the re-check scores the call by name against its new arguments, so a macro that appends an argument reaches the sibling overload (`withFlag(pick(1))` calls `pick(a, b)`) and one that returns the call unchanged keeps its overload. Not covered, measured on the same tree: the callee of a method call or of an extension call whose name is overloaded still shows the first candidate (`k.m(1, "x")` over `m(a)` and `m(a, b)`, a static method, a `this`-receiver function); the symbol the callee carries is `{ name, symbolKind, modulePath, builtinKind }`.

`getImpl(call.callee)` reads the declaration of the routine the call resolved to, and every resolved name in a body `getImpl` returns, or in a macro argument, arrives as its symbol. Measured 2026-10-07 on a build of main `99a851d7`, C, ORC, danger, JS and ESM (corpus `macroTypedBodyCalleeIdentity`): an imported helper, a same-named helper imported from another module under an alias, the winning overload of a free-function call and an imported module constant each read their own declaration; before, every callee answered `node is not a symbol`. A body read before its declaration, at module level, inside a function or a nested function, comes back checked, so `getType` of its expressions answers (corpus `macroTypedBodyBeforeDeclaration`); before, `node has no type`. A local of the body that a macro places outside its function is an error (`'x' is a local of another function`), not rebound by name. Not measured: a method call's callee through `getImpl`.

```ms
export macro createStyles(sheet: Node): Node {
    const st = getTypeImpl(Style);          // TypeObject, no peel needed
    // st.typExprFieldNames / st.typExprFieldTypes / st.typExprFieldDecorators
}
```

`typExprFieldDecorators[i]` holds the decorators of field `i` as `MacroInvocation` nodes for a class, a struct and an interface alike; for a struct or interface it is the same list the declaration holds in `interfaceFieldDecorators[i]` (LANG.md "Field Decorators"). Their arguments are unevaluated syntax, so a macro that wants a string reads `stringValue(arg)` and an identifier's `name` after a `kind` check.

Both hand back a **type-AST `Node`** (`TypeObject` / `TypeUnion` / `TypeArray` /
`TypeGeneric` / `Identifier` / literal kinds — see `mapTypeToAst` in
`src/compiler/meta/bridge.ms`), NOT the checker's internal `Type`. `std/meta`
declares `Node.nodeType: Type` because that is what the COMPILER stores; inside a
macro body the checker deliberately views it as `Node`, since that is what the VM
wire actually carries. Flat reads (`.typExprFieldNames`, `.discFieldName`, …)
resolve through the same unique-field-name rule as reads on the node itself.

`getTypeImpl(Name)` resolves a declaration known by name in the **macro's declaring
module** and is baked into the body. `getTypeImpl(value)` queries each typed argument,
including concrete generic instances. Unresolvable names are a compile error naming
the macro.

Measured 2026-10-01 on the frozen array/implementation-query candidate over `35a64f3f`,
shared machine: `msc test src/test/lang/typeImplementationQuery.ms` on C and ORC
reported `Tests 306 passed (306)`; `--target=js` reported `Tests 69 passed (69)`.
The old compiler refused the pin with nine type errors. A standalone consumer ran
with identical output on C/DRC, C/ORC, JS and Raiser, covering two generic argument
types, six alias layers, named queries and independently queried recursive fields;
heterogeneous `Object.values` was rejected. These measurements do not certify the
whole name-to-symbol migration, HCR ownership, generic std equality/dump or the full gate.

Why it exists: a macro whose argument is a bare object literal —
`createStyles({ box: {...} })` — gets NO type from `arg.nodeType`, because the
literal has no contextual type at expand time. Before `getTypeImpl` the only way
to validate such a literal against an interface was to demand a witness parameter
from the caller, which framework-facing APIs cannot do.

`getTypeArg()` covers the codec shape — `decode<User>(s)` — where the type is the
caller's choice, not the macro's. It resolves in the call site's scope (that is
where the user spelled the name). Because the value differs per call site, the
macro body is baked into a CLONE and the compiled-macro cache is keyed by
(macro name, type argument); a name-only key would let the first instantiation
poison every later one (`src/test/handoff/macroReflection.ms` pins exactly that).

```ms
export macro decode(s: Node): Node {
    const t = getTypeArg();                 // <User> at this call site
    // ... walk t.typExprFieldNames, emit per-field decode
}
const u = decode<User>(payload);
```

How the type argument gets there: the parser stores it on the Node itself
(`callNode.typeArg`, `parser/expressions/call.ms`), and the
CallExpr→MacroInvocation rewrite replaces only `node.data` — so it survives to
`expandMacroInvocation` untouched. `MacroInvocationData` never needed a slot for
it. (Older notes in this file called type args
unreachable; that was wrong — corrected 2026-07-27.)

⚠ V1 limits: exactly ONE type argument (`m<K, V>(...)` is a clear compile error,
not silent truncation), and a macro DECLARATION still cannot carry type params —
`macro m<T>(x: Node)` does not parse. `getTypeArg()` reads the call site, so no
declaration-side syntax is required.

### Binding symbols from a macro body (bindSym)

`bindSym` has two modes, picked by the shape of its argument (measured 2026-09-10):

| call | resolved in | when | name not found |
|---|---|---|---|
| `bindSym("name")` — a string literal | the scope where the MACRO is defined (module scope for a top-level macro) | once, when the body is baked; the baked body is cached per macro | compile error `Macro 'm': bindSym cannot resolve 'name' in the macro's module scope` |
| `bindSym(expr)` — anything else | the scope where the macro is EXPANDED: the call site's scope for an expression macro, the enclosing function's for a decorator on a nested class | at every expansion, while the macro runs | `null`, no error — test it (`if (s == null) error(...)`) |

A string literal in a routine the macro calls (a helper beside the macro, a `@comptime` function of
another module, a generic one, one reached through another helper) resolves in the scope where that
routine is declared, as one in the macro body does, and the file that expands the macro needs no
import for it. A name not found there is the compile error
`'helper': bindSym cannot resolve 'name' in its module scope`. Measured 2026-11-30 on C,
`--target=js` and `--target=raiser` (corpus `macroHelperBindSymHomeScope`, `7 7 9 2 found`); before,
the helper's literal resolved at the expansion site and answered `null` unless that file imported the
name. Not measured: a helper declared inside a function body.

The static form splices an Identifier that carries the resolved symbol itself — the
node arrives back in the checker with `NodeFlag.BoundSym` + `Node.resolvedSym`
set (bridge bound-symbol registry), and the checker uses that symbol instead of
looking the name up in the USER's scope. The reference implementation's static
model (a symbol node in the macro output; re-checked, never re-bound):

- the call site needs NO imports for names the macro emits;
- a user-local declaration of the same name CANNOT hijack the macro's callee
  (`src/test/lang/macroSourceForms.ms` pins both);
- non-exported helpers of the macro's own module are bindable.

Inside the macro body both forms return the same node: `resolvedSym` carries `name`, `symbolKind`,
`modulePath` (the declaring module, also for a name the macro's module imports) and `builtinKind`, so a
macro can compare a callee's module with `bindSym("helper").resolvedSym.modulePath`. Measured 2026-10-12
on C and `--target=js` (corpus `bindSymLiteralCarriesSymbol`); before, the literal form read `resolvedSym`
as `null`. The literal form needs `Node` imported from `"std/meta"` in the macro's module, as the macro's
own signature does.

```ms
import { cborText } from "./builder";   // the MACRO's module imports it once

export macro enc(t: Node): Node {
    return { kind: NodeKind.CallExpr, line: t.line, column: t.column,
        callee: bindSym("cborText"), arguments: [t] };
}
```

A string literal bakes once per macro body (`bakeTypeIntrinsics`); a name
computed at macro runtime goes through the dynamic form instead (the
atomic-builder dispatch in `std/serialize/cbor/encode.ms` predates it and keeps
static branches with one bindSym per candidate). Binding an overloaded name
binds the whole overload set; call-site scoring still picks the winner.
Unresolvable names are a compile error naming the macro in the static form and
`null` in the dynamic one. The dynamic form is what a decorator uses to look at
the scope it is expanded in — `bindSym("local" + "Count")` from a decorator on a
class declared inside a function finds that function's `localCount: int32`
(guard `decoratorNested`), while the literal form looks in the macro's own
module and does not.

Bound MACROS work too (V2): `bindSym("cborValueOf")` on a macro name carries the
macro symbol; expansion fetches the body/params from the DECLARING module's
registries (`expandMacroInvocation` regCtx via `lookupModuleCtx(sym.modulePath)`),
so a macro can emit calls to sibling macros the user never imported. A bound
identifier also survives passing THROUGH another macro as an argument — all
three serializers (`nodeToValue`, `readNodeFromObject`, `nodeToASTLiteral`)
carry `symHandle`. Net effect on the CBOR codec: the user imports exactly ONE
name (`cborEncode`).

⚠ Remaining limits: generic symbols are rejected in the static form
(monomorphization would redirect the bound symbol), and there is no gensym
hygiene yet — bindSym stops the USER capturing the MACRO's names, not the
macro's emitted locals shadowing the user's (build when a real consumer emits
locals).
- **quote is sugar** — everything `quote { }` does can be done with `createNode()`. Complex macros use createNode() for full control.
- **Raiser VM is sufficient** — executes MetaScript natively, ~0.5ms startup, negligible compile-time cost.
- **std/meta as stable API** — decouples macro authors from internal file paths.
