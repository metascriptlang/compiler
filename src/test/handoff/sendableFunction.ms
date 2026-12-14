import { hasError, strictErrorCount } from "./helpers";

const HANDLER = `
type Handler = (n: int32) => int32;
function twice(n: int32): int32 { return n * 2; }
function run(h: Sendable<Handler>, n: int32): int32 { return h(n); }
`;

test "sendableFunction: a function declaration and a closure over constants convert to Sendable<F>" {
	const accepted = [
		{ name: "a module function as an argument", source: HANDLER + "const r = run(twice, 1);" },
		{ name: "a module function stored", source: HANDLER + "const h: Sendable<Handler> = twice;" },
		{
			name: "a closure over a const",
			source: HANDLER + "const base: int32 = 10;\nconst r = run((n: int32): int32 => n + base, 2);",
		},
		{
			name: "a nested declaration over a const",
			source: HANDLER + "function f(): int32 {\n\tconst k: int32 = 3;\n" +
				"\tfunction add(n: int32): int32 { return n + k; }\n\treturn run(add, 1);\n}",
		},
	];
	for (const row of accepted) {
		assert strictErrorCount(row.source) == 0, row.name;
	}
}

test "sendableFunction: a spawn thunk that calls an undeclared function value is refused, naming Sendable" {
	const FACTORY = "function adder(n: int32): (x: int32) => int32 { const base: int32[] = [n]; return (x: int32): int32 => x + base[0]; }\n";
	const moved = FACTORY + "async function go(): Promise<int32> { const add = adder(5); return await spawn(() => add(1), { move: [add] }); }";
	assert hasError(moved, "calls a function value at 2:"), "the call is named";
	assert hasError(moved, "declare the function value Sendable<...> to call it there"), "the refusal names what the author writes";
	const declared = "function adder(n: int32): Sendable<(x: int32) => int32> { return (x: int32): int32 => x + n; }\n" +
		"async function go(): Promise<int32> { const add = adder(5); return await spawn(() => add(1)); }";
	assert strictErrorCount(declared) == 0, "a function value declared Sendable is called in the thunk";
}

test "sendableFunction: a closure capturing mutable state is refused, naming the capture" {
	const mutableLocal = HANDLER + "function f(): int32 {\n\tlet counter: int32 = 0;\n" +
		"\treturn run((n: int32): int32 => { counter = counter + n; return counter; }, 1);\n}";
	assert hasError(mutableLocal, "mutable variable 'counter' cannot be captured by a Sendable function");
	const nestedDeclaration = HANDLER + "function f(): int32 {\n\tlet total: int32 = 0;\n" +
		"\tfunction add(n: int32): int32 { total = total + n; return total; }\n\treturn run(add, 1);\n}";
	assert hasError(nestedDeclaration, "mutable variable 'total' cannot be captured by a Sendable function");
	const shadowedAtCall = HANDLER + "function f(): int32 {\n\tlet total: int32 = 0;\n" +
		"\tconst add = (n: int32): int32 => { total = total + n; return total; };\n" +
		"\tif (true) {\n\t\tconst total: int32 = 5;\n\t\treturn run(add, total);\n\t}\n\treturn 0;\n}";
	assert hasError(shadowedAtCall, "mutable variable 'total' cannot be captured by a Sendable function");
	const classInstance = HANDLER + "class Counter { n: int32 = 0; }\nconst c = new Counter();\n" +
		"const r = run((n: int32): int32 => { c.n = c.n + n; return c.n; }, 1);";
	assert hasError(classInstance, "cannot write through Readonly<Counter>");
}

test "sendableFunction: a plain function value does not convert, by argument, assignment or field" {
	const refused = [
		{ name: "an argument", source: HANDLER + "function f(h: Handler): int32 { return run(h, 1); }" },
		{ name: "a declaration", source: HANDLER + "function f(h: Handler): void { const s: Sendable<Handler> = h; }" },
		{
			name: "a field store",
			source: HANDLER + "interface Server { handler: Sendable<Handler>; }\n" +
				"function f(s: Server, h: Handler): void { s.handler = h; }",
		},
	];
	for (const row of refused) {
		assert hasError(row.source, "'h' is a plain function value"), row.name;
	}
}

