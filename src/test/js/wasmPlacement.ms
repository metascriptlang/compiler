// `@wasm` marks an exported function for wasm placement on a js build; the functions it calls follow it.

import { parseSource } from "../../parser/statements/validation";
import "../../parser/statements/core";
import "../../compiler/meta/decorators";
import { checkProgram } from "../../checker/checkPass";
import { hasErrors } from "../../checker/context";
import { Node, NodeKind, ProgramData } from "../../ast/node";
import { isJsSideCode } from "../../checker/sendable";
import { createDefineTable } from "../../compiler/defines";
import {
	wasmFunctionNames,
	withoutWasmFunctions,
} from "../../compiler/wasmBoundary/placement";

function parsed(src: string): Node {
	const pr = parseSource(src, createDefineTable());
	if (!pr.ok) throw new Error(
		`internal: test source failed to parse: ${pr.error}`,
	);
	return pr.value;
}

function checked(src: string): Node {
	const program = parsed(src);
	const ctx = checkProgram(program);
	if (hasErrors(ctx)) throw new Error(
		`internal: test source failed to check: ${ctx.errors[0].message}`,
	);
	return program;
}

function checkErrorText(src: string): string {
	const ctx = checkProgram(parsed(src));
	if (!hasErrors(ctx)) return "";
	return ctx.errors[0].message;
}

test "@wasm on exported functions checks clean and names only those functions" {
	const src =
		"@wasm\nexport function f(): int32 { return g() + 1; }\nexport function g(): int32 { return 1; }\n@wasm\nexport function h(x: int32): int32 { return x; }\n";
	assert checkErrorText(src) == "";
	const names = wasmFunctionNames(checked(src));
	assert names.length == 2;
	assert names[0] == "f";
	assert names[1] == "h";
	assert wasmFunctionNames(parsed("export function f(): int32 { return 1; }\n"))
		.length == 0;
	const stripped = withoutWasmFunctions(checked(src));
	assert (stripped.data as ProgramData).programStmts.length == 1;
}

test "the module-level @wasm(); form is an error that points at function marking" {
	assert checkErrorText(
		"@wasm();\nexport function f(): int32 { return 1; }\n",
	).contains("@wasm marks a function, not a module");
}

test "@wasm is refused with an argument, off an export, inside a function and on a class method" {
	assert checkErrorText(
		'@wasm("x")\nexport function f(): int32 { return 1; }\n',
	).contains("@wasm takes no arguments");
	assert checkErrorText("@wasm\nfunction f(): int32 { return 1; }\n").contains(
		"@wasm applies to an exported module-level function",
	);
	assert checkErrorText(
		"export function outer(): int32 {\n\t@wasm\n\tfunction f(): int32 { return 1; }\n\treturn f();\n}\n",
	).contains("@wasm applies to an exported module-level function");
	assert checkErrorText(
		"export class C {\n\t@wasm\n\tget(): int32 { return 1; }\n}\n",
	).contains("a class method cannot be placed in wasm yet");
}

test "a wasm-placed function may keep its callback, directly or through a helper" {
	assert checkErrorText(
		"let saved: ((x: int32) => int32) | null = null;\n@wasm\nexport function keep(cb: (x: int32) => int32): int32 { saved = cb; return 0; }\n",
	) == "";
	assert checkErrorText(
		"const all: ((x: int32) => int32)[] = [];\nfunction remember(f: (x: int32) => int32): void { all.push(f); }\n@wasm\nexport function keep(cb: (x: int32) => int32): int32 { remember(cb); return 0; }\n",
	) == "";
}

test "module state that only wasm-placed code uses lives in wasm, directly or through a helper" {
	assert checkErrorText(
		"let count = 0;\n@wasm\nexport function bump(): int32 { count += 1; return count; }\n",
	) == "";
	assert checkErrorText(
		"const cells: int32[] = [];\nfunction add(v: int32): void { cells.push(v); }\n@wasm\nexport function push(v: int32): int32 { add(v); return cells.length; }\n@wasm\nexport function size(): int32 { return cells.length; }\n",
	) == "";
}

