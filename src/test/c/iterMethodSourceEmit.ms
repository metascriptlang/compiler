// E2E C: a generator method of a class is a source of a fused loop like a generator function: the receiver is bound
// once, and there is no iterator value, no result struct and no call through a closure. A method a subclass overrides
// stays a call through its dispatcher, because the receiver's class is not known at the site.

import { builtModuleC } from "../helpers";

function routineOf(c: string, name: string): string {
	for (const line of c.split("\n")) {
		if (line.includes(` ${name}__`) && line.endsWith(") {")) {
			const at = c.indexOf(line + "\n");
			const end = c.indexOf("\n}\n", at);
			return c.slice(at, end < 0 ? c.length : end);
		}
	}
	return "error: no definition of " + name;
}

const RANGE = "class Range {\n\tlo: int32;\n\thi: int32;\n\tconstructor(lo: int32, hi: int32) { this.lo = lo; this.hi = hi; }\n"
	+ "\t*items(): Iterator<int32> { for (let i = this.lo; i < this.hi; i++) yield i; }\n"
	+ "\t*toItems(): Iterator<int32> { for (let i = this.lo; i < this.hi; i++) yield i; }\n}\n";
const TWICE = "class Twice extends Range {\n\t*items(): Iterator<int32> { for (let i = this.lo; i < this.hi; i++) { yield i; yield i; } }\n}\n";
const SUPERING = "class Calls extends Range {\n\t*items(): Iterator<int32> { for (const x of super.items()) yield x + 1; }\n}\n";
const IDLE = "class Idle extends Range {\n\tcount(): int32 { return 0; }\n}\n";

function builtF(name: string, classes: string, fn: string, call: string): string {
	const c = builtModuleC("iterMethodSourceEmit", name, `${classes}${fn}\nconsole.log(${call});\n`, ["--danger"]);
	return c.startsWith("error:") ? c.slice(0, 400) : routineOf(c, "f");
}

function fused(f: string): string {
	if (f.startsWith("error:")) return f;
	for (const token of ["msClosure", "IteratorResult", "_next", "Lazy", "Iterator__"]) {
		if (f.includes(token)) return `keeps '${token}':\n${f}`;
	}
	const loops = f.split("while (1)").length - 1;
	return loops == 1 ? "" : `has ${loops} loops:\n${f}`;
}

test "a for-of over a method call on a parameter is one loop with no iterator" {
	const r = fused(builtF("param", RANGE, "function f(r: Range): int32 { let s: int32 = 0; for (const x of r.items()) s += x; return s; }", "f(new Range(0, 10))"));
	assert r == "", r;
}

test "a for-of over a new object reads the implicit toItems in one loop with no iterator" {
	const r = fused(builtF("newtoitems", RANGE, "function f(n: int32): int32 { let s: int32 = 0; for (const x of new Range(0, n)) s += x; return s; }", "f(10)"));
	assert r == "", r;
}

test "a for-of over a class value reads its toItems in one loop with no iterator" {
	const r = fused(builtF("implicit", RANGE, "function f(r: Range): int32 { let s: int32 = 0; for (const x of r) s += x; return s; }", "f(new Range(0, 10))"));
	assert r == "", r;
}

test "a for-of over a map and a filter of a method source is one loop with no iterator" {
	const r = fused(builtF("chain", RANGE, "function f(r: Range): int32 { let s: int32 = 0; for (const x of r.items().map((v: int32): int32 => v * 2).filter((v: int32): boolean => v % 3 != 0)) s += x; return s; }", "f(new Range(0, 10))"));
	assert r == "", r;
}

test "a reduce over a map and a filter of a method source is one loop with no iterator" {
	const r = fused(builtF("reduce", RANGE, "function f(r: Range): int32 { return r.items().map((v: int32): int32 => v * 2).filter((v: int32): boolean => v % 3 != 0).reduce((a: int32, b: int32): int32 => a + b, 0); }", "f(new Range(0, 10))"));
	assert r == "", r;
}

test "a method of a subclass that overrides nothing is still one loop with no iterator" {
	const r = fused(builtF("idle", RANGE + IDLE, "function f(r: Idle): int32 { let s: int32 = 0; for (const x of r.items()) s += x; return s; }", "f(new Idle(0, 10))"));
	assert r == "", r;
}

test "a method a subclass overrides stays a call through its dispatcher" {
	const f = builtF("override", RANGE + TWICE, "function f(r: Range): int32 { let s: int32 = 0; for (const x of r.items()) s += x; return s; }", "f(new Twice(0, 10))");
	assert f.includes("msDisp_Range_items__"), f;
	assert f.includes("_next") || f.includes("next.fn"), f;
}

test "a method whose body calls super stays a call" {
	const f = builtF("super", RANGE + SUPERING, "function f(r: Calls): int32 { let s: int32 = 0; for (const x of r.items()) s += x; return s; }", "f(new Calls(0, 10))");
	assert f.includes("_next") || f.includes("next.fn"), f;
}
