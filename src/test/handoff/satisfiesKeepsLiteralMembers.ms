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

const ROUTES = "const routes = { home: \"/\", about: \"/about\" }";

test "satisfiesKeepsLiteralMembers: a literal against Record<string, V> keeps its own keys" {
	const source = ROUTES + " satisfies Record<string, string>;\n" +
		"const n: number = routes.about.length;\n" +
		"console.log(routes.home, n);";
	assert strictErrorCount(source) == 0;
}

test "satisfiesKeepsLiteralMembers: as const against Record<string, V> keeps each literal and refuses the write" {
	const source = ROUTES + " as const satisfies Record<string, string>;\n" +
		"const k: \"/\" = routes.home;\n" +
		"console.log(k);";
	assert strictErrorCount(source) == 0;
	assert hasError(ROUTES + " as const satisfies Record<string, string>;\nroutes.home = \"x\";", "read-only view");
}

test "satisfiesKeepsLiteralMembers: a value that is no V is one error at that value" {
	assert strictErrorCount("const r = { home: 1 } satisfies Record<string, string>;") == 1;
	assert strictErrorCount("const r = { home: \"/\", about: 1 } satisfies Record<string, string>;") == 1;
	assert hasError("const r = { home: \"/\", about: 1 } satisfies Record<string, string>;", "'int32' is not assignable to type 'string'");
}

test "satisfiesKeepsLiteralMembers: each value takes V as its context" {
	const source = "const ops = { inc: (e) => e.x + 1 } satisfies Record<string, (e: { x: number }) => number>;\n" +
		"const pick = { a: \"x\" } satisfies Record<string, \"x\" | \"y\">;\n" +
		"const p: \"x\" = pick.a;\n" +
		"console.log(ops.inc({ x: 2 }), p);";
	assert strictErrorCount(source) == 0;
}

test "satisfiesKeepsLiteralMembers: the kept object is no Map, and a fresh literal meets a Record slot as the Map" {
	const take = "function take(m: Record<string, string>): number { return m.size; }\n";
	assert hasError(take + ROUTES + " satisfies Record<string, string>;\ntake(routes);", "is not a Map<string, string>");
	const slot = take + "const m: Record<string, string> = { a: \"x\" } satisfies Record<string, string>;\n" +
		"console.log(m.size, take({ a: \"y\" } satisfies Record<string, string>));";
	assert strictErrorCount(slot) == 0;
}

test "satisfiesKeepsLiteralMembers: an alias of the Record, or the map type written out, keeps the literal's keys too" {
	const source = "type Routes = Record<string, string>;\n" +
		"const viaAlias = { home: \"/\" } satisfies Routes;\n" +
		"const viaMap = { home: \"/\" } satisfies Map<string, string>;\n" +
		"console.log(viaAlias.home, viaMap.home.length);";
	assert strictErrorCount(source) == 0;
}

test "satisfiesKeepsLiteralMembers: a Record target of any other shape is still the Map" {
	const source = "const m1 = new Map<string, string>() satisfies Record<string, string>;\n" +
		"const m2 = new Map<string, string>() satisfies Map<string, string>;\n" +
		"const base = { a: \"x\" };\n" +
		"const m3 = { ...base, c: \"z\" } satisfies Record<string, string>;\n" +
		"const m4 = {} satisfies Record<string, string>;\n" +
		"const m5 = new Map<number, string>() satisfies Record<number, string>;\n" +
		"type Colors = \"red\" | \"green\";\n" +
		"const m6 = { red: \"r\", green: \"g\" } satisfies Record<Colors, string>;\n" +
		"console.log(m1.size, m2.size, m3.size, m4.size, m5.size, m6.red);";
	assert strictErrorCount(source) == 0;
}

const HELD = "type Item = { id: string | number; label: string | null };\n";
const HELD_ITEM = HELD + "const it = { id: 7, label: \"x\" } satisfies Item;\n";