test "module state that JS-side code also uses is refused, at the JS-side use" {
	const fromFn = checkErrorText(
		"let count = 0;\n@wasm\nexport function bump(): int32 { count += 1; return count; }\nexport function peek(): int32 { return count; }\n",
	);
	assert fromFn.contains(
		"the module variable 'count' is used by wasm-placed function 'bump' and also by 'peek' at 4:",
	);
	const fromTop = checkErrorText(
		"let count = 0;\nfunction read(): int32 { return count; }\n@wasm\nexport function peek(): int32 { return read(); }\ncount = 5;\n",
	);
	assert fromTop.contains(
		"is used by wasm-placed function 'peek' through 'read' and also by top-level code at 5:",
	);
	const helper = checkErrorText(
		"let count = 0;\nfunction tick(): void { count += 1; }\n@wasm\nexport function bump(): void { tick(); }\nexport function jsTick(): void { tick(); }\n",
	);
	assert helper.contains(
		"'tick' uses module state that only wasm-placed code may use, and 'jsTick' at 5:",
	);
	const exportedHelper = checkErrorText(
		"let count = 0;\nexport function tick(): void { count += 1; }\n@wasm\nexport function bump(): void { tick(); }\n",
	);
	assert exportedHelper.contains(
		"'tick' uses module state that only wasm-placed code may use, and it is exported",
	);
	const exportedVar = checkErrorText(
		"export let count = 0;\n@wasm\nexport function bump(): int32 { count += 1; return count; }\n",
	);
	assert exportedVar.contains("uses the module variable 'count' at 3:");
	assert exportedVar.contains("which is exported");
}

test "module state wasm-placed code reaches through a construction, an override or an operator is refused like a direct use" {
	const peek = "export function peek(): int32 { return count; }\n";
	const ctor = checkErrorText(
		"let count = 0;\nclass C { constructor() { count += 1; } }\n@wasm\nexport function make(): int32 { const c = new C(); return 1; }\n" + peek,
	);
	assert ctor.contains(
		"the module variable 'count' is used by wasm-placed function 'make' through 'C.constructor' and also by 'peek' at 5:",
	), ctor;
	const field = checkErrorText(
		"let count = 0;\nfunction tick(): int32 { count += 1; return count; }\nclass B { n: int32 = 0; }\nclass C extends B { v: int32 = tick(); }\n@wasm\nexport function make(): int32 { return new C().n; }\n" + peek,
	);
	assert field.contains("wasm-placed function 'make' through 'tick' and also by 'peek'"), field;
	const override = checkErrorText(
		"let count = 0;\nclass A { m(): int32 { return 0; } }\nclass B extends A { m(): int32 { count += 1; return count; } }\n@wasm\nexport function run(): int32 { const a: A = new B(); return a.m(); }\n" + peek,
	);
	assert override.contains("wasm-placed function 'run' through 'm' and also by 'peek'"), override;
	const operator = checkErrorText(
		"let count = 0;\nstruct V { x: int32; }\nfunction `+`(a: V, b: V): V { count += 1; return { x: a.x + b.x }; }\n@wasm\nexport function sum(): int32 { const a: V = { x: 1 }; const b: V = { x: 2 }; return (a + b).x; }\n" + peek,
	);
	assert operator.contains("wasm-placed function 'sum' through '+' and also by 'peek'"), operator;
	const stateless = checkErrorText(
		"let count = 0;\nclass C { n: int32 = 1; constructor() { this.n = 2; } }\n@wasm\nexport function make(): int32 { return new C().n; }\n" + peek,
	);
	assert stateless == "", stateless;
	const unreached = checkErrorText(
		"let count = 0;\nclass C { bump(): void { count += 1; } }\n@wasm\nexport function one(): int32 { return 1; }\n" + peek,
	);
	assert unreached == "", unreached;
}

