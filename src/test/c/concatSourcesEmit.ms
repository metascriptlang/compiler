// E2E C: a for-of over Iterator.concat of any number of expandable sources is their loops one after another, with
// no Iterator object and no indirect call; runtime results: corpus iteratorConcatSources.

import { builtModuleC } from "../helpers";

function builtC(name: string, body: string, params: string = "a: int32[], b: int32[]", args: string = "[1, 2, 3], [4, 5]"): string {
	const source = `function* up(n: int32): Iterator<int32> {\n\tfor (let i: int32 = 0; i < n; i++) yield i;\n}\nfunction f(${params}): int32 {\n\tlet s: int32 = 0;\n\t${body}\n\treturn s;\n}\nconsole.log(f(${args}));\n`;
	return builtModuleC("concatSourcesEmit", name, source, ["--danger"]);
}

function mainOf(c: string): string {
	for (const line of c.split("\n")) {
		if (line.includes(" f__") && line.endsWith(") {")) return c.slice(c.indexOf(line + "\n"));
	}
	const at = c.indexOf("__Init000(void) {");
	return at < 0 ? "error: no definition of f or of the module init" : c.slice(at);
}

test "concat sources: two array iterators are two loops with no iterator" {
	const c = builtC("two", "for (const x of Iterator.concat(a.values(), b.values())) s += x;");
	assert !c.startsWith("error:"), c.slice(0, 400);
	const f = mainOf(c);
	assert !f.startsWith("error:"), f.slice(0, 200);
	assert !f.includes("Iterator__"), "an iterator was still built";
	assert !f.includes(".fn)"), "a closure was still called";
	assert f.split("while (1)").length == 3, "expected two loops";
}

test "concat sources: three sources, a generator and a break are three loops with no iterator" {
	const c = builtC("three", "for (const x of Iterator.concat(a.values(), up(2), b.values())) { if (x == 4) break; s += x; }");
	assert !c.startsWith("error:"), c.slice(0, 400);
	const f = mainOf(c);
	assert !f.startsWith("error:"), f.slice(0, 200);
	assert !f.includes("Iterator__"), "an iterator was still built";
	assert !f.includes(".fn)"), "a closure was still called";
	assert f.split("while (1)").length == 4, "expected three loops";
}

test "concat sources: a source that is only an iterator value keeps the iterator call" {
	const c = builtC("opaque", "for (const x of Iterator.concat(a.values(), other)) s += x;", "a: int32[], other: Iterator<int32>", "[1, 2, 3], { next: () => ({ value: 6, done: true }), return: null }");
	assert !c.startsWith("error:"), c.slice(0, 400);
	assert mainOf(c).includes(".fn)"), "the opaque source was not stepped through its iterator";
}

test "concat sources: five sources are five loops with no iterator" {
	const c = builtC("five", "for (const x of Iterator.concat(a.values(), b.values(), up(2), a.values(), b.values())) s += x;");
	assert !c.startsWith("error:"), c.slice(0, 400);
	const f = mainOf(c);
	assert !f.startsWith("error:"), f.slice(0, 200);
	assert !f.includes("Iterator__"), "an iterator was still built";
	assert !f.includes(".fn)"), "a closure was still called";
	assert f.split("while (1)").length == 6, "expected five loops";
}