test "satisfiesKeepsLiteralMembers: a member that fits one member of its union or nullable field reads as that member" {
	const source = HELD_ITEM +
		"interface Limits { max: number | null; min?: number }\n" +
		"interface ErrorData { name: string; message?: string | ((p: string) => string) }\n" +
		"const part = { max: 81 } satisfies Limits;\n" +
		"const withFn = { name: \"A\", message: (p: string) => \"got \" + p } satisfies ErrorData;\n" +
		"const withText = { name: \"B\", message: \"plain\" } satisfies ErrorData;\n" +
		"console.log(it.id * 2, it.label.toUpperCase(), part.max + 1, withFn.message(\"x\"), withText.message.toUpperCase());";
	assert strictErrorCount(source) == 0;
}

test "satisfiesKeepsLiteralMembers: the kept value reaches Readonly<T>, and a store of its member and a guard on it check against that member" {
	const source = HELD_ITEM +
		"function show(x: Readonly<Item>): string { return typeof x.id == \"number\" ? \"n\" + x.id : \"s\" + x.id; }\n" +
		"it.id = 8;\n" +
		"if (typeof it.id == \"number\") { it.id = it.id + 1; }\n" +
		"console.log(show(it), it.id + 1);";
	assert strictErrorCount(source) == 0;
}

test "satisfiesKeepsLiteralMembers: the named value into a writable T is refused for a parameter, a variable, a return and an element" {
	const hint = "the target can write it back";
	assert hasError(HELD_ITEM + "function take(x: Item): void {}\ntake(it);", hint);
	assert hasError(HELD_ITEM + "const w: Item = it;", hint);
	assert hasError(HELD_ITEM + "function give(): Item { return it; }", hint);
	assert hasError(HELD_ITEM + "const all: Item[] = [it];", hint);
}

test "satisfiesKeepsLiteralMembers: a store the held member does not take is refused" {
	assert hasError(HELD_ITEM + "it.id = \"s\";", "'string' is not assignable to type 'number'");
	assert hasError("interface Config { port: number | null }\nconst part = { port: 81 } satisfies Config;\npart.port = null;", "'null' is not assignable to type 'number'");
}

test "satisfiesKeepsLiteralMembers: a value whose members hold nothing narrower keeps type T and still meets a writable T" {
	const source = HELD + "function getId(): string | number { return 1; }\n" +
		"function take(x: Item): void { x.id = \"s\"; }\n" +
		"const o = { id: getId(), label: null } satisfies Item;\n" +
		"take(o);\n" +
		"console.log(o.label);";
	assert strictErrorCount(source) == 0;
}

test "satisfiesKeepsLiteralMembers: a fresh literal with a held member still meets a writable T" {
	const source = HELD_ITEM +
		"function take(x: Item): void { x.id = \"s\"; }\n" +
		"const w: Item = { id: 7, label: \"x\" } satisfies Item;\n" +
		"take({ id: 7, label: \"x\" } satisfies Item);\n" +
		"function give(): Item { return { id: 7, label: null } satisfies Item; }\n" +
		"console.log(w.id, give().id);";
	assert strictErrorCount(source) == 0;
}

test "satisfiesKeepsLiteralMembers: a union target keeps the member of the matched variant, a generic target the member of its instance" {
	const variants = "type A = { kind: \"a\"; n: number | string };\ntype B = { kind: \"b\"; s: string };\n";
	const source = variants +
		"const a = { kind: \"a\", n: 3 } satisfies A | B;\n" +
		"const b = { value: 4, tag: null } satisfies { value: number | string; tag: string | null };\n" +
		"type Box<T> = { v: T | null; w: string | number };\n" +
		"const box = { v: 2, w: 5 } satisfies Box<number>;\n" +
		"console.log(a.n * 2, b.value * 2, box.v + 1, box.w * 2);";
	assert strictErrorCount(source) == 0;
	assert hasError(variants + "function take(x: A | B): void {}\nconst a = { kind: \"a\", n: 3 } satisfies A | B;\ntake(a);", "Argument type mismatch in 'take'");
	assert hasError("type Box<T> = { v: T | null; w: string | number };\nfunction take(b: Box<number>): void {}\nconst box = { v: 2, w: 5 } satisfies Box<number>;\ntake(box);", "Argument type mismatch in 'take'");
}