test "a JS-side construction or call of a routine that touches wasm-reached module state is refused" {
	const jsNew = checkErrorText(
		"let count = 0;\nclass C { constructor() { count += 1; } }\n@wasm\nexport function make(): int32 { const c = new C(); return 1; }\nexport function jsMake(): C { return new C(); }\n",
	);
	assert jsNew.contains("'C.constructor' uses module state that only wasm-placed code may use, and 'jsMake' at 5:"), jsNew;
	const exported = checkErrorText(
		"let count = 0;\nexport class C { constructor() { count += 1; } }\n@wasm\nexport function make(): int32 { const c = new C(); return 1; }\n",
	);
	assert exported.contains("'C.constructor' uses module state that only wasm-placed code may use, and it is exported"), exported;
	const alone = checkErrorText(
		"let count = 0;\nclass C { constructor() { count += 1; } }\n@wasm\nexport function make(): int32 { const c = new C(); return count; }\n",
	);
	assert alone == "", alone;
}

test "state a wasm-placed method touches is exposed through an exported subclass that inherits it, not through one that overrides it" {
	const wasm = "@wasm\nexport function make(): int32 { return new A().bump(); }\n";
	const state = "let count = 0;\nclass A { bump(): int32 { count += 1; return count; } }\n";
	const inherited = checkErrorText(state + "export class B extends A {}\n" + wasm);
	assert inherited.contains("'bump' uses module state that only wasm-placed code may use, and 'B', which inherits it from 'A', is exported"), inherited;
	assert inherited.contains("keep 'B' unexported, or keep the module state out of 'bump'"), inherited;
	const deeper = checkErrorText(state + "class M extends A {}\nexport class B extends M {}\n" + wasm);
	assert deeper.contains("'B', which inherits it from 'A', is exported"), deeper;
	const overridden = checkErrorText(state + "export class B extends A { bump(): int32 { return 0; } }\n" + wasm);
	assert overridden == "", overridden;
	const unexported = checkErrorText(state + "class B extends A {}\n" + wasm);
	assert unexported == "", unexported;
	const construct = checkErrorText(
		"let count = 0;\nclass A { constructor() { count += 1; } }\nexport class B extends A {}\n@wasm\nexport function make(): int32 { new B(); return count; }\n",
	);
	assert construct.contains("'A.constructor' uses module state that only wasm-placed code may use, and 'B', which runs it when built, is exported"), construct;
	const generic = checkErrorText(
		"let count = 0;\nclass A<T> { bump(): int32 { count += 1; return count; } }\nexport class B extends A<int32> {}\n@wasm\nexport function make(): int32 { return new B().bump(); }\n",
	);
	assert generic.contains("'B', which inherits it from 'A', is exported"), generic;
	const staticMethod = checkErrorText(
		"let count = 0;\nclass A { static bump(): int32 { count += 1; return count; } }\nexport class B extends A {}\n@wasm\nexport function make(): int32 { return A.bump(); }\n",
	);
	assert staticMethod.contains("'B', which inherits it from 'A', is exported"), staticMethod;
	const staticField = checkErrorText(
		"class A { static n: int32 = 0; }\nexport class B extends A {}\n@wasm\nexport function make(): int32 { A.n += 1; return A.n; }\n",
	);
	assert staticField.contains("which 'B' inherits from 'A' and is exported"), staticField;
	const hiddenField = checkErrorText(
		"class A { static n: int32 = 0; }\nexport class B extends A { static n: int32 = 5; }\n@wasm\nexport function make(): int32 { A.n += 1; return A.n; }\n",
	);
	assert hiddenField == "", hiddenField;
	const alias = checkErrorText(state + "export type T = A;\n" + wasm);
	assert alias.contains("'A', which declares it, is named by an exported type alias"), alias;
}

