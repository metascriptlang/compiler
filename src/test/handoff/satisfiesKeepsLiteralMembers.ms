// `{…} satisfies T` keeps each literal member its context asked for, in T's fields and order:
// it reads and passes as the narrow type, reaches Readonly<T>, and never aliases into a writable T.
import { hasError, strictErrorCount } from "./helpers";

const SHAPE = "type Kind = \"circle\" | \"square\";\ninterface Shape { kind: Kind; size: number }\n";

test "satisfiesKeepsLiteralMembers: the member keeps its literal and the value passes as the narrow type" {
	const source = SHAPE +
		"type Circle = { kind: \"circle\"; size: number };\n" +
		"function takeCircle(c: Circle): number { return c.size; }\n" +
		"function area(s: Readonly<Shape>): number { return s.size; }\n" +
		"const p = { kind: \"circle\", size: 2 } satisfies Shape;\n" +
		"const k: \"circle\" = p.kind;\n" +
		"console.log(k, takeCircle(p), area(p));";
	assert strictErrorCount(source) == 0;
}

test "satisfiesKeepsLiteralMembers: a let binding and a nested literal keep theirs too" {
	const source = SHAPE +
		"interface Outer { inner: { kind: Kind }; n: number }\n" +
		"let r = { kind: \"circle\", size: 2 } satisfies Shape;\n" +
		"const o = { inner: { kind: \"circle\" }, n: 1 } satisfies Outer;\n" +
		"const a: \"circle\" = r.kind;\n" +
		"const b: \"circle\" = o.inner.kind;\n" +
		"console.log(a, b);";
	assert strictErrorCount(source) == 0;
}

test "satisfiesKeepsLiteralMembers: a write of the wider member is refused" {
	const source = SHAPE +
		"const p = { kind: \"circle\", size: 2 } satisfies Shape;\n" +
		"p.kind = \"square\";";
	assert hasError(source, "is not assignable to type '\"circle\"'");
}

test "satisfiesKeepsLiteralMembers: the value into a writable T is refused with the Readonly hint" {
	const source = SHAPE +
		"function mutate(s: Shape): void { s.kind = \"square\"; }\n" +
		"const p = { kind: \"circle\", size: 2 } satisfies Shape;\n" +
		"mutate(p);";
	assert hasError(source, "declare the parameter Readonly<Shape>");
}

test "satisfiesKeepsLiteralMembers: a member whose context is not a literal keeps the context's type" {
	const source = "const q = { kind: \"circle\", size: 2 } satisfies { kind: string; size: number };\n" +
		"function mutate(s: { kind: string; size: number }): void { s.kind = \"x\"; }\n" +
		"mutate(q);";
	assert strictErrorCount(source) == 0;
}

test "satisfiesKeepsLiteralMembers: true under boolean and a member under its enum keep their literal, a string under string does not" {
	const source = "enum K { A, B }\n" +
		"interface Tagged { k: K; ok: boolean; name: string }\n" +
		"const t = { k: K.A, ok: true, name: \"lib\" } satisfies Tagged;\n" +
		"const a: K.A = t.k;\n" +
		"const yes: true = t.ok;\n" +
		"console.log(a, yes);";
	assert strictErrorCount(source) == 0;
	const widened = "interface Named { name: string }\n" +
		"const t = { name: \"lib\" } satisfies Named;\n" +
		"const s: \"lib\" = t.name;";
	assert hasError(widened, "is not assignable to type '\"lib\"'");
}

test "satisfiesKeepsLiteralMembers: a nested literal reaches Readonly<T>, whose nested object is read-only too" {
	const source = SHAPE +
		"interface Outer { inner: { kind: Kind }; n: number }\n" +
		"function readOuter(o: Readonly<Outer>): string { return o.inner.kind; }\n" +
		"const o = { inner: { kind: \"circle\" }, n: 1 } satisfies Outer;\n" +
		"console.log(readOuter(o));";
	assert strictErrorCount(source) == 0;
}

test "satisfiesKeepsLiteralMembers: `as const` takes its context, keeps every literal and stays read-only" {
	const source = SHAPE +
		"function area(s: Readonly<Shape>): number { return s.size; }\n" +
		"const p = { kind: \"circle\", size: 2.5 } as const satisfies Shape;\n" +
		"const k: \"circle\" = p.kind;\n" +
		"const z: 2.5 = p.size;\n" +
		"const r: Readonly<Shape> = { kind: \"square\", size: 1 } as const;\n" +
		"console.log(k, z, area(p), area(r));";
	assert strictErrorCount(source) == 0;
	assert hasError(SHAPE + "const p = { kind: \"circle\", size: 2 } as const satisfies Shape;\np.size = 3;", "cannot write through Readonly<");
	assert hasError(SHAPE + "interface Outer { inner: { kind: Kind }; n: number }\nconst o = { inner: { kind: \"circle\" }, n: 1 } as const satisfies Outer;\no.inner.kind = \"square\";", "cannot write through Readonly<");
	assert hasError(SHAPE + "function mutate(s: Shape): void { s.kind = \"square\"; }\nconst p = { kind: \"circle\", size: 2 } as const satisfies Shape;\nmutate(p);", "declare the parameter Readonly<Shape>");
}

const VARIANTS = "type A = { kind: \"a\"; n: number };\ntype B = { kind: \"b\"; s: string };\ntype U = A | B;\n";