test "satisfiesKeepsLiteralMembers: `as const` keeps the member of a union field, read-only" {
	const source = HELD + "function show(x: Readonly<Item>): string { return \"\" + x.id; }\n" +
		"const it = { id: 7, label: \"x\" } as const satisfies Item;\n" +
		"const n: number = it.id * 2;\n" +
		"console.log(n, it.label.toUpperCase(), show(it));";
	assert strictErrorCount(source) == 0;
	assert hasError(HELD + "const it = { id: 7, label: \"x\" } as const satisfies Item;\nit.id = 8;", "cannot write through Readonly<");
	assert hasError(HELD + "function take(x: Item): void {}\nconst it = { id: 7, label: \"x\" } as const satisfies Item;\ntake(it);", "a read-only view never converts back");
}

test "satisfiesKeepsLiteralMembers: a destructuring binding takes the member its field holds, named, renamed, defaulted or beside a literal member" {
	const source = HELD_ITEM +
		"const { id, label } = it;\n" +
		"const { id: n, label: l = \"d\" } = it;\n" +
		"const shape = { kind: \"circle\", id: 3 } satisfies { kind: \"circle\" | \"square\"; id: string | number };\n" +
		"const { kind, id: sid } = shape;\n" +
		"const k: \"circle\" = kind;\n" +
		"console.log(id * 2, label.length, n + 1, l.length, k, sid * 2);";
	assert strictErrorCount(source) == 0;
	assert hasError(HELD_ITEM + "let { id } = it;\nid = \"s\";", "'string' is not assignable to type 'number'");
	assert strictErrorCount(HELD + "const wide: Item = { id: 7, label: \"x\" };\nconst { id } = wide;\nconst s: string | number = id;") == 0;
	assert hasError(HELD + "const wide: Item = { id: 7, label: \"x\" };\nconst { id } = wide;\nconsole.log(id * 2);", "cannot be applied");
}

test "satisfiesKeepsLiteralMembers: an argument or property message shows each field at the member it holds" {
	assert hasError(HELD_ITEM + "function take(x: number): void {}\ntake(it);", "got { id: number; label: string; }");
	assert hasError(HELD_ITEM + "console.log(it.missing);", "does not exist on type '{ id: number; label: string; }'");
	assert hasError(HELD + "const wide: Item = { id: 7, label: \"x\" };\nconsole.log(wide.missing);", "does not exist on type '{ id: number | string; label: string | null; }'");
}

const NESTED = "type Inner = { kind: \"a\" | \"b\"; n: number };\ntype Alt = { w: number };\n";

test "satisfiesKeepsLiteralMembers: a nested literal under a nullable or union field reads as the stored member, its own narrowing is not kept there" {
	const source = NESTED +
		"type Outer = { next: Inner | null };\ntype Outer2 = { next: Inner | Alt };\n" +
		"const o = { next: { kind: \"a\", n: 1 } } satisfies Outer;\n" +
		"const o2 = { next: { kind: \"a\", n: 2 } } satisfies Outer2;\n" +
		"const i: Inner = o.next;\nconst i2: Inner = o2.next;\n" +
		"o.next = { kind: \"b\", n: 3 };\n" +
		"console.log(i.n, o.next.n, i2.n, o2.next.kind);";
	assert strictErrorCount(source) == 0;
	assert hasError(NESTED + "type Outer = { next: Inner | null };\nconst o = { next: { kind: \"a\", n: 1 } } satisfies Outer;\nconst k: \"a\" = o.next.kind;", "is not assignable to type '\"a\"'");
	assert hasError(NESTED + "type Outer = { next: Inner | null };\nconst o = { next: { kind: \"a\", n: 1 } } satisfies Outer;\no.next = null;", "'null' is not assignable to type '{ kind: \"a\" | \"b\"; n: number; }'");
	assert hasError(NESTED + "type Outer = { next: Inner | null };\nfunction take(x: Outer): void {}\nconst o = { next: { kind: \"a\", n: 1 } } satisfies Outer;\ntake(o);", "the target can write it back");
}