test "a JS-side construction of a class that runs a touching method is refused, in a function, at top level and in a generic body" {
	const state = "let count = 0;\nclass A { bump(): int32 { count += 1; return count; } }\n";
	const wasm = "@wasm\nexport function make(): int32 { return new A().bump(); }\n";
	const inFunction = checkErrorText(state + "export function mk(): A { return new A(); }\n" + wasm);
	assert inFunction.contains("'bump' uses module state that only wasm-placed code may use, and 'mk' at 3:"), inFunction;
	assert inFunction.contains("builds a 'A' on the JS side"), inFunction;
	const topLevel = checkErrorText(state + "export const inst = new A();\n" + wasm);
	assert topLevel.contains("and top-level code at 3:"), topLevel;
	const generic = checkErrorText(state + "export function mk<T>(x: T): A { return new A(); }\n" + wasm);
	assert generic.contains("and 'mk' at 3:"), generic;
	const subclass = checkErrorText(state + "class B extends A {}\nexport function mk(): B { return new B(); }\n" + wasm);
	assert subclass.contains("builds a 'B' on the JS side"), subclass;
	const overridden = checkErrorText(state + "class B extends A { bump(): int32 { return 0; } }\nexport function mk(): B { return new B(); }\n" + wasm);
	assert overridden == "", overridden;
	const stateless = checkErrorText(state + "class C { v: int32 = 7; }\nexport function mk(): C { return new C(); }\n" + wasm);
	assert stateless == "", stateless;
	const placed = checkErrorText(state + "@wasm\nexport function other(): int32 { const a = new A(); return 1; }\n" + wasm);
	assert placed == "", placed;
}

test "a module const closure is a routine of the module-state refusal, like a function declaration" {
	const head = "function seed(): int32 { return 40; }\nlet base = seed();\n";
	assert checkErrorText(
		head + "const add = (n: int32): int32 => base + n;\n@wasm\nexport function f(): int32 { return add(2); }\n",
	) == "";
	assert checkErrorText(
		head + "const add = function (n: int32): int32 { return base + n; };\n@wasm\nexport function f(): int32 { return [2].map(add)[0]; }\n",
	) == "";
	assert checkErrorText(
		"const inc = (n: int32): int32 => n + 1;\n@wasm\nexport function f(): int32 { return inc(2); }\nexport function g(): int32 { return inc(3); }\n",
	) == "";
	const fromTop = checkErrorText(
		head + "const add = (n: int32): int32 => base + n;\n@wasm\nexport function f(): int32 { return add(2); }\nconst g = add;\n",
	);
	assert fromTop.contains(
		"'add' uses module state that only wasm-placed code may use, and top-level code at 6:11 calls it on the JS side",
	), fromTop;
	const asCallback = checkErrorText(
		head + "const add = (n: int32): int32 => base + n;\n@wasm\nexport function f(): int32 { return add(2); }\n[1].map(add);\n",
	);
	assert asCallback.contains("'add' uses module state that only wasm-placed code may use, and top-level code at 6:"), asCallback;
	const exported = checkErrorText(
		head + "export const add = (n: int32): int32 => base + n;\n@wasm\nexport function f(): int32 { return add(2); }\n",
	);
	assert exported.contains("'add' uses module state that only wasm-placed code may use, and it is exported"), exported;
	const letClosure = checkErrorText(
		"let base = 40;\nlet add = (n: int32): int32 => base + n;\n@wasm\nexport function f(): int32 { return add(2); }\nexport function g(): int32 { return base; }\n",
	);
	assert letClosure.contains(
		"the module variable 'base' is used by top-level code at 2:",
	) && letClosure.contains("beside wasm-placed function 'f' that uses the module variable 'add'"), letClosure;
}

test "a mutable static field is module state: wasm-placed code and JS-side code cannot share it" {
	const fromTop = checkErrorText(
		"class Counter { static total: int32 = 0; }\n@wasm\nexport function bump(): int32 { Counter.total += 1; return Counter.total; }\nconsole.log(`${Counter.total}`);\n",
	);
	assert fromTop.contains(
		"the static field 'Counter.total' is used by wasm-placed function 'bump' and also by top-level code at 4:",
	), fromTop;
	const exported = checkErrorText(
		"export class Counter { static total: int32 = 0; }\n@wasm\nexport function bump(): int32 { Counter.total += 1; return Counter.total; }\n",
	);
	assert exported.contains("uses the static field 'Counter.total' at 3:"), exported;
	assert exported.contains("which is exported");
	assert checkErrorText(
		"class Counter { static total: int32 = 0; }\n@wasm\nexport function bump(): int32 { Counter.total += 1; return Counter.total; }\n",
	) == "";
	assert checkErrorText(
		"export class Limits { static readonly MAX: int32 = 10; }\n@wasm\nexport function cap(n: int32): int32 { return n > Limits.MAX ? Limits.MAX : n; }\nconsole.log(`${Limits.MAX}`);\n",
	) == "";
}

