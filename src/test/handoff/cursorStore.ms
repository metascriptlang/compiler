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

test "cursorStore: a Cursor local whose source is reassigned while it is read is refused on C" {
	const c = compileToC(decls + "function run(): void {\n\tlet t = new T();\n\tconst c: Cursor<T> = t;\n\tt = new T();\n\tconsole.log(c.id.toString() + t.id.toString());\n}\nrun();\n");
	assert !c.ok && c.error.includes("'t' is reassigned while 'c' (a Cursor to it) is still read, so 'c' would read a destroyed object"), c.ok ? "accepted" : c.error;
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