test "sendableFunction: Sendable<F> takes only a function type and widens to F" {
	assert hasError("const n: Sendable<number> = 1;", "Sendable<F> takes a function type, got 'number'");
	const widened = HANDLER + "const kept: Sendable<Handler> = twice;\nconst plain: Handler = kept;\nconst r = plain(3);";
	assert strictErrorCount(widened) == 0;
}

test "sendableFunction: a Sendable<F> crosses spawn and actor calls where a plain F stops at the actor" {
	const spawned = HANDLER + "async function f(): Promise<int32> {\n" +
		"\tconst h: Sendable<Handler> = twice;\n\tconst n: int32 = 2;\n\treturn await spawn(() => h(n));\n}";
	assert strictErrorCount(spawned) == 0;
	const ACTOR = HANDLER + "actor Worker {\n" +
		"\tapply(h: Sendable<Handler>, n: int32): int32 { return h(n); }\n" +
		"\tapplyPlain(h: Handler, n: int32): int32 { return h(n); }\n}\n";
	const sendableArg = ACTOR + "async function f(w: Worker): Promise<int32> { return await w.apply(twice, 4); }";
	assert strictErrorCount(sendableArg) == 0;
	const plainArg = ACTOR + "async function f(w: Worker): Promise<int32> {\n" +
		"\tconst h: Handler = twice;\n\treturn await w.applyPlain(h, 4);\n}";
	assert hasError(plainArg, "take a Sendable<F> instead");
}

test "sendableFunction: code that may run on another thread is refused when it reaches mutable module state" {
	const bump = "let hits: int32 = 0;\nfunction bump(): int32 { hits = hits + 1; return hits; }\n";
	const spawned = bump + "async function f(): Promise<int32> { return await spawn(() => bump()); }";
	assert hasError(spawned, "spawn runs this thunk on another thread, but it calls 'bump'") && strictErrorCount(spawned) > 0;
	const sendable = HANDLER + bump + "const r = run((n: int32): int32 => n + bump(), 1);";
	assert hasError(sendable, "a Sendable function may run on another thread, but it calls 'bump'") && strictErrorCount(sendable) > 0;
	const sendableDecl = HANDLER + bump + "function addHits(n: int32): int32 { return n + bump(); }\nconst r = run(addHits, 1);";
	assert hasError(sendableDecl, "a Sendable function may run on another thread, but it calls 'bump'") && strictErrorCount(sendableDecl) > 0;
}

test "sendableFunction: a const scalar or a Locked<T> module binding reaches another thread without an error" {
	const shared = "const LIMIT: int32 = 3;\nconst cell: Locked<int32> = new Locked<int32>(0);\n" +
		"function peek(c: Locked<int32>): int32 { return LIMIT; }\n";
	const spawned = shared + "async function f(): Promise<int32> { return await spawn(() => peek(cell) + LIMIT); }";
	assert strictErrorCount(spawned) == strictErrorCount(shared), "spawn over a const scalar and a Locked<T>";
	const reads = "async function f(): Promise<void> { const p = await spawn(() => at); console.log(p[]); }";
	const pointed = "const name = \"global\";\nconst at = name as Ptr<string>;\n";
	assert strictErrorCount(pointed + reads) == strictErrorCount(pointed), "spawn over a const pointer to a const string";
	const mutablePointed = "let name = \"global\";\nconst at = name as Ptr<string>;\n" + reads;
	assert hasError(mutablePointed, "uses module-level 'at'") && strictErrorCount(mutablePointed) > 0, "a const pointer to a mutable string";
}

