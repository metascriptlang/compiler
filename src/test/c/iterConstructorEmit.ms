// E2E C: a `new` whose constructor consumes an iterator allocates the instance bare and runs the constructor's body
// where the `new` stood, so a fused chain is one loop with no iterator value, no result struct and no call through a
// closure. A class that extends another, a constructor that lets `this` out of a field access and a generic class
// keep the constructor call.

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

const GEN = "function* gen(n: int32): Iterator<int32> { for (let i: int32 = 0; i < n; i++) yield i; }\n";
const BAG = "class Bag {\n\ttotal: int32 = 0;\n\tcount: int32 = 0;\n\tconstructor(items: Iterator<int32>) { for (const x of items) { this.total += x; this.count += 1; } }\n}\n";
const SCALED = "class Scaled {\n\tsum: int32 = 0;\n\tconstructor(public name: string, scale: int32, items: Iterator<int32>) {\n\t\tfor (const x of items) this.sum += x * scale;\n\t\tif (this.sum > 100) return;\n\t\tthis.sum += 1;\n\t}\n}\n";
const BASE = "class Base {\n\tn: int32 = 0;\n\tconstructor(items: Iterator<int32>) { for (const x of items) this.n += x; }\n}\nclass Derived extends Base {\n\tconstructor(items: Iterator<int32>) { super(items); this.n += 1; }\n}\n";
const ESCAPES = "const seen: Escapes[] = [];\nclass Escapes {\n\tn: int32 = 0;\n\tconstructor(items: Iterator<int32>) { seen.push(this); for (const x of items) this.n += x; }\n}\n";

function builtF(name: string, classes: string, fn: string, call: string): string {
	const c = builtModuleC("iterConstructorEmit", name, `${GEN}${classes}${fn}\nconsole.log(${call});\n`, ["--danger"]);
	return c.startsWith("error:") ? c.slice(0, 400) : routineOf(c, "f");
}

function fused(f: string): string {
	if (f.startsWith("error:")) return f;
	for (const token of ["msClosure", "IteratorResult", "_next", "Lazy", "Iterator__", "_init("]) {
		if (f.includes(token)) return `keeps '${token}':\n${f}`;
	}
	const loops = f.split("while (1)").length - 1;
	return loops == 1 ? "" : `has ${loops} loops:\n${f}`;
}

test "a constructor consuming a map is one loop with no iterator and no constructor call" {
	const r = fused(builtF("bag", BAG, "function f(n: int32): int32 { const b = new Bag(gen(n).map((x: int32): int32 => x * 2)); return b.total + b.count; }", "f(4)"));
	assert r == "", r;
}

test "a constructor consuming a chain is fused when the new is a member's object" {
	const r = fused(builtF("member", BAG, "function f(n: int32): int32 { return new Bag(gen(n).filter((x: int32): boolean => x % 2 == 0)).total; }", "f(10)"));
	assert r == "", r;
}

test "a constructor with a parameter property, a plain argument and a return is one loop" {
	const r = fused(builtF("scaled", SCALED, "function f(n: int32): int32 { const s = new Scaled(\"sc\", 2, gen(n).map((x: int32): int32 => x + 1)); return s.sum; }", "f(3)"));
	assert r == "", r;
}

test "a class that extends another keeps the constructor call" {
	const f = builtF("derived", BASE, "function f(n: int32): int32 { return new Derived(gen(n).map((x: int32): int32 => x)).n; }", "f(4)");
	assert f.includes("_init("), f;
}

test "a constructor that passes this out keeps the constructor call" {
	const f = builtF("escapes", ESCAPES, "function f(n: int32): int32 { return new Escapes(gen(n).map((x: int32): int32 => x)).n; }", "f(4)");
	assert f.includes("_init("), f;
}