test "satisfiesKeepsLiteralMembers: under a union `as const` keeps every literal of the chosen variant, read-only" {
	const source = VARIANTS +
		"function show(u: Readonly<U>): string { return u.kind == \"a\" ? \"a\" : u.s; }\n" +
		"function showB(b: Readonly<B>): string { return b.s; }\n" +
		"const u = { kind: \"b\", s: \"x\" } as const satisfies U;\n" +
		"const s: \"x\" = u.s;\n" +
		"console.log(s, show(u), showB(u));";
	assert strictErrorCount(source) == 0;
	assert hasError(VARIANTS + "const u = { kind: \"b\", s: \"x\" } as const satisfies U;\nu.s = \"y\";", "cannot write through Readonly<");
	assert hasError(VARIANTS + "function mutate(u: U): void {}\nconst u = { kind: \"b\", s: \"x\" } as const satisfies U;\nmutate(u);", "a read-only view never converts back");
}

test "satisfiesKeepsLiteralMembers: a nullable union target takes a value of one member" {
	const source = VARIANTS +
		"const q = { kind: \"b\", s: \"x\" } satisfies U | null;\n" +
		"const b: B = { kind: \"b\", s: \"y\" };\n" +
		"const v = b satisfies U | null;\n" +
		"const n = 5 satisfies string | number | null;\n" +
		"console.log(q.s, v.s, n);";
	assert strictErrorCount(source) == 0;
	assert hasError("const n = true satisfies string | number | null;", "does not satisfy the expected type");
}

test "satisfiesKeepsLiteralMembers: an instance of a generic object type keeps the literal members too" {
	const source = "type Box<T> = { value: T; tag: \"box\" | \"bag\" };\n" +
		"function readN(b: Readonly<Box<number>>): number { return b.value; }\n" +
		"const b = { value: 1.5, tag: \"box\" } satisfies Box<number>;\n" +
		"const t: \"box\" = b.tag;\n" +
		"const c = { value: \"a\", tag: \"bag\" } as const satisfies Box<\"a\" | \"b\">;\n" +
		"const v: \"a\" = c.value;\n" +
		"console.log(t, v, readN(b));";
	assert strictErrorCount(source) == 0;
	assert hasError("type Box<T> = { value: T; tag: \"box\" | \"bag\" };\nfunction wr(b: Box<number>): void {}\nconst b = { value: 1.5, tag: \"box\" } satisfies Box<number>;\nwr(b);", "Argument type mismatch");
	assert hasError("type Box<T> = { value: T; tag: \"box\" | \"bag\" };\nconst b = { value: \"s\", tag: \"box\" } satisfies Box<number>;", "is not assignable to type 'number'");
}

const SLOT = "type Mode = \"dev\" | \"prod\";\ninterface Config { mode: Mode; port: number }\n";

test "satisfiesKeepsLiteralMembers: a fresh literal meets a writable T in a declaration, an assignment and a return" {
	const source = SLOT +
		"const c: Config = { mode: \"dev\", port: 80 } satisfies Config;\n" +
		"let l: Config = { mode: \"dev\", port: 1 };\n" +
		"l = { mode: \"dev\", port: 2 } satisfies Config;\n" +
		"l.mode = \"prod\";\n" +
		"function mk(): Config { return { mode: \"dev\", port: 80 } satisfies Config; }\n" +
		"console.log(c.mode, l.mode, mk().mode);";
	assert strictErrorCount(source) == 0;
}

test "satisfiesKeepsLiteralMembers: a fresh literal meets a writable T as an argument and as a member of an outer literal" {
	const source = SLOT +
		"interface Wrap { cfg: Config }\n" +
		"function start(c: Config): string { return c.mode; }\n" +
		"const w: Wrap = { cfg: { mode: \"dev\", port: 1 } satisfies Config };\n" +
		"console.log(start({ mode: \"dev\", port: 80 } satisfies Config), w.cfg.mode);";
	assert strictErrorCount(source) == 0;
}

test "satisfiesKeepsLiteralMembers: a fresh literal meets Config[] and Config | null slots" {
	const source = SLOT +
		"const a: Config[] = [{ mode: \"dev\", port: 1 } satisfies Config];\n" +
		"const n: Config | null = { mode: \"dev\", port: 1 } satisfies Config;\n" +
		"console.log(a.length, n != null);";
	assert strictErrorCount(source) == 0;
}

test "satisfiesKeepsLiteralMembers: a named satisfies value still refuses a writable T and keeps its narrow read" {
	const named = SLOT +
		"function start(c: Config): string { return c.mode; }\n" +
		"const cfg = { mode: \"dev\", port: 80 } satisfies Config;\n" +
		"start(cfg);";
	assert hasError(named, "declare the parameter Readonly<Config>");
	assert hasError(SLOT + "function start(c: Config): string { return c.mode; }\nconst g = { mode: \"dev\", port: 80 } as const satisfies Config;\nstart(g);", "declare the parameter Readonly<Config>");
	const kept = SLOT +
		"function startR(c: Readonly<Config>): string { return c.mode; }\n" +
		"const cfg = { mode: \"dev\", port: 80 } satisfies Config;\n" +
		"const k: \"dev\" = cfg.mode;\n" +
		"const copy: Config = { ...cfg };\n" +
		"function id<T>(x: T): T { return x; }\n" +
		"const m: \"dev\" = id({ mode: \"dev\", port: 1 } satisfies Config).mode;\n" +
		"console.log(startR(cfg), k, copy.mode, m);";
	assert strictErrorCount(kept) == 0;
}
