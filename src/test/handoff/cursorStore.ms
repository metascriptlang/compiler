import { compileToC, compileToJSWithStd, refusedOnEveryBackend } from "../helpers";

const decls = "class T { id: int32 = 7; }\nclass Sym { decl: Cursor<T> | null = null; decls: Cursor<T>[] = []; }\n";
const tree = "class Parent { name: string = \"p\"; kids: Vec<Owned<Kid>> = []; }\nclass Kid { id: int32 = 0; up: Cursor<Parent> | null = null; }\n";

function acceptedOnCAndJs(source: string): string {
	const c = compileToC(source);
	if (!c.ok) return "C: " + c.error;
	const js = compileToJSWithStd(source);
	if (!js.ok) return "JS: " + js.error;
	return "";
}

test "cursorStore: a local stored into a Cursor reached from a parameter is refused" {
	const local = refusedOnEveryBackend(decls + "function mk(s: Sym): void { const t = new T(); s.decl = t; }\nconst s = new Sym();\nmk(s);\n",
		"'t' is local to 'mk', so storing it in 's.decl' (a Cursor reached from parameter 's') leaves a Cursor to a destroyed object; store an owning reference, or keep the object alive in an owner that outlives 's'");
	assert local == "", local;
}

test "cursorStore: a local stored into a Cursor reached from a module variable is refused" {
	const global = refusedOnEveryBackend(decls + "const g = new Sym();\nfunction mk(): void { const t = new T(); g.decl = t; }\nmk();\n",
		"'t' is local to 'mk', so storing it in 'g.decl' (a Cursor reached from module variable 'g')");
	assert global == "", global;
}

test "cursorStore: a construction or a call result stored into a Cursor element or field is refused" {
	const element = refusedOnEveryBackend(decls + "const spare = new T();\nfunction mk(s: Sym): void { s.decls.push(spare); s.decls[0] = new T(); }\nconst s = new Sym();\nmk(s);\n",
		"the new 'T' is a temporary of 'mk', so storing it in 's.decls[]' (a Cursor reached from parameter 's')");
	assert element == "", element;
	const call = refusedOnEveryBackend(decls + "function make(): T { return new T(); }\nfunction mk(s: Sym): void { s.decl = make(); }\nconst s = new Sym();\nmk(s);\n",
		"the result of 'make()' is a temporary of 'mk', so storing it in 's.decl'");
	assert call == "", call;
}

test "cursorStore: a local returned as a Cursor is refused" {
	const returned = refusedOnEveryBackend(decls + "function mk(): Cursor<T> { const t = new T(); return t; }\nconsole.log(mk().id.toString());\n",
		"'t' is local to 'mk', so returning it as 'Cursor<T>' leaves a Cursor to a destroyed object; return an owning reference, or keep the object alive in an owner that outlives the call");
	assert returned == "", returned;
}

test "cursorStore: a Cursor local whose source is reassigned while it is read is refused" {
	const reassigned = refusedOnEveryBackend(decls + "function run(): void {\n\tlet t = new T();\n\tconst c: Cursor<T> = t;\n\tt = new T();\n\tconsole.log(c.id.toString() + t.id.toString());\n}\nrun();\n",
		"'t' is reassigned while 'c' (a Cursor to it) is still read, so 'c' would read a destroyed object");
	assert reassigned == "", reassigned;
}

test "cursorStore: a back edge to a parent that owns its kids compiles" {
	const backEdge = acceptedOnCAndJs(tree + "function adopt(p: Parent, id: int32): void { const k = new Kid(); k.id = id; k.up = p; p.kids.push(k); }\nconst p = new Parent();\nadopt(p, 1);\nconsole.log(p.kids.length.toString());\n");
	assert backEdge == "", backEdge;
}

test "cursorStore: an owned value stored into a Cursor is read, not copied" {
	const field = acceptedOnCAndJs(tree + "function run(): void {\n\tconst p: Owned<Parent> = new Parent();\n\tconst k = new Kid();\n\tk.up = p;\n\tp.kids.push(k);\n\tconsole.log(p.kids.length.toString());\n}\nrun();\n");
	assert field == "", field;
	const local = acceptedOnCAndJs(tree + "function run(): void {\n\tconst p: Owned<Parent> = new Parent();\n\tconst view: Cursor<Parent> = p;\n\tconsole.log(view.name + p.name);\n}\nrun();\n");
	assert local == "", local;
}

test "cursorStore: a Cursor local whose source is not reassigned compiles" {
	const steady = acceptedOnCAndJs(decls + "function run(): void {\n\tconst t = new T();\n\tconst c: Cursor<T> = t;\n\tconsole.log(c.id.toString());\n}\nrun();\n");
	assert steady == "", steady;
	const before = acceptedOnCAndJs(decls + "function run(): void {\n\tlet t = new T();\n\tt = new T();\n\tconst c: Cursor<T> = t;\n\tconsole.log(c.id.toString());\n}\nrun();\n");
	assert before == "", before;
}