test "sendableFunction: a callback a routine calls is judged where it is passed" {
	const HELPERS = "import { lockedUpdate } from \"std/core/promise\";\nlet hits: int32 = 0;\n" +
		"const cell: Locked<int32> = new Locked<int32>(0);\n" +
		"function apply(f: (v: int32) => int32, v: int32): int32 { return f(v); }\n" +
		"function forward(g: (v: int32) => int32, v: int32): int32 { return apply(g, v) + 1; }\n";
	const quiet = [
		{ name: "a pure callback to lockedUpdate", body: "lockedUpdate(cell, (v: int32): int32 => v + 1); return 0;" },
		{ name: "a pure callback to a helper", body: "return apply((v: int32): int32 => v * 2, 1);" },
		{ name: "a pure callback forwarded twice", body: "return forward((v: int32): int32 => v * 2, 1);" },
		{ name: "a pure const-bound closure called", body: "const inner = (v: int32): int32 => v * 2; return inner(1);" },
		{ name: "a const-bound closure calling itself", body: "const down = (v: int32): int32 => v > 0 ? down(v - 1) : 0; return down(3);" },
	];
	for (const row of quiet) {
		const source = HELPERS + "async function f(): Promise<int32> { return await spawn(() => { " + row.body + " }); }";
		assert strictErrorCount(source) == strictErrorCount(HELPERS), row.name;
	}
	const writes = "(v: int32): int32 => { hits = hits + 1; return v; }";
	const warned = [
		{ name: "a writing callback to lockedUpdate", body: "lockedUpdate(cell, " + writes + "); return 0;" },
		{ name: "a writing callback to a helper", body: "return apply(" + writes + ", 1);" },
		{ name: "a writing callback forwarded twice", body: "return forward(" + writes + ", 1);" },
		{ name: "a writing const-bound closure called", body: "const inner = " + writes + "; return inner(1);" },
	];
	for (const row of warned) {
		const source = HELPERS + "async function f(): Promise<int32> { return await spawn(() => { " + row.body + " }); }";
		assert hasError(source, "uses module-level 'hits'") && strictErrorCount(source) > 0, row.name;
	}
	const escaped = HELPERS + "function later(f: (v: int32) => int32): () => int32 { return (): int32 => f(1); }\n" +
		"async function g(): Promise<int32> { return await spawn(() => later((v: int32): int32 => v)()); }";
	assert hasError(escaped, "calls a function value") && strictErrorCount(escaped) > 0, "a callback called from a closure it escapes into";
	const opaque = HELPERS + "function pick(): (v: int32) => int32 { return (v: int32): int32 => v; }\n" +
		"async function g(): Promise<int32> { const h = pick(); return await spawn(() => apply(h, 1)); }";
	assert hasError(opaque, "passes a function value") && strictErrorCount(opaque) > 0, "a function value whose body is not visible";
}

test "sendableFunction: a message to an actor charges the caller only its operands, not the receiver's body" {
	const ACTORS = HANDLER + "interface Box { f: (n: int32) => int32; }\n" +
		"let hits: int32 = 0;\n" +
		"actor Worker {\n" +
		"\trun(n: int32): int32 {\n\t\tconst box: Box = { f: (k: int32): int32 => k * 2 };\n\t\treturn box.f(n);\n\t}\n" +
		"\tpost(n: int32): void {\n\t\tconst box: Box = { f: (k: int32): int32 => k * 2 };\n\t\tbox.f(n);\n\t}\n" +
		"\tnested(n: int32): int32 {\n\t\tconst box: Box = { f: (k: int32): int32 => k * 2 };\n\t\treturn await spawn(() => n) + box.f(n);\n\t}\n" +
		"\ttake(f: Sendable<Handler>): int32 { return f(1); }\n" +
		"\ttakePlain(f: Handler): int32 { return f(1); }\n" +
		"}\n" +
		"type Job = Sendable<(n: int32) => Promise<int32>>;\n" +
		"async function runJob(j: Job): Promise<int32> { return await j(3); }\n";
	const accepted = [
		{ name: "a Sendable function calls a method that calls a function value", body: "const job = async (n: int32): Promise<int32> => await new Worker().run(n);\nconst r = runJob(job);" },
		{ name: "a Sendable function sends to a void method", body: "const job = async (n: int32): Promise<int32> => { new Worker().post(n); return n; };\nconst r = runJob(job);" },
		{ name: "a method that spawns and awaits", body: "const job = async (n: int32): Promise<int32> => await new Worker().nested(n);\nconst r = runJob(job);" },
		{ name: "a spawn thunk messages the actor", body: "async function f(w: Worker): Promise<int32> { return await spawn(() => await w.run(1)); }" },
		{ name: "a Sendable operand", body: "const job = async (n: int32): Promise<int32> => await new Worker().take(twice);\nconst r = runJob(job);" },
	];
	for (const row of accepted) {
		assert strictErrorCount(ACTORS + row.body) == 0, row.name;
	}
	const plainOperand = ACTORS + "const plain: Handler = twice;\nconst job = async (n: int32): Promise<int32> => await new Worker().takePlain(plain);\nconst r = runJob(job);";
	assert hasError(plainOperand, "take a Sendable<F> instead"), "a plain function operand";
	const stateOperand = ACTORS + "function bump(n: int32): int32 { hits = hits + n; return hits; }\n" +
		"const job = async (n: int32): Promise<int32> => await new Worker().run(bump(n));\nconst r = runJob(job);";
	assert hasError(stateOperand, "a Sendable function may run on another thread, but it calls 'bump'"), "an operand that reaches module state";
	const ownCall = ACTORS + "const cb: Handler = twice;\nconst job = async (n: int32): Promise<int32> => cb(n);\nconst r = runJob(job);";
	assert strictErrorCount(ownCall) > 0, "the Sendable function itself calls a function value";
}

