// E2E C: a generator typed Generator<T, void, N> keeps what next(value) sends in a frame slot its resume routine
// fills; a for-of over a generator that yields as statements is still one loop with no IteratorResult beside it.
// Runtime results on every backend: corpus generatorNextValue.

import { builtModuleC } from "../helpers";

const SENDING = "function* total(): Generator<int32, void, int32> {\n\tlet s: int32 = 0;\n\twhile (true) {\n\t\tconst x: int32 = yield s;\n\t\ts += x;\n\t}\n}\n";
const PLAIN = "function* count(): Iterator<int32> {\n\tyield 1;\n\tyield 2;\n}\nfunction f(): int32 {\n\tlet s: int32 = 0;\n\tfor (const v of count()) s += v;\n\treturn s;\n}\n";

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

test "a sending generator's frame holds the sent value and its resume routine takes it" {
	const c = builtModuleC("generatorSentEmit", "sending", SENDING + "const g = total();\nconsole.log(g.next(5).value);\n", ["--danger"]);
	assert !c.startsWith("error:"), c.slice(0, 400);
	assert c.includes("dollarsent"), "no sent slot in the frame";
	assert c.includes("dollarnext"), "the resume routine takes no sent value";
}

test "a plain generator has no sent slot" {
	const c = builtModuleC("generatorSentEmit", "plain", PLAIN + "console.log(f());\n", ["--danger"]);
	assert !c.startsWith("error:"), c.slice(0, 400);
	assert !c.includes("dollarsent"), "a plain generator grew a sent slot";
}

test "a for-of over a statement-yield generator stays fused beside a sending generator" {
	const c = builtModuleC("generatorSentEmit", "fused", SENDING + PLAIN + "console.log(f());\nconsole.log(total().next(1).value);\n", ["--danger"]);
	assert !c.startsWith("error:"), c.slice(0, 400);
	const f = routineOf(c, "f");
	assert !f.startsWith("error:"), f;
	assert !f.includes("IteratorResult"), "the for-of built an IteratorResult";
	assert !f.includes("_next"), "the for-of calls next";
}
