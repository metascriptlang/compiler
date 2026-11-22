// A `satisfies` literal whose union or nullable field holds one member is stored exactly as its type is, and
// read as that member, so no second name may write another member into it: every path that names the value
// again is a refusal, a copy, a read-only view or a store checked against the held member.
import { hasError, strictErrorCount } from "./helpers";

interface Carrier { decl: string; init: string; other: string; wide: string; field: string; slot: string; held: string; heldValue: string }

const CARRIERS: Carrier[] = [
	{ decl: "type T = { v: string | number };", init: "{ v: 7 }", other: "{ v: \"s\" }", wide: "\"s\"", field: "v: string | number", slot: "string | number", held: "number", heldValue: "8" },
	{ decl: "type T = { v: string | null };", init: "{ v: \"x\" }", other: "{ v: \"y\" }", wide: "null", field: "v: string | null", slot: "string | null", held: "string", heldValue: "\"z\"" },
	{ decl: "type T = { v?: number };", init: "{ v: 80 }", other: "{ v: 81 }", wide: "undefined", field: "v?: number", slot: "number | undefined", held: "number", heldValue: "82" },
];

const WRITE_BACK = "the target can write it back";

function program(c: Carrier, body: string): string {
	const text = body.split("FIELD").join(c.field).split("OTHER").join(c.other).split("INIT").join(c.init)
		.split("WIDE").join(c.wide).split("SLOT").join(c.slot).split("HELDVALUE").join(c.heldValue).split("HELD").join(c.held);
	return c.decl + "\nconst it = " + c.init + " satisfies T;\n" + text;
}

function refusesWriteBack(body: string): boolean {
	for (const c of CARRIERS) {
		if (!hasError(program(c, body), WRITE_BACK)) return false;
	}
	return true;
}

function refusesWith(body: string, words: string): boolean {
	for (const c of CARRIERS) {
		if (!hasError(program(c, body), words)) return false;
	}
	return true;
}

function refusesWideWrite(body: string): boolean {
	for (const c of CARRIERS) {
		if (!hasError(program(c, body), "is not assignable to type '" + c.held + "'")) return false;
	}
	return true;
}

function accepts(body: string): boolean {
	for (const c of CARRIERS) {
		if (strictErrorCount(program(c, body)) != 0) return false;
	}
	return true;
}

test "satisfiesHeldMemberAliases: the value passed to a writable T, an inline T, a rest parameter or a spread is refused" {
	assert refusesWriteBack("function f(x: T): void {}\nf(it);");
	assert refusesWriteBack("function f(x: { FIELD }): void {}\nf(it);");
	assert refusesWriteBack("function f(...xs: T[]): void {}\nf(it);");
	assert refusesWriteBack("function f(...xs: T[]): void {}\nf(...[it]);");
}

test "satisfiesHeldMemberAliases: the value passed to T | null or T | Other is refused" {
	assert refusesWith("function f(x: T | null): void {}\nf(it);", "Argument type mismatch in 'f' arg 0");
	assert refusesWith("type O = { w: number };\nfunction f(x: T | O): void {}\nf(it);", "Argument type mismatch in 'f' arg 0");
}

test "satisfiesHeldMemberAliases: the value stored under a writable T slot is refused" {
	assert refusesWriteBack("let q: T = it;");
	assert refusesWriteBack("class C { f: T; constructor() { this.f = it; } }");
	assert refusesWriteBack("class C { f: T = it; }");
	assert refusesWriteBack("let g: T = OTHER;\ng = it;");
	assert refusesWriteBack("const arr: T[] = [];\narr[0] = it;");
	assert refusesWriteBack("const arr: T[] = [it];");
	assert refusesWriteBack("const t: [T, number] = [it, 1];");
	assert refusesWriteBack("const o: { inner: T } = { inner: it };");
}

test "satisfiesHeldMemberAliases: the value added to a T collection or a T box is refused" {
	assert refusesWriteBack("const arr: T[] = [];\narr.push(it);");
	assert refusesWriteBack("const m = new Map<string, T>();\nm.set(\"a\", it);");
	assert refusesWriteBack("const s = new Set<T>();\ns.add(it);");
	assert refusesWriteBack("class Box<X> { constructor(public x: X) {} }\nconst b = new Box<T>(it);");
}

