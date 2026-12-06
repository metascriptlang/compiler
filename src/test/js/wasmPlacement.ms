// `@wasm` marks an exported function for wasm placement on a js build; the functions it calls follow it.

import { parseSource } from "../../parser/statements/validation";
import "../../parser/statements/core";
import "../../compiler/meta/decorators";
import { checkProgram } from "../../checker/checkPass";
import { hasErrors } from "../../checker/context";
import { Node, NodeKind, ProgramData } from "../../ast/node";
import { isJsSideCode } from "../../checker/sendable";
import {
	wasmFunctionNames,
	withoutWasmFunctions,
} from "../../compiler/wasmBoundary/placement";

function parsed(src: string): Node {
	const pr = parseSource(src);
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
	assert letClosure.contains("the module variable 'base' is used by wasm-placed function 'f'"), letClosure;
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
	assert checkErrorText(
		"let hits = 0;\nlet count = 0;\n@wasm\nexport function hit(): int32 { hits += 1; return hits; }\nexport function bump(): int32 { count += 1; return count; }\nconsole.log(`${count}`);\n",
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
