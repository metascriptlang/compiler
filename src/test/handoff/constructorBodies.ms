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