test "cursorStore: a local that also reaches an owner, or that names an object built elsewhere, stores into a Cursor" {
	const kept = acceptedOnCAndJs(decls + "const keep: T[] = [];\nfunction mk(s: Sym): void { const t = new T(); keep.push(t); s.decl = t; }\nconst s = new Sym();\nmk(s);\nconsole.log(s.decl!.id.toString());\n");
	assert kept == "", kept;
	const read = acceptedOnCAndJs(decls + "const spare = new T();\nfunction pick(): T { return spare; }\nfunction mk(s: Sym, o: Sym): void { const t = o.decl!; s.decl = t; const u = pick(); s.decl = u; }\nconst s = new Sym();\nconst o = new Sym();\no.decl = spare;\nmk(s, o);\nconsole.log(s.decl!.id.toString());\n");
	assert read == "", read;
}

test "cursorStore: a Cursor local stays legal where its object outlives the read or the read comes first" {
	const list = "class N { v: int32 = 0; next: N | null = null; }\nconst keep: T[] = [new T()];\n";
	const bodies = [
		{ name: "a list walk", body: "function run(h: N): int32 { let sum: int32 = 0; let n: N | null = h; while (n != null) { const c: Cursor<N> = n; n = n.next; sum += c.v; } return sum; }\nrun(new N());" },
		{ name: "a read in the branch that does not reassign", body: "function run(b: boolean): void { let t = new T(); const c: Cursor<T> = t; if (b) { t = new T(); console.log(t.id.toString()); } else { console.log(c.id.toString()); } }\nrun(false);" },
		{ name: "a Cursor bound again after the source", body: "function run(): void { let t = new T(); let c: Cursor<T> = t; console.log(c.id.toString()); t = new T(); c = t; console.log(c.id.toString()); }\nrun();" },
		{ name: "a Cursor bound elsewhere before the source is reassigned", body: "function run(): void { let t = new T(); let c: Cursor<T> = t; c = keep[0]; t = new T(); console.log(c.id.toString() + t.id.toString()); }\nrun();" },
		{ name: "an object another owner holds", body: "function run(): void { let t = new T(); keep.push(t); const c: Cursor<T> = t; t = new T(); console.log(c.id.toString()); }\nrun();" },
		{ name: "an object read from an owner", body: "function run(): void { let t = keep[0]; const c: Cursor<T> = t; t = new T(); console.log(c.id.toString() + t.id.toString()); }\nrun();" },
		{ name: "a read before the reassignment, in a loop", body: "function run(): void { for (let i = 0; i < 2; i++) { let t = new T(); const c: Cursor<T> = t; console.log(c.id.toString()); t = new T(); console.log(t.id.toString()); } }\nrun();" },
	];
	for (const item of bodies) {
		const errors = acceptedOnCAndJs(decls + list + item.body + "\n");
		assert errors == "", item.name + ": " + errors;
	}
}

test "cursorStore: a store stays legal where another owner may hold the object or the slot is written again" {
	const keep = "const keep: T[] = [new T()];\n";
	const bodies = [
		{ name: "a local bound to a held object", body: "function mk(s: Sym): void { let t = new T(); t = keep[0]; s.decl = t; }\nmk(new Sym());" },
		{ name: "a closure that hands the local to an owner", body: "function mk(s: Sym): void { const t = new T(); const add = (): void => { keep.push(t); }; add(); s.decl = t; }\nmk(new Sym());" },
		{ name: "a constructor that registers the object", body: "const all: R[] = [];\nclass R { id: int32 = 3; constructor() { all.push(this); } }\nclass V { c: Cursor<R> | null = null; }\nfunction mk(v: V): void { v.c = new R(); }\nmk(new V());" },
		{ name: "a base constructor that registers the object", body: "const all: R[] = [];\nclass R { id: int32 = 3; constructor() { all.push(this); } }\nclass S extends R { n: int32 = 1; }\nclass V { c: Cursor<S> | null = null; }\nfunction mk(v: V): void { v.c = new S(); }\nmk(new V());" },
		{ name: "an override that returns a held object", body: "class F { make(): T { return new T(); } }\nclass G extends F { make(): T { return keep[0]; } }\nfunction mk(s: Sym, f: F): void { s.decl = f.make(); }\nmk(new Sym(), new G());" },
		{ name: "a slot cleared before the routine ends", body: "function mk(s: Sym): void { const t = new T(); s.decl = t; console.log(s.decl!.id.toString()); s.decl = null; }\nmk(new Sym());" },
		{ name: "a parameter bound to a local object", body: "function mk(s: Sym): void { s = new Sym(); const t = new T(); s.decl = t; console.log(s.decl!.id.toString()); }\nmk(new Sym());" },
	];
	for (const item of bodies) {
		const errors = acceptedOnCAndJs(decls + keep + item.body + "\n");
		assert errors == "", item.name + ": " + errors;
	}
}