test "const values and unrelated module state stay usable on both sides" {
	assert checkErrorText(
		'const LIMIT = 10;\nconst NAME = "x";\n@wasm\nexport function cap(n: int32): int32 { return n > LIMIT ? LIMIT : n + NAME.length; }\nexport function jsCap(): int32 { return LIMIT; }\n',
	) == "";
	assert checkErrorText(
		"let count = 0;\nexport function bump(): int32 { count += 1; return count; }\n@wasm\nexport function twice(n: int32): int32 { return n * 2; }\n",
	) == "";
}

const HANDLE_SRC = `
@builtin("FfiHandle")
export struct Handle<T> { ptr: Ptr<void>; }
export function value<T>(this h: Handle<T>): T { return h.ptr as T; }
export function retain<T>(this h: Handle<T>): void {}
export class Counter { n: int32 = 0; }
`;

function lentError(body: string): string {
	return checkErrorText(
		HANDLE_SRC +
			`@wasm\nexport function keep(h: Handle<Counter>): int32 { ${body} }\n`,
	);
}

test "a lent Handle parameter is only read through value()" {
	const lent =
		"Handle<Counter> parameter h is lent for the call: use it only as h.value()";
	assert lentError("return h.value().n;") == "";
	assert lentError("const c = h.value(); return c.n;") == "";
	assert lentError("const g = h; return g.value().n;").contains(lent);
	assert lentError("h.retain(); return 0;").contains(lent);
	assert lentError("const f = (): int32 => h.value().n; return f();").contains(
		lent,
	);
}

const VIEW_SRC = `
@builtin("FfiHandle")
export struct Handle<T> { ptr: Ptr<void>; }
@builtin("FfiVecBox")
export class VecBox<T> { items: Vec<T> = []; }
export function view<T>(this h: Handle<VecBox<T>>, f: (v: Span<T>) => void): void {}
const kept: Span<int32>[] = [];
function stash(v: Span<int32>): void { kept.push(v); }
`;

function viewError(body: string): string {
	return checkErrorText(
		VIEW_SRC +
			`export function run(h: Handle<VecBox<int32>>): void { ${body} }\n`,
	);
}

test "a view callback may index and set its Span but not keep it" {
	const ok = viewError("h.view((v: Span<int32>): void => { v[0] = v[1]; });");
	assert ok == "", ok;
	const escapes = "Span v escapes its view";
	const inline = "h.view((v: Span<int32>): void => { kept.push(v); });";
	assert viewError(inline).contains(escapes), viewError(inline);
	assert viewError("h.view(stash);").contains(escapes);
	const bound = "const f = (v: Span<int32>): void => { kept.push(v); }; "
		+ "h.view(f);";
	assert viewError(bound).contains(escapes), viewError(bound);
}

test "the wasm half keeps a user module's declarations and directives, not its top-level code or blocks" {
	const stmts = (parsed([
		"console.log(\"once\");",
		"let n: int32 = 1;",
		"if (n > 0) { n = 2; }",
		"for (const x of [1]) n += x;",
		"{ n = 3; }",
		"{ let inner: int32 = 4; }",
		"@emit(\"int keptByC;\");",
		"export function f(): int32 { return n; }",
	].join("\n")).data as ProgramData).programStmts;
	const kept = stmts.filter((s) => !isJsSideCode(s)).map((s) => s.kind);
	assert kept.length == 3;
	assert kept[0] == NodeKind.VariableDecl;
	assert kept[1] == NodeKind.ExprStmt;
	assert kept[2] == NodeKind.ExportDecl;
}