test "satisfiesKeepsLiteralMembers: the write-back hint names the member of a union target the value matched, and a generic target" {
	const hint = "field 'n' is number here but number | string in the target, and the target can write it back: declare the parameter Readonly<";
	const variants = "type A = { kind: \"a\"; n: number | string };\ntype B = { kind: \"b\"; s: string };\n";
	assert hasError(variants + "function take(x: A | B): void {}\nconst a = { kind: \"a\", n: 3 } satisfies A | B;\ntake(a);", hint);
	assert hasError(variants + "function take(x: B | A): void {}\nconst a = { kind: \"a\", n: 3 } satisfies A | B;\ntake(a);", hint);
	assert hasError("type Box<T> = { v: T | null; w: string | number };\nfunction take(b: Box<number>): void {}\nconst box = { v: 2, w: 5 } satisfies Box<number>;\ntake(box);",
		"field 'v' is number here but number | null in the target, and the target can write it back: declare the parameter Readonly<Box<number>>");
	assert !hasError(variants + "function take(x: Readonly<A | B>): void {}\nconst a = { kind: \"a\", n: 3 } satisfies A | B;\ntake(a);", "write it back");
}

test "satisfiesKeepsLiteralMembers: an extension reading Readonly<T> is found on the value, on its copy and on a generic instance" {
	const source = SHAPE +
		"function describe(this s: Readonly<Shape>): string { return s.kind + s.size; }\n" +
		"interface Box<T> { v: T }\n" +
		"function first<T>(this x: Readonly<Box<T>>): T { return x.v; }\n" +
		"const p = { kind: \"circle\", size: 2 } satisfies Shape;\n" +
		"const k = p;\n" +
		"const q: Shape = { kind: \"square\", size: 3 };\n" +
		"const b = { v: 5 } satisfies Box<number>;\n" +
		"console.log(p.describe(), k.describe(), q.describe(), b.first() + 1);";
	assert strictErrorCount(source) == 0;
}

test "satisfiesKeepsLiteralMembers: an extension taking a writable T is refused on the value with the write-back wording" {
	const source = SHAPE +
		"function grow(this s: Shape): void { s.size = 3; }\n" +
		"const p = { kind: \"circle\", size: 2 } satisfies Shape;\n" +
		"p.grow();";
	assert hasError(source, "Argument type mismatch in 'grow' receiver");
	assert hasError(source, "declare the parameter Readonly<");
}

test "satisfiesKeepsLiteralMembers: an extension of an unrelated interface and a plain literal stay not found" {
	const far = SHAPE + "interface Other { name: string }\nfunction nm(this o: Readonly<Other>): string { return o.name; }\nconst p = { kind: \"circle\", size: 2 } satisfies Shape;\np.nm();";
	assert hasError(far, "Property 'nm' does not exist");
	const plain = SHAPE + "function describe(this s: Readonly<Shape>): string { return s.kind; }\nconst q = { kind: \"circle\", size: 2 };\nq.describe();";
	assert hasError(plain, "Property 'describe' does not exist");
}

test "satisfiesKeepsLiteralMembers: two overloads whose this both admit the value are ambiguous, as for a named receiver's explicit call" {
	const source = "interface Named { mode: \"a\" | \"b\" }\ninterface Aged { mode: \"a\" | \"b\"; age: number }\n" +
		"function who(this x: Readonly<Named>): string { return x.mode; }\n" +
		"function who(this x: Readonly<Aged>): string { return x.mode; }\n" +
		"const a = { mode: \"a\", age: 3 } satisfies Aged;\n" +
		"a.who();";
	assert hasError(source, "Ambiguous call to overloaded extension method 'who'");
}

