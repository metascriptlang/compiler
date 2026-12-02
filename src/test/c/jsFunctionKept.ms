import { compileToCWithStd } from "../helpers";

const HEAD = "import { JsFunction } from \"std/ffi\";\n"
	+ "type Tick = JsFunction<(n: int32) => void>;\n"
	+ "extern function jsOn(name: string, f: JsFunction<(n: int32) => void>): void;\n"
	+ "let total: int32 = 0;\n"
	+ "function onTick(n: int32): void { total += n; }\n"
	+ "const closure = (n: int32): void => { total += n; };\n"
	+ "function use(f: (n: int32) => void): void { f(1); }\n";

function errorFor(body: string): string {
	const c = compileToCWithStd(HEAD + body);
	return c.ok ? "ACCEPTED" : c.error;
}

let misses = 0;

function holds(err: string, needle: string): boolean {
	if (!err.contains(needle)) {
		misses += 1;
		console.log("MISSING: " + needle + "\nGOT: " + err);
	}
	return true;
}

function accepted(body: string): string {
	const c = compileToCWithStd(HEAD + body);
	return c.ok ? "" : c.error;
}

const KEEP = "a JsFunction, which JS keeps beyond this call: pass JsFunction.from(…) of it and keep that owner for as long as JS may call it";
const HANDED = "a JsFunction is handed to a JS function, not called";

test "a JsFunction is written wherever a type is, and from takes every function value" {
	const err = accepted("class Holder { tick: Tick | null = null; }\nstruct Slot { f: Tick; }\n"
		+ "function make(): Tick { return JsFunction.from(onTick); }\n"
		+ "function pass(f: Tick): Tick { return f; }\n"
		+ "function viaParam(f: (n: int32) => void): Tick { return JsFunction.from(f); }\n"
		+ "const a = JsFunction.from((n: int32): void => { total += n; });\n"
		+ "const b: Tick = JsFunction.from(closure);\n"
		+ "const c: Tick[] = [a, b];\nconst d: Vec<Tick> = [make()];\nconst e = new Map<string, Tick>();\ne.set(\"x\", pass(a));\n"
		+ "let h: Tick | null = null;\nh = a;\nconst s: Slot = { f: b };\nconst k = new Holder();\nk.tick = viaParam(closure);\n"
		+ "jsOn(\"x\", a);\nif (h != null) jsOn(\"y\", h);\nconsole.log(h == null, c.length, d.length, s.f != null);\n");
	assert err == "", err;
}

test "a function value into a JsFunction slot is refused with the fix named, through every spelling of the slot" {
	const values: string[] = ["closure", "onTick", "(n: int32): void => { total += n; }"];
	for (const v of values) {
		assert holds(errorFor("jsOn(\"x\", " + v + ");\n"), "'jsOn' parameter 'f' is " + KEEP);
		assert holds(errorFor("let h: Tick = " + v + ";\n"), "is not assignable to " + KEEP);
		assert holds(errorFor("let h: Tick | null = " + v + ";\n"), "is not assignable to " + KEEP);
		assert holds(errorFor("function r(): Tick { return " + v + "; }\n"), "is not assignable to " + KEEP);
		assert holds(errorFor("struct Slot { f: Tick; }\nconst s: Slot = { f: " + v + " };\n"), KEEP);
		assert errorFor("const xs: Vec<Tick> = [" + v + "];\n") != "ACCEPTED";
	}
	assert misses == 0;
}

test "a JsFunction into a function slot is refused, and so is a call of one" {
	assert holds(errorFor("const h = JsFunction.from(closure);\nuse(h);\n"), "'use' parameter 'f' is a function: a JsFunction is handed to a JS function");
	assert holds(errorFor("const h = JsFunction.from(closure);\nlet g: (n: int32) => void = h;\n"), "is not assignable to a function: a JsFunction is handed to a JS function");
	assert holds(errorFor("const h = JsFunction.from(closure);\nh(1);\n"), HANDED + ": keep the closure in a variable of its own");
	assert holds(errorFor("let h: Tick | null = null;\nif (h != null) h(1);\n"), HANDED);
	assert misses == 0;
}

test "only from makes a JsFunction, and a cast never does" {
	assert holds(errorFor("const h = closure as Tick;\n"), "cannot cast");
	assert holds(errorFor("const h = onTick as JsFunction<(n: int32) => void>;\n"), "cannot cast");
	assert holds(errorFor("const h = JsFunction.from(closure);\nconst g = h as (n: int32) => void;\n"), "cannot cast");
	assert holds(errorFor("const g = (0 as unknown) as Tick;\n"), "cannot cast");
	assert misses == 0;
}

test "a JsFunction is compared only against null, whichever way it is spelled" {
	const SAME = "a JsFunction is compared only against null";
	const pre = "const a = JsFunction.from(closure);\nconst b = JsFunction.from(closure);\n";
	for (const op of ["==", "!=", "===", "!=="]) {
		assert holds(errorFor(pre + "const r = a " + op + " b;\n"), SAME);
		assert holds(errorFor(pre + "const r = a " + op + " closure;\n"), SAME);
		assert holds(errorFor(pre + "const r = closure " + op + " a;\n"), SAME);
		assert holds(errorFor(pre + "let h: Tick | null = a;\nif (h != null) { const r = h " + op + " b; }\n"), SAME);
	}
	assert accepted("const a = JsFunction.from(closure);\nconst r = a == null;\nlet h: Tick | null = a;\nconst q = h != null;\nif (h !== null) jsOn(\"x\", h);\n") == "";
	assert misses == 0;
}

test "JsFunction takes a function type, and two different function types do not mix" {
	assert holds(errorFor("let h: JsFunction<int32> | null = null;\n"), "JsFunction<F> takes a function type, got 'int32'");
	assert holds(errorFor("const h = JsFunction.from((s: string): void => {});\nlet g: Tick = h;\n"), "not assignable");
	assert misses == 0;
}

test "the C of a JsFunction program names no JsFunction" {
	const c = compileToCWithStd("import { JsFunction } from \"std/ffi\";\nlet total: int32 = 0;\nfunction onTick(n: int32): void { total += n; }\n"
		+ "const h = JsFunction.from(onTick);\nconsole.log(h == null, total);\n");
	assert c.ok, c.ok ? "" : c.error;
	assert !c.value.contains("JsFunction"), c.value;
}
