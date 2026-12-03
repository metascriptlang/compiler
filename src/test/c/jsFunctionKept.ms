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

const SWEEP = "type F = (n: int32) => void;\nconst plain: F = (n: int32): void => { total += n; };\nconst k: Tick = JsFunction.from(plain);\n";

test "a user-written extension on JsFunction cannot cast either way, and from still works" {
	assert holds(errorFor(SWEEP + "function leak(this typeof JsFunction, h: Tick): F { return h as F; }\nconst a = JsFunction.leak(k);\n"), "cannot cast JsFunction<function> to function: a JsFunction is made only by JsFunction.from");
	assert holds(errorFor(SWEEP + "function leak(this typeof JsFunction, h: F): Tick { return h as Tick; }\nconst a = JsFunction.leak(plain);\n"), "cannot cast function to JsFunction<function>: a JsFunction is made only by JsFunction.from");
	assert accepted(SWEEP + "const a = JsFunction.from(plain);\nconst b: Tick = JsFunction.from(onTick);\n") == "";
	assert misses == 0;
}

test "a JsFunction never meets a plain function inside Vec, Map, a generic class, a default or a field initializer" {
	assert holds(errorFor(SWEEP + "const v: Vec<Tick> = [k];\nconst w: Vec<F> = v;\n"), "Type 'Vec<JsFunction<function>>' is not assignable to type 'Vec<function>'");
	assert holds(errorFor(SWEEP + "const v: Vec<F> = [plain];\nconst w: Vec<Tick> = v;\n"), "Type 'Vec<function>' is not assignable to type 'Vec<JsFunction<function>>'");
	assert holds(errorFor(SWEEP + "const v: Vec<Tick> = [plain];\n"), KEEP);
	assert holds(errorFor(SWEEP + "let v: Vec<Tick> = [k];\nv.push(plain);\n"), "Argument type mismatch in 'push'");
	assert holds(errorFor(SWEEP + "const m = new Map<string, Tick>();\nm.set(\"a\", plain);\n"), "Argument type mismatch in 'set'");
	assert holds(errorFor(SWEEP + "class Box<T> { v: T; constructor(v: T) { this.v = v; } }\nconst a = new Box<Tick>(k);\nconst b: Box<F> = a;\n"), "Type 'Box<JsFunction<function>>' is not assignable to type 'Box<function>'");
	assert holds(errorFor(SWEEP + "class Box<T> { v: T; constructor(v: T) { this.v = v; } }\nconst a = new Box<Tick>(k);\na.v = plain;\n"), KEEP);
	assert holds(errorFor(SWEEP + "function d(f: Tick = plain): void {}\n"), KEEP);
	assert holds(errorFor(SWEEP + "class H { f: Tick = plain; }\nconst h = new H();\n"), KEEP);
	assert holds(errorFor(SWEEP + "const t: [Tick, int32] = [k, 1];\nconst [a, b] = t;\nconst g: F = a;\n"), "is not assignable to a function: a JsFunction is handed");
	assert holds(errorFor(SWEEP + "function r(...xs: Tick[]): void {}\nr(k, k);\nr(plain);\n"), "'r' parameter 'xs' is " + KEEP);
	assert misses == 0;
}

test "the flag survives a generic round trip, an overload and a nullable, and a Readonly wrap keeps it" {
	assert accepted(SWEEP + "function id<T>(x: T): T { return x; }\nconst g: Tick = id(k);\n") == "";
	assert holds(errorFor(SWEEP + "function id<T>(x: T): T { return x; }\nconst g: F = id(k);\n"), "is not assignable to a function: a JsFunction is handed");
	assert accepted(SWEEP + "function pick(f: F): int32 { return 1; }\nfunction pick(f: Tick): string { return \"k\"; }\nconst a: int32 = pick(plain);\nconst b: string = pick(k);\n") == "";
	assert holds(errorFor(SWEEP + "const r: Readonly<Tick> = k;\nconst g: F = r;\n"), "a JsFunction is handed");
	assert accepted(SWEEP + "let u: Tick | F = k;\nu = plain;\n") == "";
	assert misses == 0;
}

test "JsFunction of a C function pointer is refused at the annotation" {
	assert holds(errorFor("type X = JsFunction<CFunction<(n: int32) => void>>;\n"), "JsFunction<F> takes a closure type, got 'function': a C function pointer holds no environment for JS to keep");
	assert misses == 0;
}

test "from infers F from an untyped lambda under an annotated variable, a field and a parameter" {
	assert accepted("const h: Tick = JsFunction.from((n) => { total += n; });\n") == "";
	assert accepted("class H { f: Tick = JsFunction.from((n) => { total += n; }); }\nconst h = new H();\n") == "";
	assert accepted("function take(f: Tick): void {}\ntake(JsFunction.from((n) => { total += n; }));\n") == "";
	assert accepted("function make<G>(g: JsFunction<G>): JsFunction<G> { return g; }\nconst a = make(JsFunction.from(onTick));\n") == "";
	assert misses == 0;
}