const OVERLOADS = SHAPE + "interface Base { kind: Kind }\ninterface Box { w: number; h: number }\n";
const KEPT = "const p = { kind: \"circle\", size: 2 } satisfies Shape;\n";

test "satisfiesKeepsLiteralMembers: an overloaded function takes the value where a single function does" {
	assert strictErrorCount(OVERLOADS + "function who(s: Readonly<Shape>): string { return s.kind; }\n" + KEPT + "who(p);") == 0;
	assert strictErrorCount(OVERLOADS + "function who(s: Readonly<Shape>): string;\nfunction who(s: string): string;\nfunction who(s: Readonly<Shape> | string): string { return \"k\"; }\n" + KEPT + "who(p); who(\"x\");") == 0;
	assert strictErrorCount(OVERLOADS + "function who(s: Readonly<Shape>): string { return \"s\"; }\nfunction who(s: Readonly<Box>): string { return \"b\"; }\n" + KEPT + "who(p);") == 0;
	assert strictErrorCount(OVERLOADS + "function who(s: Readonly<Shape>): string;\nfunction who(s: Readonly<Base>): string;\nfunction who(s: Readonly<Shape> | Readonly<Base>): string { return \"k\"; }\n" + KEPT + "who(p);") == 0;
}

test "satisfiesKeepsLiteralMembers: an overload set takes a held value, its copy and a generic instance" {
	const held = "type Item = { id: string | number };\nfunction who(s: Readonly<Item>): string { return \"i\"; }\nfunction who(s: string): string { return \"s\"; }\nconst p = { id: 7 } satisfies Item;\nconst c = p;\nwho(p); who(c);";
	assert strictErrorCount(held) == 0;
	const generic = "type Box2<T> = { value: T; tag: \"box\" | \"bag\" };\nfunction who<T>(s: Readonly<Box2<T>>): string;\nfunction who(s: string): string;\nfunction who<T>(s: Readonly<Box2<T>> | string): string { return \"k\"; }\nconst p = { value: 1.5, tag: \"box\" } satisfies Box2<number>;\nwho(p);";
	assert strictErrorCount(generic) == 0;
}

test "satisfiesKeepsLiteralMembers: an overload set takes a value of a tagged union or a nullable carrier" {
	const tagged = "type A = { tag: \"a\"; v: number }; type B = { tag: \"b\"; s: string };\ntype U = A | B;\ninterface Box { w: number; h: number }\nfunction who(s: Readonly<U>): string { return \"u\"; }\nfunction who(s: Readonly<Box>): string { return \"b\"; }\nconst p = { tag: \"a\", v: 1 } satisfies U;\nwho(p);";
	assert strictErrorCount(tagged) == 0;
	const nullable = "type Item = { id: string | number };\ninterface Box { w: number; h: number }\nfunction who(s: Readonly<Item> | null): string { return \"i\"; }\nfunction who(s: Readonly<Box>): string { return \"b\"; }\nconst p = { id: 7 } satisfies Item;\nwho(p);";
	assert strictErrorCount(nullable) == 0;
}

test "satisfiesKeepsLiteralMembers: an overload set of writable parameters still refuses the value, naming the write-back" {
	const source = OVERLOADS + "function who(s: Shape): string { return \"s\"; }\nfunction who(s: string): string { return \"t\"; }\n" + KEPT + "who(p);";
	assert hasError(source, "No matching overload for 'who'");
	assert hasError(source, "declare the parameter Readonly<Shape>");
}

test "satisfiesKeepsLiteralMembers: an overload whose parameter is already read-only offers no write-back hint" {
	const source = OVERLOADS + "function who(s: Shape): string;\nfunction who(s: string): string;\nfunction who(s: Readonly<Shape> | string): string { return \"k\"; }\n" +
		"const q = { kind: \"circle\", size: \"x\" } satisfies { kind: Kind; size: string };\nwho(q);";
	assert hasError(source, "declare the parameter Readonly<Shape> to only read it");
	assert !hasError(source, "declare the parameter Readonly<Readonly<Shape>");
}
