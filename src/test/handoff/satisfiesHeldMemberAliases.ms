// A `satisfies` literal whose union or nullable field holds one member is stored exactly as its type is, and
// read as that member, so no second name may write another member into it: every path that names the value
// again is a refusal, a copy, a read-only view or a store checked against the held member.
import { hasError, strictErrorCount, WRITE_BACK, NO_WRITE_THROUGH, NEVER_CONVERTS_BACK } from "./helpers";

interface Carrier { decl: string; init: string; other: string; wide: string; field: string; slot: string; held: string; heldValue: string }

const CARRIERS: Carrier[] = [
	{ decl: "type T = { v: string | number };", init: "{ v: 7 }", other: "{ v: \"s\" }", wide: "\"s\"", field: "v: string | number", slot: "string | number", held: "number", heldValue: "8" },
	{ decl: "type T = { v: string | null };", init: "{ v: \"x\" }", other: "{ v: \"y\" }", wide: "null", field: "v: string | null", slot: "string | null", held: "string", heldValue: "\"z\"" },
	{ decl: "type T = { v?: number };", init: "{ v: 80 }", other: "{ v: 81 }", wide: "undefined", field: "v?: number", slot: "number | undefined", held: "number", heldValue: "82" },
];

function program(c: Carrier, body: string): string {
	return `${c.decl}\nconst it = ${c.init} satisfies T;\n${body}`;
}

// Each helper judges one carrier; a test loops over CARRIERS and names `c.field` as the assert message.
function refusesWriteBack(c: Carrier, body: string): boolean {
	return hasError(program(c, body), WRITE_BACK);
}

function refusesWith(c: Carrier, body: string, words: string): boolean {
	return hasError(program(c, body), words);
}

function refusesWideWrite(c: Carrier, body: string): boolean {
	return hasError(program(c, body), `is not assignable to type '${c.held}'`);
}

function accepts(c: Carrier, body: string): boolean {
	return strictErrorCount(program(c, body)) == 0;
}

test "satisfiesHeldMemberAliases: the value passed to a writable T, an inline T, a rest parameter or a spread is refused" {
	for (const c of CARRIERS) {
		assert refusesWriteBack(c, "function f(x: T): void {}\nf(it);"), c.field;
		assert refusesWriteBack(c, `function f(x: { ${c.field} }): void {}\nf(it);`), c.field;
		assert refusesWriteBack(c, "function f(...xs: T[]): void {}\nf(it);"), c.field;
		assert refusesWriteBack(c, "function f(...xs: T[]): void {}\nf(...[it]);"), c.field;
	}
}

test "satisfiesHeldMemberAliases: the value passed to T | null or T | Other is refused" {
	for (const c of CARRIERS) {
		assert refusesWith(c, "function f(x: T | null): void {}\nf(it);", "Argument type mismatch in 'f' arg 0"), c.field;
		assert refusesWith(c, "type O = { w: number };\nfunction f(x: T | O): void {}\nf(it);", "Argument type mismatch in 'f' arg 0"), c.field;
	}
}

test "satisfiesHeldMemberAliases: the value stored under a writable T slot is refused" {
	for (const c of CARRIERS) {
		assert refusesWriteBack(c, "let q: T = it;"), c.field;
		assert refusesWriteBack(c, "class C { f: T; constructor() { this.f = it; } }"), c.field;
		assert refusesWriteBack(c, "class C { f: T = it; }"), c.field;
		assert refusesWriteBack(c, `let g: T = ${c.other};\ng = it;`), c.field;
		assert refusesWriteBack(c, "const arr: T[] = [];\narr[0] = it;"), c.field;
		assert refusesWriteBack(c, "const arr: T[] = [it];"), c.field;
		assert refusesWriteBack(c, "const t: [T, number] = [it, 1];"), c.field;
		assert refusesWriteBack(c, "const o: { inner: T } = { inner: it };"), c.field;
	}
}