test "satisfiesHeldMemberAliases: a container of the value is no container of T" {
	assert refusesWith("const ks = [it];\nconst arr: T[] = ks;", "memory layout differs");
	assert refusesWith("class Box<X> { constructor(public x: X) {} }\nconst bk = new Box(it);\nconst bt: Box<T> = bk;", "is not assignable to type 'Box<");
}

test "satisfiesHeldMemberAliases: a cast to T keeps the held member, and a cast through unknown is refused" {
	assert refusesWideWrite("const q = it as T;\nq.v = WIDE;");
	assert refusesWideWrite("const arr = [it as T];\narr[0].v = WIDE;");
	assert refusesWith("const q = it as unknown as T;", "cannot check a conversion from unknown");
}

test "satisfiesHeldMemberAliases: a Readonly<T> element holds the value and cannot write it, a readonly T[] is refused" {
	assert accepts("const arr: Readonly<T>[] = [it];\nconsole.log(arr.length);");
	assert refusesWith("const arr: Readonly<T>[] = [it];\narr[0].v = WIDE;", "cannot write through Readonly<");
	assert refusesWriteBack("const arr: readonly T[] = [it];");
}

test "satisfiesHeldMemberAliases: a return, an arrow result, an async result and a yield as T are refused" {
	assert refusesWriteBack("function g(): T { return it; }");
	assert refusesWriteBack("const f = () => it;\nconst q: T = f();");
	assert refusesWriteBack("async function p(): Promise<T> { return it; }");
	assert refusesWriteBack("function* gen(): Iterator<T> { yield it; }");
}

test "satisfiesHeldMemberAliases: a generic call, a constraint and a generic class cannot widen the value" {
	assert refusesWriteBack("function id<X>(x: X): X { return x; }\nconst q = id<T>(it);");
	assert refusesWith("function setV<X extends T>(x: X): void { x.v = WIDE; }\nsetV(it);", "does not satisfy constraint");
	assert refusesWideWrite("class Holder<X extends T> { constructor(public x: X) {} set(): void { this.x.v = WIDE; } }\nnew Holder(it).set();");
}

test "satisfiesHeldMemberAliases: a loop variable, a closure and a callback keep the held member or refuse the value" {
	assert refusesWideWrite("const arr = [it];\nfor (const x of arr) { x.v = WIDE; }");
	assert refusesWideWrite("const f = () => { it.v = WIDE; };\nf();");
	assert refusesWriteBack("function take(x: T): void {}\nconst f = () => { take(it); };");
	assert refusesWith("const arr = [it];\narr.map((x: T) => 1);", "Argument type mismatch in 'map' arg 0");
}

test "satisfiesHeldMemberAliases: a write of the wide member through the value is refused and a write of the held member is not" {
	assert refusesWideWrite("it.v = WIDE;");
	assert refusesWideWrite("it.v ||= WIDE;");
	assert refusesWideWrite("it.v ??= WIDE;");
	assert accepts("it.v = HELDVALUE;\nconsole.log(it.v);");
}

test "satisfiesHeldMemberAliases: a compound add of a string to a number field is refused" {
	const source = program(CARRIERS[0], "it.v += WIDE;");
	assert hasError(source, "Type 'string' is not assignable to type 'number'");
	assert hasError("let n: number = 1;\nn += \"s\";", "Type 'string' is not assignable to type 'number'");
	assert accepts("it.v += HELDVALUE;");
}

test "satisfiesHeldMemberAliases: a destructuring assignment or a swap stores through the held member" {
	assert refusesWideWrite("[it.v] = [WIDE];");
	assert refusesWideWrite("const plain: T = OTHER;\n[it.v, plain.v] = [plain.v, it.v];");
	assert accepts("[it.v] = [HELDVALUE];\nconsole.log(it.v);");
}