const KEEPER = `
type Probe = Sendable<() => int32>;
actor Keeper {
	total: int32 = 0;
	take(f: Probe): int32 { this.total += f(); return this.total; }
	read(): int32 { return this.total; }
}
function takeSink(sink p: Probe): int32 { return p(); }
`;

test "sendableFunction: a closure converts to a sink Sendable parameter through the same capture check" {
	const mutable = KEEPER + "function f(): int32 {\n\tlet n: int32 = 1;\n\tconst r = takeSink((): int32 => n);\n\tn = 2;\n\treturn r;\n}";
	assert hasError(mutable, "mutable variable 'n' cannot be captured by a Sendable function");
	const copy = KEEPER + "function f(): int32 {\n\tconst n: int32 = 1;\n\treturn takeSink((): int32 => n);\n}";
	assert strictErrorCount(copy) == 0;
}

test "sendableFunction: a Sendable closure binding crosses to an actor once, as its last use" {
	const twice = KEEPER + "async function f(k: Keeper): Promise<int32> {\n\tconst base: int32 = 5;\n" +
		"\tconst f: Probe = () => base;\n\tconst a = await k.take(f);\n\tconst b = await k.take(f);\n\treturn a + b;\n}";
	assert hasError(twice, "'f' was moved into a spawn thunk or an actor call and cannot be used afterwards");
	const once = KEEPER + "async function f(k: Keeper): Promise<int32> {\n\tconst base: int32 = 5;\n" +
		"\tconst f: Probe = () => base;\n\treturn await k.take(f);\n}";
	assert strictErrorCount(once) == 0;
	const literals = KEEPER + "async function f(k: Keeper): Promise<int32> {\n\tconst base: int32 = 5;\n" +
		"\tconst a = await k.take(() => base);\n\tconst b = await k.take(() => base);\n\treturn a + b;\n}";
	assert strictErrorCount(literals) == 0;
}

const HOSTED = `
type F = () => int32;
struct Host { get: (k: int32) => int32; }
class HostC { get: (k: int32) => int32 = (k: int32): int32 => k; }
struct Outer { host: Host; }
function apply(f: (k: int32) => int32): int32 { return f(1); }
`;

test "sendableFunction: a function reached through a field of a parameter is judged where its caller builds it" {
	const accepted = [
		{ name: "a struct field", body: "const s: Sendable<(h: Host, k: int32) => int32> = (h: Host, k: int32): int32 => h.get(k) + 1;" },
		{ name: "a class field", body: "const s: Sendable<(h: HostC, k: int32) => int32> = (h: HostC, k: int32): int32 => h.get(k) + 1;" },
		{ name: "a nested field", body: "const s: Sendable<(o: Outer) => int32> = (o: Outer): int32 => o.host.get(1);" },
		{ name: "a field forwarded to a callback parameter", body: "const s: Sendable<(h: Host) => int32> = (h: Host): int32 => apply(h.get);" },
		{ name: "a named function", body: "function lookup(h: Host, k: int32): int32 { return h.get(k) + 1; }\nconst s: Sendable<(h: Host, k: int32) => int32> = lookup;" },
		{ name: "a direct function parameter", body: "const s: Sendable<(f: F) => int32> = (f: F): int32 => f() + 1;" },
		{ name: "a field called from a plain closure the parameter escapes into, which stays on the caller's thread", body: "const s: Sendable<(h: Host) => () => int32> = (h: Host): () => int32 => (): int32 => h.get(1);" },
	];
	for (const row of accepted) {
		assert strictErrorCount(HOSTED + row.body) == 0, row.name;
	}
	const refused = [
		{ name: "a field called inside a spawn", body: "const s: Sendable<(h: Host) => Promise<int32>> = async (h: Host): Promise<int32> => await spawn(() => h.get(1));" },
		{ name: "a field of a captured value", body: "function mk(h: Host): Sendable<() => int32> { return (): int32 => h.get(1); }" },
	];
	for (const row of refused) {
		assert hasError(HOSTED + row.body, "calls a function value"), row.name;
	}
	const stored = HOSTED + "let kept: Host | null = null;\nconst s: Sendable<(h: Host) => int32> = (h: Host): int32 => { kept = h; return 0; };";
	assert hasError(stored, "uses module-level 'kept'"), "a parameter stored into module state";
	const built = HOSTED + "let hits: int32 = 0;\nfunction lookup(h: Host): int32 { return h.get(1); }\n" +
		"async function f(): Promise<int32> { return await spawn(() => lookup({ get: (k: int32): int32 => { hits = hits + k; return hits; } })); }";
	assert hasError(built, "uses module-level 'hits'"), "a field function built by the caller reaches module state";
}

