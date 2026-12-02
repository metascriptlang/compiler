import { compileToC } from "../helpers";

const HOOKED = "struct R { id: int32; }\n"
	+ "function onDestroy(this r: R): void {}\n"
	+ "function mk(id: int32): R { return { id: id }; }\n"
	+ "class Bag<V> {\n"
	+ "	items: Vec<V>;\n"
	+ "	constructor() {}\n"
	+ "	constructor(source: Array<V>) { for (const v of source) this.items.push(v); }\n"
	+ "}\n";

function refusal(source: string): string {
	const result = compileToC(source);
	return result.ok ? "" : result.error;
}

test "a call that two constructor bodies fit equally is ambiguous" {
	const text = refusal("class A {\n	n: int32 = 0;\n	constructor(a: int32) {}\n	constructor(b: int32) {}\n}\nconst a = new A(1);\n");
	assert text.contains("Ambiguous call to the overloaded constructor of 'A'"), text;
}

test "a call no constructor body of its arity fits names every body" {
	const text = refusal("class B {\n	n: int32 = 0;\n	constructor(a: string) {}\n	constructor(a: int32) {}\n}\nconst b = new B(true);\n");
	assert text.contains("No matching overload for the constructor of 'B'"), text;
	assert text.contains("constructor(a: string)") && text.contains("constructor(a: int32)"), text;
}

test "a body-less signature beside two constructor bodies is refused" {
	const text = refusal("class C {\n	constructor(a: string);\n	constructor(a: string | int32) {}\n	constructor(a: string | int32, b: int32) {}\n}\n");
	assert text.contains("Overloaded constructor of 'C' has more than one implementation"), text;
}

test "super with no fitting parent body is refused in the subclass" {
	const text = refusal("class P {\n	constructor(a: boolean) {}\n	constructor(a: int32) {}\n}\nclass Q extends P {\n	constructor() { super(\"x\"); }\n}\nconst q = new Q();\n");
	assert text.contains("No matching overload for the constructor of 'P'"), text;
}

test "a generic body that copies is checked only for the instance that calls it" {
	assert refusal(HOOKED + "const bag = new Bag<R>();\nbag.items.push(mk(1));\n") == "";
	const copied = refusal(HOOKED + "const source: Array<R> = [];\nconst bag = new Bag<R>(source);\n");
	assert copied.contains("cannot copy 'v'"), copied;
}

test "an actor's second constructor body is refused by name" {
	const text = refusal("actor Counter {\n	count: int32 = 0;\n	constructor() {}\n	constructor(start: int32) { this.count = start; }\n	get(): int32 { return this.count; }\n}\n");
	assert text.contains("an actor has one constructor body: 'Counter' declares a second"), text;
}

test "a parameter property in a later constructor body is refused by name" {
	const text = refusal("class Acct {\n	label: string = \"none\";\n	constructor() {}\n	constructor(public id: int32) { this.label = \"id\"; }\n}\nconst a = new Acct(7);\n");
	assert text.contains("a parameter property is declared by the first constructor body of 'Acct': 'id' is in a later one"), text;
}

const OWNED = "class Owner {\n	n: int32 = 1;\n}\n";

test "a field with no default is assigned by every constructor body, an earlier one included" {
	const earlier = refusal(OWNED + "class A {\n	owner: Owner;\n	constructor() {}\n	constructor(o: Owner) { this.owner = o; }\n}\nconst a = new A(new Owner());\n");
	assert earlier.contains("Field 'owner' has no initializer and is not assigned on every path of the constructor"), earlier;
	const later = refusal(OWNED + "class B {\n	owner: Owner;\n	constructor(o: Owner) { this.owner = o; }\n	constructor() {}\n}\nconst b = new B(new Owner());\n");
	assert later.contains("Field 'owner' has no initializer and is not assigned on every path of the constructor"), later;
	assert refusal(OWNED + "class C {\n	owner: Owner;\n	constructor(o: Owner) { this.owner = o; }\n	constructor() { this.owner = new Owner(); }\n}\nconst c = new C();\n") == "";
}

test "a later constructor body assigns the first body's parameter property when it has no default" {
	const unset = refusal(OWNED + "class D {\n	constructor(public owner: Owner) {}\n	constructor(n: int32) {}\n}\nconst d = new D(1);\n");
	assert unset.contains("Field 'owner' has no initializer and is not assigned on every path of the constructor"), unset;
	assert refusal(OWNED + "class E {\n	constructor(public owner: Owner) {}\n	constructor(n: int32) { this.owner = new Owner(); }\n}\nconst e = new E(1);\nconst f = new E(new Owner());\n") == "";
	assert refusal(OWNED + "class F {\n	constructor(public owner: Owner) {}\n}\nconst g = new F(new Owner());\n") == "";
}

const HOOK = "struct R {\n	id: int32;\n}\nfunction onDestroy(this r: R): void {}\nfunction mk(id: int32): R { return { id: id }; }\n";

test "each constructor body takes the parameters it keeps itself, so a destroy-only struct moves into a later body's field" {
	assert refusal(HOOK + "class K {\n	r: R;\n	constructor() { this.r = mk(0); }\n	constructor(r: R) { this.r = r; }\n}\nconst k = new K(mk(1));\n") == "";
	assert refusal(HOOK + "class L {\n	r: R;\n	constructor(r: R) { this.r = r; }\n	constructor() { this.r = mk(0); }\n}\nconst l = new L(mk(1));\n") == "";
	const lent = refusal(HOOK + "class M {\n	r: R;\n	n: int32 = 0;\n	constructor(r: R) { this.r = r; }\n	constructor(r: R, peek: boolean) { this.r = mk(0); this.n = r.id; this.r = r; }\n}\nconst m = new M(mk(1), true);\n");
	assert lent.contains("cannot copy 'r'"), lent;
}