test "satisfiesHeldMemberAliases: a logical assignment, an increment and an object pattern store through the held member" {
	assert refusesWideWrite("it.v &&= WIDE;");
	assert strictErrorCount(program(CARRIERS[0], "it.v++;\n--it.v;\nit.v **= 2;\nit.v &&= HELDVALUE;")) == 0;
	assert !accepts("const plain: T = OTHER;\n({ v: it.v } = plain);");
}

test "satisfiesHeldMemberAliases: an out or ref parameter wider than the held member is refused" {
	assert refusesWith("function setW(out x: SLOT): void { x = WIDE; }\nsetW(it.v);", "'setW' arg 0");
	assert refusesWith("function setW(ref x: SLOT): void { x = WIDE; }\nsetW(it.v);", "'setW' arg 0");
}

test "satisfiesHeldMemberAliases: an out or ref parameter through a join of the value and a plain T is refused" {
	const join = "function c(): boolean { return true; }\nconst plain: T = OTHER;\nconst j = c() ? it : plain;\n";
	assert refusesWith(join + "function setW(out x: SLOT): void { x = WIDE; }\nsetW(j.v);", "'setW' arg 0");
	assert refusesWith(join + "function setW(ref x: SLOT): void { x = WIDE; }\nsetW(j.v);", "'setW' arg 0");
}

test "satisfiesHeldMemberAliases: an out parameter of a union refuses a variable declared as one member" {
	assert hasError("function setW(out x: string | number): void { x = \"s\"; }\nlet n: number = 1;\nsetW(n);", "is written in place");
	assert strictErrorCount("function setW(out x: string | number): void { x = \"s\"; }\nlet n: string | number = 1;\nsetW(n);\nconsole.log(n);") == 0;
}

test "satisfiesHeldMemberAliases: an out or ref parameter forwarded to one of the same union or nullable type is accepted" {
	for (const slot of ["string | number", "string | null", "int32 | null"]) {
		const wide = slot == "string | number" ? "\"s\"" : "null";
		for (const mode of ["ref", "out"]) {
			const callee = "function setW(" + mode + " x: " + slot + "): void { x = " + wide + "; }\n";
			assert strictErrorCount(callee + "function forward(" + mode + " y: " + slot + "): void { setW(y); }\nlet v: " + slot + " = " + wide + ";\nforward(v);") == 0;
		}
	}
}

test "satisfiesHeldMemberAliases: a read-only view of the value cannot write, cast away or convert back" {
	assert refusesWith("const r: Readonly<T> = it;\nr.v = WIDE;", "cannot write through Readonly<");
	assert refusesWith("const r: Readonly<T> = it;\nconst q = r as T;", "cannot cast away Readonly<");
	assert refusesWith("const r: Readonly<T> = it;\nconst q = r as unknown as T;", "cannot cast away Readonly<");
	assert refusesWith("function f(x: T): void {}\nconst r: Readonly<T> = it;\nf(r);", "a read-only view never converts back");
	assert refusesWith("function same(x: Readonly<T>): T { return x; }", "a read-only view never converts back");
}

test "satisfiesHeldMemberAliases: a copy of the value is accepted and writes wide without touching the value" {
	assert accepts("const c: T = { ...it };\nc.v = WIDE;\nconst n = it.v;\nconsole.log(n);");
	assert accepts("const { v } = it;\nconsole.log(v);");
}

test "satisfiesHeldMemberAliases: a kept value inside a kept value is no writable T" {
	assert refusesWriteBack("const outer = { a: it } satisfies { a: T };");
	assert refusesWideWrite("const copy = it;\ncopy.v = WIDE;");
	assert refusesWideWrite("let j = it;\nj = it;\nj.v = WIDE;");
}

test "satisfiesHeldMemberAliases: a join of the value and a plain T writes through the held member" {
	const join = "function c(): boolean { return true; }\nconst plain: T = OTHER;\n";
	assert refusesWideWrite(join + "const j = c() ? it : plain;\nj.v = WIDE;");
	assert refusesWideWrite(join + "const a = [it, plain];\na[0].v = WIDE;");
	assert accepts(join + "const j = c() ? it : plain;\nj.v = HELDVALUE;\nconst a = [it, plain];\na[0].v = HELDVALUE;");
	assert refusesWith(join + "const j = c() ? it : plain;\nconst k: T = j;", "is not assignable to type");
}