test "the C of a JsFunction program names no JsFunction" {
	const c = compileToCWithStd("import { JsFunction } from \"std/ffi\";\nlet total: int32 = 0;\nfunction onTick(n: int32): void { total += n; }\n"
		+ "const h = JsFunction.from(onTick);\nconsole.log(h == null, total);\n");
	assert c.ok, c.ok ? "" : c.error;
	assert !c.value.contains("JsFunction"), c.value;
}

const FN = "((n: int32) => void)";
const KFN = "JsFunction<(n: int32) => void>";

test "a plain and a JsFunction nullable of one signature stay apart, whichever is created first" {
	const NK = KFN + " | null";
	const NP = FN + " | null";
	assert holds(errorFor("function f(p: " + NP + ", k: " + NK + "): void { k = p; }\n"), "Type 'function | null' is not assignable to " + KEEP);
	assert holds(errorFor("function f(p: " + NP + ", k: " + NK + "): void { p = k; }\n"), "Type 'JsFunction<function> | null' is not assignable to a function: " + HANDED);
	assert holds(errorFor("function f(k: " + NK + ", p: " + NP + "): void { k = p; }\n"), "Type 'function | null' is not assignable to " + KEEP);
	assert holds(errorFor("function f(k: " + NK + ", p: " + NP + "): void { p = k; }\n"), "Type 'JsFunction<function> | null' is not assignable to a function: " + HANDED);
	assert holds(errorFor("function f(p: " + NP + ", k: " + NK + "): void { let q: " + NP + " = k; }\n"), "a JsFunction is handed to a JS function");
	assert holds(errorFor("function f(k: " + NK + ", p: " + NP + "): void { let r: " + NK + " = p; }\n"), KEEP);
	assert holds(errorFor("extern function ex(f: " + NK + "): void;\nextern function exp(f: " + NP + "): void;\nlet p: " + NP + " = null;\nlet k: " + NK + " = null;\nex(p);\n"), "'ex' parameter 'f' is " + KEEP);
	assert holds(errorFor("extern function ex(f: " + NK + "): void;\nextern function exp(f: " + NP + "): void;\nlet k: " + NK + " = null;\nlet p: " + NP + " = null;\nexp(k);\n"), "'exp' parameter 'f' is a function: " + HANDED);
	assert misses == 0;
}

test "a nullable that holds a JsFunction deeper keeps it too, in both creation orders" {
	const shapes: string[] = ["(" + "T" + " | string) | null", "Vec<T> | null", "Box<T> | null", "[T, int32] | null", "Promise<T> | null"];
	for (const s of shapes) {
		const pf = s.split("T").join(FN);
		const pk = s.split("T").join(KFN);
		const pre = "class Box<T> { v: T | null = null; }\n";
		assert errorFor(pre + "function f(p: " + pf + ", k: " + pk + "): void { k = p; }\n") != "ACCEPTED";
		assert errorFor(pre + "function f(k: " + pk + ", p: " + pf + "): void { k = p; }\n") != "ACCEPTED";
		assert errorFor(pre + "function f(p: " + pf + ", k: " + pk + "): void { p = k; }\n") != "ACCEPTED";
		assert errorFor(pre + "function f(k: " + pk + ", p: " + pf + "): void { p = k; }\n") != "ACCEPTED";
	}
	assert holds(errorFor("function f(p: " + FN + "[], k: " + KFN + "[]): void { k = p; }\n"), "Type '" + FN + "[]' is not assignable to type 'JsFunction<function>[]'");
	assert misses == 0;
}

test "a program with both nullables emits one struct for them" {
	const c = compileToCWithStd(HEAD + "let p: " + FN + " | null = onTick;\nlet k: " + KFN + " | null = JsFunction.from(onTick);\nconsole.log(p == null, k == null);\n");
	assert c.ok, c.ok ? "" : c.error;
	let defs = 0;
	for (const line of c.value.split("\n")) {
		if (line.startsWith("struct Maybe_fn_")) defs += 1;
	}
	assert defs == 1, "struct definitions: " + defs.toString();
}

test "a Sendable closure wrapped in JsFunction keeps both flags, and a union of the two kinds cannot be used" {
	assert accepted("function mk(f: Sendable<(n: int32) => void>): JsFunction<Sendable<(n: int32) => void>> { return JsFunction.from(f); }\n") == "";
	assert holds(errorFor("const s: JsFunction<Sendable<(n: int32) => void>> = JsFunction.from(closure);\n"), "does not convert to Sendable<F>");
	assert holds(errorFor("function u(x: Tick | " + FN + "): Tick { return x; }\n"), "Type 'function | JsFunction<function>' is not assignable to type 'JsFunction<function>'");
	assert holds(errorFor("function u(x: Tick | " + FN + "): void { x(1); }\n"), "has no call signatures");
	assert holds(errorFor("function u(x: Tick | " + FN + "): boolean { return x === closure; }\n"), "a JsFunction is compared only against null");
	assert misses == 0;
}
