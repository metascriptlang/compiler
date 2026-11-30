// E2E C: a for-of over Iterator.zip of array iterators is one loop on one counter, with no zip generator and no
// pair array per step, whatever the sources' counter types, a pure mapped source or the options' mode; runtime results
// across grow, shrink, jumps and effects: corpus iteratorZipLockstep.

import { builtModuleC } from "../helpers";

function builtC(name: string, body: string, prelude: string = ""): string {
	const source = `${prelude}function f(a: int32[], b: int32[]): int32 {\n\tlet s: int32 = 0;\n\t${body}\n\treturn s;\n}\nconsole.log(f([1, 2, 3], [4, 5, 6, 7]));\n`;
	return builtModuleC("zipLockstepEmit", name, source, ["--danger"]);
}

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

test "zip lockstep: a destructured pair reads both arrays in one loop" {
	const c = builtC("destructured", "for (const [x, y] of Iterator.zip([a.values(), b.values()])) s += x * y;");
	assert !c.startsWith("error:"), c.slice(0, 400);
	const f = routineOf(c, "f");
	assert !f.includes("Iterator__"), "an iterator was still built";
	assert f.split("while (1)").length == 2, "expected one loop";
}

test "zip lockstep: a pair read only as pair[0] and pair[1] builds no array per step" {
	const c = builtC("indexed", "for (const pair of Iterator.zip([a.values(), b.values()])) s += pair[0] * pair[1];");
	assert !c.startsWith("error:"), c.slice(0, 400);
	const f = routineOf(c, "f");
	assert !f.includes("Iterator__"), "the zip generator was still called";
	assert !f.includes("msArrayPayloadNew"), "a pair array was built per step";
}

test "zip lockstep: a pair kept past its step is built fresh each step" {
	const c = builtC("kept", "const kept: int32[][] = []; for (const pair of Iterator.zip([a.values(), b.values()])) kept.push(pair); s = kept.length as int32;");
	assert !c.startsWith("error:"), c.slice(0, 400);
	const f = routineOf(c, "f");
	assert !f.includes("Iterator__"), "the zip generator was still called";
	assert f.includes("msArrayPayloadNew"), "the kept pair was not built";
}

test "zip lockstep: a source mapped by a capturing arrow runs in place, its value read before the body" {
	const c = builtC("effect", "for (const [x, y] of Iterator.zip([a.values().map((v) => v + s), b.values()])) s += x * y;");
	assert !c.startsWith("error:"), c.slice(0, 400);
	const f = routineOf(c, "f");
	assert !f.includes("Iterator__"), "the zip generator was still called";
	assert !f.includes(".fn)"), "the arrow was called through its closure";
}

function loopFault(c: string): string {
	if (c.startsWith("error:")) return c.slice(0, 400);
	const f = routineOf(c, "f");
	if (f.includes("zipLazy")) return "the zip generator was still called";
	if (f.includes("Iterator__")) return "an iterator was still built";
	if (f.includes(".fn)")) return "a closure was still called";
	if (f.split("while (1)").length != 2) return "expected one loop";
	return "";
}

const UP_TO = "function* upTo(n: int32): Iterator<int32> { for (let i: int32 = 0; i < n; i++) yield i; }\n";

test "zip lockstep: sources with different counter types step in one loop" {
	const r402 = "int32 then int64: " + loopFault(builtC("counters", "for (const [x, y] of Iterator.zip([upTo(3), b.values()])) s += x * y;", UP_TO));
	assert r402 == "int32 then int64: ", r402;
	const r371 = "int64 then int32: " + loopFault(builtC("countersrev", "for (const [x, y] of Iterator.zip([b.values(), upTo(3)])) s += x * y;", UP_TO));
	assert r371 == "int64 then int32: ", r371;
	const r480 = "three: " + loopFault(builtC("countersthree", "for (const [x, y, z] of Iterator.zip([upTo(3), b.values(), upTo(2)])) s += x * y + z;", UP_TO));
	assert r480 == "three: ", r480;
}

test "zip lockstep: a source mapped by a pure leaf arrow steps in one loop" {
	const r578 = "mapped first: " + loopFault(builtC("mapped", "for (const [x, y] of Iterator.zip([a.values().map((v) => v * 2), b.values()])) s += x * y;"));
	assert r578 == "mapped first: ", r578;
	const r315 = "mapped second: " + loopFault(builtC("mappedsecond", "for (const [x, y] of Iterator.zip([b.values(), a.values().map((v) => v + 1)])) s += x * y;"));
	assert r315 == "mapped second: ", r315;
	const r539 = "map of a map: " + loopFault(builtC("mappedtwice", "for (const [x, y] of Iterator.zip([a.values().map((v) => v + 1).map((v) => v * v), b.values()])) s += x * y;"));
	assert r539 == "map of a map: ", r539;
}

test "zip lockstep: the options' longest and shortest modes step in one loop" {
	const r986 = "longest: " + loopFault(builtC("longest", "for (const [x, y] of Iterator.zip([a.values(), b.values()], { mode: \"longest\", padding: [0, -1] })) s += x * y;"));
	assert r986 == "longest: ", r986;
	const r694 = "longest of three: " + loopFault(builtC("longestthree", "for (const [x, y, z] of Iterator.zip([a.values(), b.values(), upTo(2)], { mode: \"longest\", padding: [0, 1, 2] })) s += x * y + z;", UP_TO));
	assert r694 == "longest of three: ", r694;
	const r836 = "shortest: " + loopFault(builtC("shortest", "for (const [x, y] of Iterator.zip([a.values(), b.values()], { mode: \"shortest\" })) s += x * y;"));
	assert r836 == "shortest: ", r836;
}

test "zip lockstep: the strict mode keeps the zip generator that raises the length error" {
	const c = builtC("strict", "for (const [x, y] of Iterator.zip([a.values(), b.values()], { mode: \"strict\" })) s += x * y;");
	assert !c.startsWith("error:"), c.slice(0, 400);
	assert routineOf(c, "f").includes("Iterator__"), "strict was stepped without its length error";
}
