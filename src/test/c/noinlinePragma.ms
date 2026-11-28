import { compileToC } from "../helpers";

function emitted(source: string): string {
	const c = compileToC(source);
	return c.ok ? c.value : "error: " + c.error;
}

test "@noinline: a module function keeps the noinline attribute on its prototype and definition" {
	const c = emitted(`@noinline function wide(a: int32): int32 { return a * 3; }
		function narrow(a: int32): int32 { return a + 1; }
		console.log(wide(2) + narrow(3));`);
	assert c.split("__attribute__((noinline))").length - 1 >= 2, c.slice(0, 400);
	const at = c.indexOf("__attribute__((noinline))");
	assert at >= 0 && c.slice(at, at + 120).includes("wide"), c.slice(0, 400);
	assert !c.includes("__attribute__((noinline)) MS_LIB_PRIVATE int32_t narrow"), c.slice(0, 400);
}

test "@noinline: an exported function keeps the attribute" {
	const c = emitted(`@noinline export function shared(a: int32): int32 { return a * 5; }
		console.log(shared(2));`);
	const at = c.indexOf("__attribute__((noinline))");
	assert at >= 0 && c.slice(at, at + 120).includes("shared"), c.slice(0, 400);
}

test "@noinline: anything but a function is refused" {
	const c = emitted(`@noinline class Box { value: int32 = 1; }
		console.log(new Box().value);`);
	assert c.includes("@noinline applies to a function"), c.slice(0, 400);
}

test "@noinline: a function marked @inline too is refused" {
	const c = emitted(`@inline @noinline function both(a: int32): int32 { return a * 7; }
		console.log(both(2));`);
	assert c.includes("cannot be both @inline and @noinline"), c.slice(0, 400);
}

function definitionLine(c: string, routine: string): string {
	for (const line of c.split("\n")) {
		if (line.contains(routine) && line.endsWith(") {")) return line;
	}
	return "";
}

test "@noinline: a constructor, a static or instance method and an accessor of a class keep the attribute" {
	const c = emitted(`class Gauge {
		n: int32;
		@noinline constructor(n: int32) { this.n = n; }
		@noinline static zero(): Gauge { return new Gauge(0); }
		@noinline bump(by: int32): int32 { this.n = this.n + by; return this.n; }
		@noinline get twice(): int32 { return this.n * 2; }
		@noinline set value(v: int32) { this.n = v; }
	}
	const g = Gauge.zero();
	g.value = g.bump(3);
	console.log(g.twice);`);
	for (const routine of ["Gauge_zero__", "Gauge_bump__", "Gauge_get_twice__", "Gauge_set_value__"]) {
		assert definitionLine(c, routine).startsWith("__attribute__((noinline)) "), routine + "\n" + c.slice(0, 600);
	}
	const init = definitionLine(c, "_init(Gauge__");
	assert init.startsWith("__attribute__((noinline)) ") && init.contains("Gauge__"), c.slice(0, 600);
}

test "@noinline: each instance of a generic function or of a generic class's method keeps the attribute" {
	const c = emitted(`@noinline function same<T>(v: T): T { return v; }
	class Holder<T> {
		v: T;
		constructor(v: T) { this.v = v; }
		@noinline get(): T { return this.v; }
	}
	console.log(same<int32>(3), new Holder<string>("h").get());`);
	assert definitionLine(c, "same_").startsWith("__attribute__((noinline)) "), c.slice(0, 600);
	assert definitionLine(c, "Holder_get_").startsWith("__attribute__((noinline)) "), c.slice(0, 600);
}

test "@noinline on a class member takes the positions @inline takes" {
	const c = emitted(`actor Tally {
		n: int32 = 0;
		@noinline bump(): int32 { this.n += 1; return this.n; }
	}
	console.log(1);`);
	assert c.includes("@noinline applies to a module-level function, or a method, accessor or constructor of a class"), c.slice(0, 400);
}