test "satisfiesHeldMemberAliases: the value added to a T collection or a T box is refused" {
	for (const c of CARRIERS) {
		assert refusesWriteBack(c, "const arr: T[] = [];\narr.push(it);"), c.field;
		assert refusesWriteBack(c, "const m = new Map<string, T>();\nm.set(\"a\", it);"), c.field;
		assert refusesWriteBack(c, "const s = new Set<T>();\ns.add(it);"), c.field;
		assert refusesWriteBack(c, "class Box<X> { constructor(public x: X) {} }\nconst b = new Box<T>(it);"), c.field;
	}
}

test "satisfiesHeldMemberAliases: a container of the value is no container of T" {
	for (const c of CARRIERS) {
		assert refusesWith(c, "const ks = [it];\nconst arr: T[] = ks;", "memory layout differs"), c.field;
		assert refusesWith(c, "class Box<X> { constructor(public x: X) {} }\nconst bk = new Box(it);\nconst bt: Box<T> = bk;", "is not assignable to type 'Box<"), c.field;
	}
}

test "satisfiesHeldMemberAliases: a cast to T keeps the held member, and a cast through unknown is refused" {
	for (const c of CARRIERS) {
		assert refusesWideWrite(c, `const q = it as T;\nq.v = ${c.wide};`), c.field;
		assert refusesWideWrite(c, `const arr = [it as T];\narr[0].v = ${c.wide};`), c.field;
		assert refusesWith(c, "const q = it as unknown as T;", "cannot check a conversion from unknown"), c.field;
	}
}

test "satisfiesHeldMemberAliases: a Readonly<T> element holds the value and cannot write it, a readonly T[] is refused" {
	for (const c of CARRIERS) {
		assert accepts(c, "const arr: Readonly<T>[] = [it];\nconsole.log(arr.length);"), c.field;
		assert refusesWith(c, `const arr: Readonly<T>[] = [it];\narr[0].v = ${c.wide};`, NO_WRITE_THROUGH), c.field;
		assert refusesWriteBack(c, "const arr: readonly T[] = [it];"), c.field;
	}
}

test "satisfiesHeldMemberAliases: a return, an arrow result, an async result and a yield as T are refused" {
	for (const c of CARRIERS) {
		assert refusesWriteBack(c, "function g(): T { return it; }"), c.field;
		assert refusesWriteBack(c, "const f = () => it;\nconst q: T = f();"), c.field;
		assert refusesWriteBack(c, "async function p(): Promise<T> { return it; }"), c.field;
		assert refusesWriteBack(c, "function* gen(): Iterator<T> { yield it; }"), c.field;
	}
}

test "satisfiesHeldMemberAliases: a generic call, a constraint and a generic class cannot widen the value" {
	for (const c of CARRIERS) {
		assert refusesWriteBack(c, "function id<X>(x: X): X { return x; }\nconst q = id<T>(it);"), c.field;
		assert refusesWith(c, `function setV<X extends T>(x: X): void { x.v = ${c.wide}; }\nsetV(it);`, "does not satisfy constraint"), c.field;
		assert refusesWideWrite(c, `class Holder<X extends T> { constructor(public x: X) {} set(): void { this.x.v = ${c.wide}; } }\nnew Holder(it).set();`), c.field;
	}
}

test "satisfiesHeldMemberAliases: a loop variable, a closure and a callback keep the held member or refuse the value" {
	for (const c of CARRIERS) {
		assert refusesWideWrite(c, `const arr = [it];\nfor (const x of arr) { x.v = ${c.wide}; }`), c.field;
		assert refusesWideWrite(c, `const f = () => { it.v = ${c.wide}; };\nf();`), c.field;
		assert refusesWriteBack(c, "function take(x: T): void {}\nconst f = () => { take(it); };"), c.field;
		assert refusesWith(c, "const arr = [it];\narr.map((x: T) => 1);", "Argument type mismatch in 'map' arg 0"), c.field;
	}
}

test "satisfiesHeldMemberAliases: a write of the wide member through the value is refused and a write of the held member is not" {
	for (const c of CARRIERS) {
		assert refusesWideWrite(c, `it.v = ${c.wide};`), c.field;
		assert refusesWideWrite(c, `it.v ||= ${c.wide};`), c.field;
		assert refusesWideWrite(c, `it.v ??= ${c.wide};`), c.field;
		assert accepts(c, `it.v = ${c.heldValue};\nconsole.log(it.v);`), c.field;
	}
}

