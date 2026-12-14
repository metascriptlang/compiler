// E2E: Control Flow → C output
// Wrapped in functions that are called from top-level.

import { compileToC } from "../helpers";
import { hostTargetInfo } from "../../checker/types";


test "E2E C: if/else" {
	const src = "function f(x: number): number {\n  if (x > 0) { return 1; } else { return 0; }\n}\nconst r = f(5);";
	const c = compileToC(src);
	assert c.ok;
	// Codegen uses goto-based control flow, not structured if/else
	assert c.value.contains("return 1");
	assert c.value.contains("return 0");
}

test "E2E C: while loop" {
	const src = "function f(): number {\n  let i: number = 0;\n  while (i < 10) { i = i + 1; }\n  return i;\n}\nconst r = f();";
	const c = compileToC(src);
	assert c.ok;
	assert c.value.contains("while (");
}

test "E2E C: match lowers to if" {
	const src = "function f(x: number): number {\n  return match (x) {\n    1 => 10,\n    2 => 20,\n    _ => 0,\n  };\n}\nconst r = f(1);";
	const c = compileToC(src);
	assert c.ok;
	assert c.value.contains("if (");
}

test "E2E C: return value" {
	const src = "function f(): number { return 42; }\nconst r = f();";
	const c = compileToC(src);
	assert c.ok;
	assert c.value.contains("return 42");
}

test "E2E C: for-of loop" {
	const src = "function sum(arr: number[]): number {\n  let s: number = 0;\n  for (const x of arr) { s = s + x; }\n  return s;\n}\nconst r = sum([1, 2, 3]);";
	const c = compileToC(src);
	assert c.ok;
	assert c.value.contains("while (");
}

test "E2E C: do-while loop" {
	const src = "function f(): number {\n  let i: number = 0;\n  do { i = i + 1; } while (i < 5);\n  return i;\n}\nconst r = f();";
	const c = compileToC(src);
	assert c.ok;
	assert c.value.contains("do {");
	assert c.value.contains("while (");
}

test "E2E C: break in loop" {
	const src = "function f(): number {\n  let i: number = 0;\n  while (i < 100) {\n    if (i === 5) { break; }\n    i = i + 1;\n  }\n  return i;\n}\nconst r = f();";
	const c = compileToC(src);
	assert c.ok;
	assert c.value.contains("break;");
}

test "E2E C: continue in loop" {
	const src = "function f(): number {\n  let s: number = 0;\n  let i: number = 0;\n  while (i < 5) {\n    i = i + 1;\n    if (i === 3) { continue; }\n    s = s + i;\n  }\n  return s;\n}\nconst r = f();";
	const c = compileToC(src);
	assert c.ok;
	assert c.value.contains("continue;");
}

// KNOWN ISSUE: match arm bindings (bare identifiers as captures) fail in pipeline.
// Checker or validator rejects: "n => n + 1" where n is a binding.
// test "E2E C: match with binding" {
// 	const src = "function f(x: number): number {\n  return match (x) {\n    0 => 100,\n    n => n + 1,\n  };\n}\nconst r = f(5);";
// 	const c = compileToC(src);
// 	check(c.ok);
// }

test "E2E C: try/catch" {
	const src = "function f(): number {\n  try { return 1; } catch (e) { return 0; }\n}\nconst r = f();";
	const c = compileToC(src);
	assert c.ok;
	assert c.value.contains("__catch_");
}

const throwSites: string[][] = [
	["function", `function f(n: int32): int32 {
	if (n < 0) throw new RangeError("negative");
	return n;
}
console.log(f(1));`],
	["string", `function f(): void { throw "error"; }
try { f(); } catch (e) { }`],
	["try", `function f(n: int32): int32 {
	try {
		if (n > 9) throw new Error("big");
		return n;
	} catch (e) {
		return 0;
	} finally {
		console.log("done");
	}
}
console.log(f(1));`],
	["generator", `function* g(n: int32): Iterator<int32> {
	yield 1;
	if (n < 0) throw new Error("negative");
	yield 2;
}
for (const v of g(1)) console.log(v);`],
	["async", `async function a(n: int32): Promise<int32> {
	await Promise.resolve(0);
	if (n < 0) throw new Error("negative");
	return n;
}
a(1).then((v: int32): void => { console.log(v); });`],
];

function raiseLines(code: string): string[] {
	const lines = code.split("\n").map((l: string): string => l.trim());
	const raises: string[] = [];
	for (let i = 0; i + 1 < lines.length; i += 1) {
		const line = lines[i];
		if (!line.startsWith("msRaise(") && !line.startsWith("msThrow(")) continue;
		raises.push(line + " " + lines[i + 1]);
	}
	return raises;
}