const NARROWED = `
type G = () => int32;
let hits: int32 = 0;
class Slot { cb: G | null = null; }
function apply(f: G): int32 { return f(); }
function viaParam(cb: G | null): int32 { return cb != null ? apply(cb!) : 0; }
function viaField(s: Slot): int32 { return s.cb != null ? apply(s.cb!) : 0; }
function callField(s: Slot): int32 { return s.cb != null ? s.cb!() : 0; }
function viaCast(cb: G | null): int32 { return apply(cb as G); }
`;

test "sendableFunction: a non-null assertion or a function cast keeps a parameter's function value judged where its caller builds it" {
	const pure = "(): int32 => 1";
	const writes = "(): int32 => { hits = hits + 1; return hits; }";
	const shapes = [
		{ name: "a nullable parameter asserted non-null and passed", body: (f: string): string => "viaParam(" + f + ")" },
		{ name: "a nullable field asserted non-null and passed", body: (f: string): string => "{ const s = new Slot(); s.cb = " + f + "; return viaField(s); }" },
		{ name: "a nullable field asserted non-null and called", body: (f: string): string => "{ const s = new Slot(); s.cb = " + f + "; return callField(s); }" },
		{ name: "a nullable parameter cast to its function type and passed", body: (f: string): string => "viaCast(" + f + ")" },
	];
	for (const row of shapes) {
		const accepted = NARROWED + "async function t(): Promise<int32> { return await spawn((): int32 => " + row.body(pure) + "); }";
		assert strictErrorCount(accepted) == 0, row.name;
		const charged = NARROWED + "async function t(): Promise<int32> { return await spawn((): int32 => " + row.body(writes) + "); }";
		assert hasError(charged, "uses module-level 'hits'"), row.name + ", whose caller's closure writes module state";
	}
}

const GENERIC_SENDABLE = `
struct Rows<T> { name: string; keyOf: Sendable<(row: T) => int32>; }
function rows<T>(name: string, keyOf: Sendable<(row: T) => int32>): Rows<T> { return { name: name, keyOf: keyOf }; }
function count<T>(keyOf: Sendable<(row: T) => int32>, row: T): int32 { return keyOf(row); }
`;

test "sendableFunction: a closure meets a Sendable formal spelled with a type parameter through the same capture check" {
	const capturing = [
		GENERIC_SENDABLE + "function f(): int32 {\n\tlet counter: int32 = 0;\n\tconst r = rows<int32>(\"r\", (n: int32): int32 => { counter = counter + n; return counter; });\n\treturn r.keyOf(1);\n}",
		GENERIC_SENDABLE + "function f(): int32 {\n\tlet counter: int32 = 0;\n\treturn count((n: int32): int32 => { counter = counter + n; return counter; }, 1);\n}",
	];
	for (const source of capturing) {
		assert hasError(source, "mutable variable 'counter' cannot be captured by a Sendable function"), source;
	}
	const clean = GENERIC_SENDABLE + "const base: int32 = 2;\nconst r = rows<int32>(\"r\", (n: int32): int32 => n + base);\nconst k = count((n: int32): int32 => n * base, 3);";
	assert strictErrorCount(clean) == 0;
}