test "satisfiesHeldMemberAliases: a join of two values holding different members takes no store" {
	const source = program(CARRIERS[0], "function c(): boolean { return true; }\nconst it2 = { v: \"s\" } satisfies T;\nconst j = c() ? it : it2;\nj.v = 1;");
	assert hasError(source, "is not assignable to type 'never'");
}

test "satisfiesHeldMemberAliases: a guard on the held member and a nullish or logical join keep the store checked against it" {
	assert refusesWideWrite("if (it.v != null && typeof it.v == \"number\") {} else { it.v = WIDE; }");
	assert refusesWideWrite("const plain: T = OTHER;\nconst j = it ?? plain;\nj.v = WIDE;");
	assert refusesWideWrite("const plain: T = OTHER;\nconst j = it || plain;\nj.v = WIDE;");
}

test "satisfiesHeldMemberAliases: an async body and a nullable join of the value keep the store checked against the held member" {
	assert refusesWideWrite("async function f(): Promise<void> { it.v = WIDE; }");
	assert refusesWideWrite("function c(): boolean { return true; }\nconst m = c() ? it : null;\nif (m != null) { m.v = WIDE; }");
}

test "satisfiesHeldMemberAliases: an extension reading Readonly<N> is found on the value and on its copy, one taking a writable N is refused" {
	const decl = "interface N { FIELD }\n";
	const reader = decl + "function read(this x: Readonly<N>): boolean { return true; }\nconst nk = INIT satisfies N;\n";
	assert accepts(reader + "nk.read();\nconst k = nk;\nk.read();");
	const writer = decl + "function rename(this x: N): void { x.v = WIDE; }\n";
	assert refusesWriteBack(writer + "const nk = INIT satisfies N;\nnk.rename();");
	assert accepts(writer + "const pn: N = INIT;\npn.rename();");
}

test "satisfiesHeldMemberAliases: an extension whose this is an unrelated interface is not found on the value" {
	const source = "interface N { FIELD }\ninterface O { other: number }\nfunction far(this o: Readonly<O>): number { return o.other; }\nconst nk = INIT satisfies N;\nnk.far();";
	assert refusesWith(source, "Property 'far' does not exist");
}

test "satisfiesHeldMemberAliases: an object rest of the value is typed at the stored members of the fields it copies" {
	const head = "type Item = { id: string | number; label: string | null };\nconst it = { id: 7, label: \"x\" } satisfies Item;\nconst { id, ...rest } = it;\n";
	assert strictErrorCount(head + "const l: string | null = rest.label;\nconsole.log(id * 2, l);") == 0;
	assert hasError(head + "const l: string = rest.label;", "is not assignable to type 'string'");
}

test "satisfiesHeldMemberAliases: a message shows the value at the members it holds and names the stored field a layout refusal is about" {
	const head = "type Item = { id: string | number; label: string | null };\nconst it = { id: 7, label: \"x\" } satisfies Item;\n";
	const layout = head + "const n: { id: number; label: string } = it;";
	assert hasError(layout, "Type '{ id: number; label: string; }' is not assignable to type '{ id: number; label: string; }'");
	assert hasError(layout, "the field 'id' is stored as 'number | string', so the value is not laid out as the target: build the target from its fields, '{ id: value.id, label: value.label }'");
	assert strictErrorCount(head + "const n: { id: number; label: string } = { id: it.id, label: it.label };") == 0;
}

test "satisfiesHeldMemberAliases: an out parameter wider than the held member names the held member as what the variable is" {
	const source = "type T = { v: string | number };\nconst it = { v: 7 } satisfies T;\nfunction setW(out x: string | number): void { x = \"s\"; }\nsetW(it.v);";
	assert hasError(source, "the variable must be number | string, not number — declare it");
}