test "satisfiesHeldMemberAliases: a compound add of a string to a number field is refused" {
	const c = CARRIERS[0];
	assert hasError(program(c, `it.v += ${c.wide};`), "Type 'string' is not assignable to type 'number'");
	assert hasError("let n: number = 1;\nn += \"s\";", "Type 'string' is not assignable to type 'number'");
}

test "satisfiesHeldMemberAliases: a compound add of the held member is accepted" {
	for (const c of CARRIERS) {
		assert accepts(c, `it.v += ${c.heldValue};`), c.field;
	}
}

test "satisfiesHeldMemberAliases: a destructuring assignment or a swap stores through the held member" {
	for (const c of CARRIERS) {
		assert refusesWideWrite(c, `[it.v] = [${c.wide}];`), c.field;
		assert refusesWideWrite(c, `const plain: T = ${c.other};\n[it.v, plain.v] = [plain.v, it.v];`), c.field;
		assert accepts(c, `[it.v] = [${c.heldValue}];\nconsole.log(it.v);`), c.field;
	}
}

test "satisfiesHeldMemberAliases: a logical assignment and an increment store through the held member" {
	for (const c of CARRIERS) {
		assert refusesWideWrite(c, `it.v &&= ${c.wide};`), c.field;
	}
	const c = CARRIERS[0];
	assert accepts(c, `it.v++;\n--it.v;\nit.v **= 2;\nit.v &&= ${c.heldValue};`), c.field;
}

test "satisfiesHeldMemberAliases: an object pattern assignment into the held member is refused" {
	for (const c of CARRIERS) {
		assert refusesWith(c, `const plain: T = ${c.other};\n({ v: it.v } = plain);`, `is not assignable to type '{ v: ${c.held}; }'`), c.field;
	}
}

test "satisfiesHeldMemberAliases: an out or ref parameter wider than the held member is refused" {
	for (const c of CARRIERS) {
		assert refusesWith(c, `function setW(out x: ${c.slot}): void { x = ${c.wide}; }\nsetW(it.v);`, "'setW' arg 0"), c.field;
		assert refusesWith(c, `function setW(ref x: ${c.slot}): void { x = ${c.wide}; }\nsetW(it.v);`, "'setW' arg 0"), c.field;
	}
}

test "satisfiesHeldMemberAliases: an out or ref parameter through a join of the value and a plain T is refused" {
	for (const c of CARRIERS) {
		const join = `function c(): boolean { return true; }\nconst plain: T = ${c.other};\nconst j = c() ? it : plain;\n`;
		assert refusesWith(c, join + `function setW(out x: ${c.slot}): void { x = ${c.wide}; }\nsetW(j.v);`, "'setW' arg 0"), c.field;
		assert refusesWith(c, join + `function setW(ref x: ${c.slot}): void { x = ${c.wide}; }\nsetW(j.v);`, "'setW' arg 0"), c.field;
	}
}

test "satisfiesHeldMemberAliases: a read-only view of the value cannot write, cast away or convert back" {
	for (const c of CARRIERS) {
		assert refusesWith(c, `const r: Readonly<T> = it;\nr.v = ${c.wide};`, NO_WRITE_THROUGH), c.field;
		assert refusesWith(c, "const r: Readonly<T> = it;\nconst q = r as T;", "cannot cast away Readonly<"), c.field;
		assert refusesWith(c, "const r: Readonly<T> = it;\nconst q = r as unknown as T;", "cannot cast away Readonly<"), c.field;
		assert refusesWith(c, "function f(x: T): void {}\nconst r: Readonly<T> = it;\nf(r);", NEVER_CONVERTS_BACK), c.field;
		assert refusesWith(c, "function same(x: Readonly<T>): T { return x; }", NEVER_CONVERTS_BACK), c.field;
	}
}

test "satisfiesHeldMemberAliases: a copy of the value is accepted and writes wide without touching the value" {
	for (const c of CARRIERS) {
		assert accepts(c, `const c: T = { ...it };\nc.v = ${c.wide};\nconst n = it.v;\nconsole.log(n);`), c.field;
		assert accepts(c, "const { v } = it;\nconsole.log(v);"), c.field;
	}
}

