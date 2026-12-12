import { compileToC } from "../helpers";

function bodyOf(code: string, name: string, marker: string): string {
	for (const line of code.split("\n")) {
		const at = line.indexOf(marker);
		if (at < 0 || !line.endsWith(" {") || line.indexOf(" " + name + "__") < 0) continue;
		const start = code.indexOf(line + "\n");
		return code.slice(start, code.indexOf("\n}", start));
	}
	return "";
}

function initBody(code: string, className: string): string {
	return bodyOf(code, className, "_init(");
}

function routineBody(code: string, name: string): string {
	return bodyOf(code, name, "(");
}

function occurrences(haystack: string, needle: string): int32 {
	return (haystack.split(needle).length - 1) as int32;
}

const TREE_SRC = `
class Node {
	left: Node | null;
	right: Node | null;
	constructor(left: Node | null, right: Node | null) { this.left = left; this.right = right; }
}
function bottomUp(d: int32): Node {
	if (d > 0) return new Node(bottomUp(d - 1), bottomUp(d - 1));
	return new Node(null, null);
}
console.log(String(bottomUp(2).left == null));
`;

test "ctorOwnership: a constructor moves its arguments into the fresh fields with no incref and no old-value destroy" {
	const result = compileToC(TREE_SRC);
	assert result.ok, result.error;
	const body = initBody(result.value, "Node");
	assert body != "";
	assert !body.contains("Incref");
	assert !body.contains("oldField");
	assert !body.contains("WasMoved(left_p1)") && !body.contains("WasMoved(right_p2)"), body;
	assert !body.contains("Decref(left_p1)") && !body.contains("Decref(right_p2)"), body;
}

const NAMED_SRC = `
class Node {
	left: Node | null;
	right: Node | null;
	constructor(left: Node | null, right: Node | null) { this.left = left; this.right = right; }
}
function fromTemporaries(d: int32): Node {
	if (d > 0) return new Node(fromTemporaries(d - 1), fromTemporaries(d - 1));
	return new Node(null, null);
}
function fromLocals(d: int32): Node {
	if (d == 0) return new Node(null, null);
	const left = fromLocals(d - 1);
	const right = fromLocals(d - 1);
	return new Node(left, right);
}
console.log(String(fromTemporaries(2).left == null), String(fromLocals(2).left == null));
`;

test "ctorOwnership: a cyclic value handed to new is kept where it is named, and a temporary moves in" {
	const result = compileToC(NAMED_SRC);
	assert result.ok, result.error;
	assert !initBody(result.value, "Node").contains("Incref"), initBody(result.value, "Node");
	assert !routineBody(result.value, "fromTemporaries").contains("Incref"), routineBody(result.value, "fromTemporaries");
	assert occurrences(routineBody(result.value, "fromLocals"), "msIncrefCyclic(") == 2, routineBody(result.value, "fromLocals");
}

test "ctorOwnership: the caller of a constructor that cannot raise carries no error check" {
	const result = compileToC(TREE_SRC);
	assert result.ok, result.error;
	const start = result.value.indexOf("bottomUp__");
	assert start >= 0;
	assert !result.value.slice(result.value.indexOf("\nMS_LIB_PRIVATE Node", start), result.value.indexOf("\n}", start)).contains("msErr");
}

const FIELDS_SRC = `
class Leaf { name: string; constructor(name: string) { this.name = name; } }
class Twice { f: Leaf; constructor(a: Leaf, b: Leaf) { this.f = a; this.f = b; } }
class AfterUse {
	f: Leaf;
	g: Leaf;
	constructor(a: Leaf) { this.f = a; this.g = this.f; this.f = a; }
}
class Kept { f: Leaf; constructor(a: Leaf) { this.f = a; } }
function run(): void {
	const l = new Leaf("l");
	const t = new Twice(l, l);
	const u = new AfterUse(l);
	const k = new Kept(l);
	console.log(l.name + t.f.name + u.f.name + k.f.name);
}
run();
`;

test "ctorOwnership: only the first write of a field skips destroying the old value" {
	const result = compileToC(FIELDS_SRC);
	assert result.ok, result.error;
	assert occurrences(initBody(result.value, "Twice"), "msDecref(") == 1;
	assert occurrences(initBody(result.value, "Kept"), "dollaroldField") == 0;
}

test "ctorOwnership: a field written after the constructor read `this` destroys what it replaces" {
	const result = compileToC(FIELDS_SRC);
	assert result.ok, result.error;
	assert occurrences(initBody(result.value, "AfterUse"), "msDecref(") == 2;
}

test "ctorOwnership: an argument still used after the new is copied into the constructor" {
	const result = compileToC(FIELDS_SRC);
	assert result.ok, result.error;
	assert occurrences(routineBody(result.value, "run"), "msIncref(") == 4;
}

test "ctorOwnership: a parent constructor call passes the child's receiver by its declared C name" {
	for (const shape of [["class B extends A { }", "new B()"], ["class B extends A { constructor(n: int32) { super(n); } }", "new B(2)"]]) {
		const child = shape[0];
		const result = compileToC(`class A { n: int32; constructor(n: int32 = 1) { this.n = n; } }\n${child}\nconsole.log(String(${shape[1]}.n));\n`);
		assert result.ok, result.error;
		const body = initBody(result.value, "B");
		assert body.contains("*)this_p0"), child + ": " + body;
		assert !body.contains("*)this)"), child + ": " + body;
	}
}

const LENT_SRC = `
class P { name: string; constructor(name: string) { this.name = name; } }
class Kid { up: Unowned<P> | null; constructor(up: P) { this.up = up; } }
class Maybe { own: P | null = null; constructor(p: P, on: boolean) { if (on) this.own = p; } }
function lends(): string {
	const p = new P("a");
	const k = new Kid(p);
	return k.up!.name;
}
function branch(): string {
	const p = new P("b");
	const m = new Maybe(p, true);
	return m.own!.name;
}
console.log(lends() + branch());
`;

test "ctorOwnership: a constructor lends a parameter it keeps only through an Unowned edge, and its caller keeps the value" {
	const result = compileToC(LENT_SRC);
	assert result.ok, result.error;
	const kid = initBody(result.value, "Kid");
	assert kid != "";
	assert !kid.contains("WasMoved(up_p1)") && !kid.contains("Decref"), kid;
	const caller = routineBody(result.value, "lends");
	assert caller != "";
	assert !caller.contains("msPtrWasMoved(p_1_)"), caller;
	assert caller.contains("msDecref(p_1_)"), caller;
}

test "ctorOwnership: a parameter stored under a condition is lent and copied where it is stored" {
	const result = compileToC(LENT_SRC);
	assert result.ok, result.error;
	const maybe = initBody(result.value, "Maybe");
	assert maybe.contains("msIncref((*this_p0).own)") && !maybe.contains("WasMoved(p_p1)"), maybe;
	assert !routineBody(result.value, "branch").contains("msPtrWasMoved(p_1_)");
}
