// `{…} satisfies T` keeps each literal member its context asked for, in T's fields and order:
// it reads and passes as the narrow type, reaches Readonly<T>, and is refused where a writable T is asked for.
import { hasError, strictErrorCount, SHAPE, READONLY_PARAM, NO_WRITE_THROUGH, NEVER_CONVERTS_BACK } from "./helpers";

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
	assert hasError(source, READONLY_PARAM + "Shape>");
}

test "satisfiesKeepsLiteralMembers: a member whose context is not a literal keeps the context's type" {
	const source = "const q = { kind: \"circle\", size: 2 } satisfies { kind: string; size: number };\n" +
		"function mutate(s: { kind: string; size: number }): void { s.kind = \"x\"; }\n" +
		"mutate(q);";
	assert strictErrorCount(source) == 0;
}

test "satisfiesKeepsLiteralMembers: true under boolean and a member under its enum keep their literal" {
	const source = "enum K { A, B }\n" +
		"interface Tagged { k: K; ok: boolean; name: string }\n" +
		"const t = { k: K.A, ok: true, name: \"lib\" } satisfies Tagged;\n" +
		"const a: K.A = t.k;\n" +
		"const yes: true = t.ok;\n" +
		"console.log(a, yes);";
	assert strictErrorCount(source) == 0;
}

test "satisfiesKeepsLiteralMembers: a string under string reads string, not its literal" {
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

test "satisfiesKeepsLiteralMembers: `as const` takes its context and keeps every literal" {
	const source = SHAPE +
		"function area(s: Readonly<Shape>): number { return s.size; }\n" +
		"const p = { kind: \"circle\", size: 2.5 } as const satisfies Shape;\n" +
		"const k: \"circle\" = p.kind;\n" +
		"const z: 2.5 = p.size;\n" +
		"const r: Readonly<Shape> = { kind: \"square\", size: 1 } as const;\n" +
		"console.log(k, z, area(p), area(r));";
	assert strictErrorCount(source) == 0;
}

test "satisfiesKeepsLiteralMembers: `as const` stays read-only: a write, a nested write and a writable T parameter are refused" {
	assert hasError(SHAPE + "const p = { kind: \"circle\", size: 2 } as const satisfies Shape;\np.size = 3;", NO_WRITE_THROUGH);
	assert hasError(SHAPE + "interface Outer { inner: { kind: Kind }; n: number }\nconst o = { inner: { kind: \"circle\" }, n: 1 } as const satisfies Outer;\no.inner.kind = \"square\";", NO_WRITE_THROUGH);
	assert hasError(SHAPE + "function mutate(s: Shape): void { s.kind = \"square\"; }\nconst p = { kind: \"circle\", size: 2 } as const satisfies Shape;\nmutate(p);", READONLY_PARAM + "Shape>");
}

const VARIANTS = "type A = { kind: \"a\"; n: number };\ntype B = { kind: \"b\"; s: string };\ntype U = A | B;\n";

test "satisfiesKeepsLiteralMembers: under a union `as const` keeps every literal of the chosen variant" {
	const source = VARIANTS +
		"function show(u: Readonly<U>): string { return u.kind == \"a\" ? \"a\" : u.s; }\n" +
		"function showB(b: Readonly<B>): string { return b.s; }\n" +
		"const u = { kind: \"b\", s: \"x\" } as const satisfies U;\n" +
		"const s: \"x\" = u.s;\n" +
		"console.log(s, show(u), showB(u));";
	assert strictErrorCount(source) == 0;
}

test "satisfiesKeepsLiteralMembers: under a union `as const` stays read-only: a write is refused and the value never converts back to U" {
	assert hasError(VARIANTS + "const u = { kind: \"b\", s: \"x\" } as const satisfies U;\nu.s = \"y\";", NO_WRITE_THROUGH);
	assert hasError(VARIANTS + "function mutate(u: U): void {}\nconst u = { kind: \"b\", s: \"x\" } as const satisfies U;\nmutate(u);", NEVER_CONVERTS_BACK);
}

test "satisfiesKeepsLiteralMembers: a nullable union target takes a value of one member" {
	const source = VARIANTS +
		"const q = { kind: \"b\", s: \"x\" } satisfies U | null;\n" +
		"const b: B = { kind: \"b\", s: \"y\" };\n" +
		"const v = b satisfies U | null;\n" +
		"const n = 5 satisfies string | number | null;\n" +
		"console.log(q.s, v.s, n);";
	assert strictErrorCount(source) == 0;
}

test "satisfiesKeepsLiteralMembers: a nullable union target refuses a value of no member" {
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
}

test "satisfiesKeepsLiteralMembers: the value of a generic instance is refused where the writable instance is asked for" {
	assert hasError("type Box<T> = { value: T; tag: \"box\" | \"bag\" };\nfunction wr(b: Box<number>): void {}\nconst b = { value: 1.5, tag: \"box\" } satisfies Box<number>;\nwr(b);", "Argument type mismatch");
}

test "satisfiesKeepsLiteralMembers: a literal of the wrong type argument is refused at its member" {
	assert hasError("type Box<T> = { value: T; tag: \"box\" | \"bag\" };\nconst b = { value: \"s\", tag: \"box\" } satisfies Box<number>;", "is not assignable to type 'number'");
}

test "satisfiesKeepsLiteralMembers: a class target keeps T, so the value reaches a writable T" {
	const source = "class Sw { mode: \"on\" | \"off\" = \"off\"; }\n" +
		"function flip(s: Sw): void { s.mode = \"off\"; }\n" +
		"const sw = { mode: \"on\" } satisfies Sw;\n" +
		"flip(sw);\n" +
		"console.log(sw.mode);";
	assert strictErrorCount(source) == 0;
}

test "satisfiesKeepsLiteralMembers: a value-struct target keeps T, so the value reaches a writable T" {
	const source = "struct Led { mode: \"on\" | \"off\"; }\n" +
		"function show(s: Led): string { return s.mode; }\n" +
		"const led = { mode: \"on\" } satisfies Led;\n" +
		"console.log(show(led));\n" +
		"console.log(led.mode);";
	assert strictErrorCount(source) == 0;
}