test "satisfiesHeldMemberAliases: a kept value inside a kept value is no writable T" {
	for (const c of CARRIERS) {
		assert refusesWriteBack(c, "const outer = { a: it } satisfies { a: T };"), c.field;
		assert refusesWideWrite(c, `const copy = it;\ncopy.v = ${c.wide};`), c.field;
		assert refusesWideWrite(c, `let j = it;\nj = it;\nj.v = ${c.wide};`), c.field;
	}
}

test "satisfiesHeldMemberAliases: a join of the value and a plain T writes through the held member" {
	for (const c of CARRIERS) {
		const join = `function c(): boolean { return true; }\nconst plain: T = ${c.other};\n`;
		assert refusesWideWrite(c, join + `const j = c() ? it : plain;\nj.v = ${c.wide};`), c.field;
		assert refusesWideWrite(c, join + `const a = [it, plain];\na[0].v = ${c.wide};`), c.field;
		assert accepts(c, join + `const j = c() ? it : plain;\nj.v = ${c.heldValue};\nconst a = [it, plain];\na[0].v = ${c.heldValue};`), c.field;
		assert refusesWith(c, join + "const j = c() ? it : plain;\nconst k: T = j;", "; } | { v: "), c.field;
		assert refusesWith(c, join + "const j = c() ? it : plain;\nconst k: T = j;", "is not assignable to type '{ v: "), c.field;
	}
}

test "satisfiesHeldMemberAliases: a join of two values holding different members takes no store" {
	const source = program(CARRIERS[0], "function c(): boolean { return true; }\nconst it2 = { v: \"s\" } satisfies T;\nconst j = c() ? it : it2;\nj.v = 1;");
	assert hasError(source, "is not assignable to type 'never'");
}

test "satisfiesHeldMemberAliases: a guard on the held member and a nullish or logical join keep the store checked against it" {
	for (const c of CARRIERS) {
		assert refusesWideWrite(c, `if (it.v != null && typeof it.v == "number") {} else { it.v = ${c.wide}; }`), c.field;
		assert refusesWideWrite(c, `const plain: T = ${c.other};\nconst j = it ?? plain;\nj.v = ${c.wide};`), c.field;
		assert refusesWideWrite(c, `const plain: T = ${c.other};\nconst j = it || plain;\nj.v = ${c.wide};`), c.field;
	}
}

test "satisfiesHeldMemberAliases: an async body and a nullable join of the value keep the store checked against the held member" {
	for (const c of CARRIERS) {
		assert refusesWideWrite(c, `async function f(): Promise<void> { it.v = ${c.wide}; }`), c.field;
		assert refusesWideWrite(c, `function c(): boolean { return true; }\nconst m = c() ? it : null;\nif (m != null) { m.v = ${c.wide}; }`), c.field;
	}
}

test "satisfiesHeldMemberAliases: an extension reading Readonly<N> is found on the value and on its copy, one taking a writable N is refused" {
	for (const c of CARRIERS) {
		const decl = `interface N { ${c.field} }\n`;
		const reader = decl + `function read(this x: Readonly<N>): boolean { return true; }\nconst nk = ${c.init} satisfies N;\n`;
		assert accepts(c, reader + "nk.read();\nconst k = nk;\nk.read();"), c.field;
		const writer = decl + `function rename(this x: N): void { x.v = ${c.wide}; }\n`;
		assert refusesWriteBack(c, writer + `const nk = ${c.init} satisfies N;\nnk.rename();`), c.field;
		assert accepts(c, writer + `const pn: N = ${c.init};\npn.rename();`), c.field;
	}
}

test "satisfiesHeldMemberAliases: an extension whose this is an unrelated interface is not found on the value" {
	for (const c of CARRIERS) {
		const source = `interface N { ${c.field} }\ninterface O { other: number }\nfunction far(this o: Readonly<O>): number { return o.other; }\nconst nk = ${c.init} satisfies N;\nnk.far();`;
		assert refusesWith(c, source, "Property 'far' does not exist"), c.field;
	}
}