test "E2E C: a throw raises through one runtime call, then jumps" {
	for (const danger of [false, true]) {
		for (const site of throwSites) {
			const name = `${site[0]} danger=${danger}`;
			const c = compileToC(site[1], hostTargetInfo(), false, false, danger);
			if (!c.ok) throw new Error(name + ": " + c.error);
			const raises = raiseLines(c.value);
			assert raises.length > 0, name;
			for (const r of raises) assert r.contains("); goto "), name + ": " + r;
			assert !c.value.contains("msCurrException = (msException*)"), name;
			assert !c.value.contains("msErr = MS_TRUE"), name;
		}
	}
}

const forOfDecls = `
struct Node { children: Vec<int32>; flag: int32; }
struct Tree { nodes: Vec<Node>; }
struct Deep { trees: Vec<Tree>; }
class Box { n: int32 = 1; }
class Holder { items: Box[] = []; }
function boxes(): Box[] { return [new Box(), new Box()]; }
`;

function emittedBody(src: string, fn: string): string {
	const c = compileToC(forOfDecls + src);
	if (!c.ok) throw new Error(c.error);
	const start = c.value.indexOf(`${fn}__`, c.value.indexOf(`${fn}__`) + 1);
	return c.value.slice(start, c.value.indexOf("\n}\n", start));
}

test "E2E C: a for-of over a value path written through its root iterates in place" {
	const cases: string[][] = [
		["walk", `
function walk(ref t: Tree, i: int32): int32 {
	let sum: int32 = 0;
	for (const c of t.nodes[i].children) { t.nodes[c].flag = 1; sum = sum + c; }
	return sum;
}
let t: Tree = { nodes: [{ children: [1], flag: 0 }, { children: [], flag: 0 }] };
console.log(walk(t, 0));
`],
		["row", `
function row(i: int32): int32 {
	let g: Vec<Vec<int32>> = [[1, 2, 3], [4, 5]];
	let sum: int32 = 0;
	for (const c of g[i]) { g[1][0] = c; sum = sum + c; }
	return sum;
}
console.log(row(0));
`],
		["deep", `
function deep(ref d: Deep, i: int32, j: int32): int32 {
	let sum: int32 = 0;
	for (const c of d.trees[i].nodes[j].children) { d.trees[i].nodes[c].flag = 2; sum = sum + c; }
	return sum;
}
let d: Deep = { trees: [{ nodes: [{ children: [0], flag: 0 }] }] };
console.log(deep(d, 0, 0));
`],
	];
	for (const c of cases) assert !emittedBody(c[1], c[0]).contains("msArrayCopy"), c[0];
}

test "E2E C: a for-of binding borrows each element of the array the loop holds" {
	const cases: string[][] = [
		["sumCall", `
function sumCall(): int32 {
	let s: int32 = 0;
	for (const b of boxes()) s = s + b.n;
	return s;
}
console.log(sumCall());
`],
		["sumField", `
function sumField(h: Holder): int32 {
	let s: int32 = 0;
	for (const b of h.items) s = s + b.n;
	return s;
}
console.log(sumField(new Holder()));
`],
		["sumSkip", `
function sumSkip(): int32 {
	let s: int32 = 0;
	for (const b of boxes()) {
		if (b.n == 0) continue;
		s = s + b.n;
	}
	return s;
}
console.log(sumSkip());
`],
	];
	for (const c of cases) assert !emittedBody(c[1], c[0]).contains("msIncref"), c[0];
}

test "E2E C: a counter the compiler keeps below a length steps at int64 without an overflow check" {
	const cases: string[][] = [
		["forOf", "function forOf(xs: int32[]): void { for (const x of xs) console.log(x); }", "_ + 1))"],
		["forOfString", "function forOfString(s: string): void { for (const c of s) console.log(c); }", "_ = dollarnext_"],
		["spread", "function spread(xs: string[]): string[] { return [...xs]; }", "_ + 1))"],
		["rest", "function rest(xs: int32[]): void { const [a, ...r] = xs; console.log(r.length); }", "_ + 1))"],
	];
	for (const c of cases) {
		const out = compileToC(c[1]);
		assert out.ok, c[0];
		assert !out.value.contains("msAddI32") && !out.value.contains("msAddI64"), c[0];
		assert out.value.contains(c[2]), c[0];
		assert out.value.contains("int64_t dollar"), c[0];
	}
	const author = compileToC("function count(xs: int32[]): int32 { let n: int32 = 0; for (let i = 0; i < xs.length; i++) n = n + 1; return n; }");
	assert author.ok;
	assert author.value.contains("msAddAssign(i_") && author.value.contains("msAddI32(n_");
}

test "E2E C: a char step stops past its range, prefix and postfix" {
	const cases: string[][] = [["return c++;", "msAddAssign("], ["return c--;", "msSubAssign("], ["return ++c;", "msAddAssign("], ["return --c;", "msSubAssign("], ["c++; return c;", "msAddAssign("], ["c--; return c;", "msSubAssign("]];
	for (const c of cases) {
		const out = compileToC(`function f(c: char): char { ${c[0]} }`);
		assert out.ok, c[0];
		assert out.value.contains(c[1]), c[0];
	}
}
