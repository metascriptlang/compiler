import { checkProjectDiagnostics } from "../helpers";

function errors(source: string, text: string): int32 {
	let n: int32 = 0;
	for (const m of checkProjectDiagnostics([{ entryPath: "src/main.ms", entrySource: source }], "src/main.ms")) {
		if (m.indexOf(text) >= 0) n += 1;
	}
	return n;
}

const node = "class Node { kids: Node[] = []; n: int32 = 0; }\n";
const owning = "declare the owning result type 'Node' to return it";
const mixed = "split 'mk' into a view routine and an owning one, or return an explicit structural copy of the view (clone or spread) under the owning result type 'Node'";

test "readonlyReturn: a path from any view parameter, a view call or null is a borrow" {
	assert errors(node + "function f(t: Readonly<Node>): Readonly<Node> { return t.kids[0]; }", "") == 0;
	assert errors(node + "function f(a: Readonly<Node>, b: Readonly<Node>): Readonly<Node> { return a.n > 0 ? a : b.kids[0]; }", "") == 0;
	assert errors(node + "function g(t: Readonly<Node>): Readonly<Node> { return t; }\nfunction f(t: Readonly<Node>): Readonly<Node> { return g(t).kids[0]; }", "") == 0;
	assert errors(node + "function f(t: Readonly<Node>): Readonly<Node> | null { return t.kids.length == 0 ? null : t.kids[0]; }", "") == 0;
	assert errors(node + "function f(t: Readonly<Node>): Readonly<Node> { return null as unknown as Readonly<Node>; }", "") == 0;
}

test "readonlyReturn: a read-only raw pointer, nullable or not, is a plain C pointer and no borrow" {
	const frame = "struct Frame { n: int32; }\nlet current: Readonly<Ptr<Frame>> | null = null;\n";
	assert errors(frame + "function swap(f: Readonly<Ptr<Frame>> | null): Readonly<Ptr<Frame>> | null { const outer = current; current = f; return outer; }\nconsole.log(swap(null) == null);", "") == 0;
	assert errors(frame + "function top(f: Readonly<Ptr<Frame>>): Readonly<Ptr<Frame>> { const p = f; return p; }\nconst c = current;\nif (c != null) console.log(top(c) == c);", "") == 0;
}

test "readonlyReturn: a fresh value alone is refused with the owning result type" {
	assert errors(node + "function mk(t: Readonly<Node>): Readonly<Node> { return new Node(); }", owning) == 1;
	assert errors(node + "function mk(t: Readonly<Node>): Readonly<Node> { let k = t.kids[0]; return k; }", "escapes its stack frame") == 1;
	assert errors(node + "function mk(t: Readonly<Node>): Readonly<Node> { const k = new Node(); return k; }", "escapes its stack frame") == 1;
}

test "readonlyReturn: a const local holding a reference reached from a view parameter borrows that path" {
	assert errors(node + "function f(t: Readonly<Node>): Readonly<Node> { const k = t.kids[0]; return k; }", "") == 0;
	assert errors(node + "class Item { geo: Node | null = null; skin: Node | null = null; }\nfunction f(this item: Readonly<Item>): Readonly<Node> | null {\n\tconst geo = item.geo;\n\treturn geo === null ? item.skin : geo.kids[0];\n}", "") == 0;
	assert errors(node + "function f(t: Readonly<Node>): Readonly<Node> {\n\tconst a = t.kids[0];\n\tconst b = a.kids[0];\n\tif (b.n > 0) return a;\n\treturn b;\n}", "") == 0;
	assert errors(node + "function f(t: Readonly<Node>): int32 { const outer = t; const g = (): Readonly<Node> => outer.kids[0]; return g().n; }", "'outer' escapes its stack frame") == 1;
	assert errors("struct Row { kid: Node; }\n" + node + "function f(rows: Readonly<Row[]>): Readonly<Node> { const r = rows[0]; return r.kid; }", "escapes its stack frame") == 1;
}

test "readonlyReturn: a fresh arm beside a view arm names both and offers a split or a copy" {
	assert errors(node + "function mk(k: boolean, t: Readonly<Node>): Readonly<Node> {\n\tif (k) return t;\n\treturn new Node();\n}", mixed) == 1;
	assert errors(node + "function mk(k: boolean, t: Readonly<Node>): Readonly<Node> {\n\tif (k) return t;\n\treturn new Node();\n}", "mixes the return at 4:9, which is not a path from a view parameter, with the view return at 3:16") == 1;
	assert errors(node + "function mk(k: boolean, t: Readonly<Node>): Readonly<Node> { return k ? t : new Node(); }", mixed) == 1;
}

test "readonlyReturn: a sink parameter is owned by the routine and cannot be borrowed" {
	assert errors(node + "function f(sink t: Node): Readonly<Node> { return t; }", "is a sink parameter") == 1;
}

test "readonlyReturn: only a Readonly module constant itself is a program-lifetime root" {
	assert errors(node + "const ROOT: Readonly<Node> = new Node();\nfunction f(t: Readonly<Node>): Readonly<Node> { return t.n > 0 ? t : ROOT; }", "") == 0;
	assert errors(node + "let root: Readonly<Node> = new Node();\nfunction f(t: Readonly<Node>): Readonly<Node> { return root; }", "'root' is not a Readonly module constant") == 1;
	assert errors(node + "const ROOT: Node = new Node();\nfunction f(t: Readonly<Node>): Readonly<Node> { return ROOT; }", "'ROOT' is not a Readonly module constant") == 1;
	assert errors(node + "const ROOT: Readonly<Node> = new Node();\nfunction f(t: Readonly<Node>): Readonly<Node> { return ROOT.kids[0]; }", "a path below the module constant 'ROOT'") == 0;
	assert errors(node + "const SHARED_N = new Node();\nconst RALIAS: Readonly<Node> = SHARED_N;\nfunction f(t: Readonly<Node>): Readonly<Node> { return RALIAS.kids[0]; }", "a path below the module constant 'RALIAS'") == 1;
}

test "readonlyReturn: a function value with a Readonly result follows the same rule" {
	assert errors(node + "const f = (t: Readonly<Node>): Readonly<Node> => new Node();", owning) == 1;
	assert errors(node + "const f = (t: Readonly<Node>): Readonly<Node> => t.kids[0];", "") == 0;
}

const shared = node + "class Holder { f: Readonly<Node> | null = null; }\nconst ROOT: Readonly<Node> = new Node();\nconst SHARED_N = new Node();\nconst RALIAS: Readonly<Node> = SHARED_N;\nfunction take(sink t: Readonly<Node>): int32 { return t.n; }\n";

test "readonlyReturn: spawned code may store an immortal module const; a Readonly array const, which stays mortal, is still refused" {
	assert errors(shared + "const w = spawn(() => { const h = new Holder(); h.f = ROOT; return 0; });", "stores the module const 'ROOT' into a field") == 0;
	assert errors(shared + "const w = spawn(() => { const h = new Holder(); h.f = RALIAS; return 0; });", "uses module-level 'RALIAS'") == 1;
	assert errors(shared + "const w = spawn(() => { const xs: (Readonly<Node> | null)[] = [null]; xs[0] = ROOT; return 0; });", "stores the module const 'ROOT' into an array element") == 0;
	assert errors(shared + "const w = spawn(() => { const xs: (Readonly<Node> | null)[] = [null]; xs[0] = RALIAS; return 0; });", "uses module-level 'RALIAS'") == 1;
	assert errors(shared + "const w = spawn(() => { const xs: Readonly<Node>[] = []; xs.push(ROOT); return 0; });", "stores the module const 'ROOT' into a sink parameter") == 0;
	assert errors(shared + "const w = spawn(() => { const xs: Readonly<Node>[] = []; xs.push(RALIAS); return 0; });", "uses module-level 'RALIAS'") == 1;
	assert errors(shared + "const w = spawn(() => take(ROOT));", "stores the module const 'ROOT' into a sink parameter") == 0;
	assert errors(shared + "const w = spawn(() => take(RALIAS));", "uses module-level 'RALIAS'") == 1;
	assert errors(shared + "function store(h: Holder): void { h.f = ROOT; }\nconst w = spawn(() => { store(new Holder()); return 0; });", "which stores the module const 'ROOT' into a field") == 0;
	assert errors(shared + "function store(h: Holder): void { h.f = RALIAS; }\nconst w = spawn(() => { store(new Holder()); return 0; });", "uses module-level 'RALIAS'") == 1;
}

test "readonlyReturn: the same stores outside spawned code, and borrows inside it, compile" {
	assert errors(shared + "const h = new Holder(); h.f = ROOT;\nconst xs: Readonly<Node>[] = []; xs.push(ROOT);\nconst k = take(ROOT);\nconst w = spawn(() => { const r = ROOT; return r.n + ROOT.n; });", "stores the module const") == 0;
}

const lent = node + "class Holder { f: Readonly<Node> | null = null; n: int32 = 0; }\nfunction keep(h: Holder, v: Readonly<Node>): void { h.f = v; }\nfunction relay(h: Holder, v: Readonly<Node>): void { keep(h, v); }\nfunction main(k: boolean): void {\n\tconst shared: Readonly<Node> = new Node();\n\tconst w = spawn(() => { const h = new Holder(); ";
const done = " return 0; });\n}\n";

test "readonlyReturn: spawned code that stores a view of what the task borrows is refused" {
	assert errors(lent + "h.f = shared;" + done, "stores the view 'shared' into a field") == 1;
	assert errors(lent + "keep(h, shared);" + done, "passes the view 'shared' to 'keep'") == 1;
	assert errors(lent + "keep(h, shared);" + done, "which stores the view 'v' into a field") == 1;
	assert errors(lent + "relay(h, shared);" + done, "passes the view 'v' to 'keep'") == 1;
	assert errors(lent + "h.f = k ? shared : null;" + done, "stores the view 'shared' into a field") == 1;
	assert errors(lent + "h.f = h.f ?? shared;" + done, "stores the view 'shared' into a field") == 1;
	assert errors(lent + "const xs: Readonly<Node>[] = []; xs.push(shared.kids[0]);" + done, "stores the view 'shared' into a sink parameter") == 1;
	assert errors(lent + "for (const c of shared.kids) h.f = c;" + done, "stores the view 'shared' into a field") == 1;
	assert errors(lent + "h.f = shared;" + done, "store an explicit copy of it") == 1;
	assert errors("extern function bumpOf(c: Readonly<Node>): int32;\n" + lent + "h.n = bumpOf(shared);" + done, "passes the view 'shared' to the external 'bumpOf' through a parameter of type") == 1;
	assert errors("extern function nOf(n: int32): int32;\n" + lent + "h.n = nOf(shared.n);" + done, "to the external") == 0;
}

test "readonlyReturn: a view stored into a literal in spawned code names the store, the view and the borrow form" {
	const inArray = lent + "const parts = [shared.kids, shared.kids]; h.n = parts.length;" + done;
	assert errors(inArray, "stores the view 'shared' into an array literal at 7:") == 1;
	assert errors(inArray, "'shared.kids' is a view the task does not own") == 1;
	assert errors(inArray, "pass it to a routine whose parameters are Readonly (the borrow form), or store an explicit copy of it (clone or spread) when the container must own its elements") == 1;
	const inField = lent + "const box = { first: shared.kids, n: 1 }; h.n = box.n + box.first.length;" + done;
	assert errors(inField, "stores the view 'shared' into the field 'first' of an object literal at 7:") == 1;
	assert errors(inField, "'shared.kids' is a view the task does not own") == 1;
}

test "readonlyReturn: a spread element stores what it spreads, so a view array of references is refused naming the view" {
	const inSpread = lent + "const parts = [...shared.kids]; h.n = parts.length;" + done;
	assert errors(inSpread, "stores the view 'shared' into an array literal at 7:") == 1;
	assert errors(inSpread, "checker cannot follow") == 0;
	assert errors(lent + "const parts = [new Node(), ...shared.kids]; h.n = parts.length;" + done, "stores the view 'shared' into an array literal") == 1;
}

test "readonlyReturn: a spread of values that carry no view compiles beside a view in scope" {
	const names = "function opts(): string[] { return [\"-o\"]; }\nfunction use(xs: string[], v: Readonly<Node>): int32 { return xs.length + v.n; }\n";
	assert errors(node + names + "function f(v: Readonly<Node>): int32 { return use([...opts(), \"t\"], v); }\nconst shared: Readonly<Node> = new Node();\nconst w = spawn(() => f(shared));", "stores") == 0;
	assert errors(node + names + "function f(v: Readonly<Node>, xs: Readonly<string[]>): int32 { return use([...xs, \"t\"], v); }\nconst shared: Readonly<Node> = new Node();\nconst ys = [\"a\"];\nconst w = spawn(() => f(shared, ys));", "stores") == 0;
}

test "readonlyReturn: a view kept in the task, a scalar or a copy of a borrowed view compiles" {
	assert errors(lent + "h.n = shared.n; const c = new Node(); c.n = shared.n; h.f = c;" + done, "stores the view") == 0;
	assert errors(lent + "const r = shared.kids; const xs: Cursor<Readonly<Node>>[] = []; xs.push(shared); return r.length + xs.length;" + done, "stores the view") == 0;
	assert errors(node + "class Holder { f: Readonly<Node> | null = null; }\nfunction keep(h: Holder, v: Readonly<Node>): void { h.f = v; }\nconst shared: Readonly<Node> = new Node();\nconst h = new Holder(); h.f = shared; keep(h, shared);\nconst w = spawn(() => { keep(new Holder(), new Node()); return 0; });", "stores the view") == 0;
}

const leaf = "class Leaf { n: int32 = 0; park(this: Readonly<Leaf>, b: Bin): void { b.l = this; } count(this: Readonly<Leaf>): int32 { return this.n; } }\nclass Bin { l: Readonly<Leaf> | null = null; }\nfunction main(): void {\n\tconst shared: Readonly<Leaf> = new Leaf();\n\tconst w = spawn(() => { const b = new Bin(); ";

test "readonlyReturn: a view kept in a let, a local container, a receiver or a closure spawned by name is still a view" {
	assert errors(lent + "let v: Readonly<Node> | null = null; v = shared; h.f = v;" + done, "stores the view 'shared' into a field") == 1;
	assert errors(lent + "let v = shared.kids[0]; h.f = v;" + done, "stores the view 'shared' into a field") == 1;
	assert errors(lent + "const xs: Cursor<Readonly<Node>>[] = []; xs.push(shared); h.f = xs[0];" + done, "stores the view 'shared' into a field") == 1;
	assert errors(leaf + "shared.park(b);" + done, "passes the view 'shared' to 'park'") == 1;
	assert errors(leaf + "shared.park(b);" + done, "which stores the view 'this' into a field") == 1;
	assert errors(lent.replace("const w = spawn(() => { const h = new Holder(); ", "const f = (): int32 => { const h = new Holder(); h.f = shared; return 0; };\n\tconst w = spawn(f);\n\tconst u = spawn(() => { ") + done, "stores the view 'shared' into a field") == 1;
}

test "readonlyReturn: the neighbours of a let, a container, a receiver and a named closure compile" {
	assert errors(lent + "let v: Readonly<Node> | null = shared; v = new Node(); const own = new Node(); h.f = own; return v.n;" + done, "stores") == 0;
	assert errors(lent + "const xs: Cursor<Readonly<Node>>[] = []; xs.push(shared); h.n = xs[0].n; const ys: Node[] = []; ys.push(new Node()); h.f = ys[0];" + done, "stores") == 0;
	assert errors(leaf + "const k = shared.count(); new Leaf().park(b); return k;" + done, "stores") == 0;
	assert errors(lent.replace("const w = spawn(() => { const h = new Holder(); ", "const f = (): int32 => { const h = new Holder(); h.n = shared.n; return h.n; };\n\tconst w = spawn(f);\n\tconst u = spawn(() => { ") + done, "stores") == 0;
}

test "readonlyReturn: a nullable view stays read-only whichever way it is written" {
	assert errors(node + "function f(t: Readonly<Node> | null): Readonly<Node | null> { return t; }\nfunction g(t: Readonly<Node | null>): Readonly<Node> | null { return t; }", "") == 0;
	assert errors(node + "function f(t: Readonly<Node> | null): void { if (t != null) t.n = 1; }", "cannot write through Readonly<Node>") == 1;
}

test "readonlyReturn: a nullable view of a struct that holds a reference never converts back" {
	const key = "class Cell { n: int32 = 0; }\nstruct Key { owner: Cell; id: int32; }\n";
	assert errors(key + "function f(a: Readonly<Key | null>): Key | null { return a; }", "never converts back to the mutable type") == 1;
	assert errors(key + "function f(a: Readonly<Key | null>): void { const m: Key | null = a; }", "never converts back to the mutable type") == 1;
	assert errors(key + "struct Bag { items: Cell[]; }\nfunction f(a: Readonly<Bag | null>): Bag | null { return a; }", "never converts back to the mutable type") == 1;
	assert errors(key + "function f(a: Readonly<Key | null>): Readonly<Key> | null { return a; }\nfunction g(a: Readonly<Key> | null): Readonly<Key | null> { return a; }", "") == 0;
}

test "readonlyReturn: a fresh literal widens into a nullable view of a struct that holds a Vec" {
	const curve = "struct Curve { times: Vec<float32>; }\n";
	assert errors(curve + "const x: Readonly<Curve> | null = { times: [1.0] };\nconsole.log(x == null);", "") == 0;
	assert errors(curve + "class Track { curve: Readonly<Curve> | null = { times: [2.0] }; }\nconsole.log(new Track().curve == null);", "") == 0;
	assert errors(curve + "function f(c: Readonly<Curve>): void { const m: Curve | null = c; }", "never converts back to the mutable type") == 1;
}

test "readonlyReturn: a const for-of element of a view parameter borrows that path" {
	assert errors(node + "function f(all: Readonly<Node[]>, n: int32): Readonly<Node> | null {\n\tfor (const k of all) { if (k.n == n) return k; }\n\treturn null;\n}", "") == 0;
	assert errors(node + "function f(t: Readonly<Node>): Readonly<Node> | null {\n\tfor (const k of t.kids) { for (const g of k.kids) { if (g.n > 0) return g; } }\n\treturn null;\n}", "") == 0;
	assert errors(node + "function f(t: Readonly<Node>): Readonly<Node> | null {\n\tfor (let k of t.kids) { k = new Node(); return k; }\n\treturn null;\n}", "escapes its stack frame") == 1;
	assert errors(node + "function mk(): Node[] { return [new Node()]; }\nfunction f(t: Readonly<Node>): Readonly<Node> | null {\n\tfor (const k of mk()) { return k; }\n\treturn null;\n}", "escapes its stack frame") == 1;
}

const hostShape = node + "struct Host { get: (k: int32) => int32; }\nstruct Ctx { db: Host; }\nstruct Handle { host: Host; n: int32; }\nstruct Kept { host: Host; t: Readonly<Node>; }\nclass Box { f: Readonly<Node> | null = null; }\nstruct Ctx2 { box: Box; }\nclass Holder { f: Readonly<Node> | null = null; }\nconst ROOT: Readonly<Node> = new Node();\nconst SHARED_N = new Node();\nconst RALIAS: Readonly<Node> = SHARED_N;\n";
const inTask = "const w = spawn(() => { const ctx: Ctx = { db: { get: (k: int32): int32 => k } }; ";

test "readonlyReturn: a by-value receiver holding only function values keeps no argument of a call on it" {
	assert errors(hostShape + "function open(this host: Host, t: Readonly<Node>): Handle { return { host: host, n: t.n }; }\n" + inTask + "return ctx.db.open(ROOT).n; });", "stores") == 0;
	assert errors(hostShape + "function open(this host: Host, t: Readonly<Node>): Host { return { ...host }; }\n" + inTask + "const h = ctx.db.open(ROOT); return 0; });", "stores") == 0;
	assert errors(hostShape + "struct G<T> { host: Host; v: T; }\nfunction open<T>(this host: Host, t: Readonly<Node>, v: T): G<T> { return { host: host, v: v }; }\n" + inTask + "return ctx.db.open(ROOT, 1).v; });", "stores") == 0;
}

test "readonlyReturn: a receiver call that stores a mortal module const, or a receiver that holds a reference, stays refused; an immortal one is shared" {
	assert errors(hostShape + "function open(this host: Host, t: Readonly<Node>): Kept { return { host: host, t: t }; }\n" + inTask + "return ctx.db.open(ROOT).t.n; });", "which stores the view 't' into the field 't' of an object literal") == 0;
	assert errors(hostShape + "function open(this host: Host, t: Readonly<Node>): Kept { return { host: host, t: t }; }\n" + inTask + "return ctx.db.open(RALIAS).t.n; });", "uses module-level 'RALIAS'") == 1;
	assert errors(hostShape + "function open(host: Host, t: Readonly<Node>): Kept { return { host: host, t: t }; }\n" + inTask + "return open(ctx.db, ROOT).t.n; });", "which stores the view 't' into the field 't' of an object literal") == 0;
	assert errors(hostShape + "function open(host: Host, t: Readonly<Node>): Kept { return { host: host, t: t }; }\n" + inTask + "return open(ctx.db, RALIAS).t.n; });", "uses module-level 'RALIAS'") == 1;
	assert errors(hostShape + "function look(this b: Box, v: Readonly<Node>): int32 { return v.n; }\nconst w = spawn(() => { const c: Ctx2 = { box: new Box() }; const k = c.box.look(ROOT); const h = new Holder(); h.f = c.box.f; return k; });", "stores the module const 'ROOT' into a field") == 0;
	assert errors(hostShape + "function look(this b: Box, v: Readonly<Node>): int32 { return v.n; }\nconst w = spawn(() => { const c: Ctx2 = { box: new Box() }; const k = c.box.look(RALIAS); const h = new Holder(); h.f = c.box.f; return k; });", "uses module-level 'RALIAS'") == 1;
}

const curKept = "struct CurKept { host: Host; t: Cursor<Readonly<Node>>; }\nstruct GenKept<T> { v: T; t: Cursor<Readonly<Node>>; }\n";

test "readonlyReturn: a module const stored into a Cursor field of an object literal takes no count, while a Readonly field stays a counted store, refused only for a mortal const" {
	assert errors(hostShape + curKept + "function keep(host: Host, t: Readonly<Node>): CurKept { return { host: host, t: t }; }\n" + inTask + "return keep(ctx.db, ROOT).t!.n; });", "stores") == 0;
	assert errors(hostShape + curKept + inTask + "const k: CurKept = { host: ctx.db, t: ROOT }; return k.t!.n; });", "stores") == 0;
	assert errors(hostShape + curKept + "function keep<T>(v: T, t: Readonly<Node>): GenKept<T> { return { v: v, t: t }; }\n" + inTask + "return keep(1, ROOT).t!.n; });", "stores") == 0;
	assert errors(hostShape + curKept + inTask + "const k: Kept = { host: ctx.db, t: ROOT }; return k.t.n; });", "stores the module const 'ROOT' into the field 't' of an object literal") == 0;
	assert errors(hostShape + curKept + inTask + "const k: Kept = { host: ctx.db, t: RALIAS }; return k.t.n; });", "uses module-level 'RALIAS'") == 1;
	const byValue = "struct SRow { n: int32; f: Sendable<(k: int32) => int32>; }\nconst SR: Readonly<SRow> = { n: 1, f: (k: int32): int32 => k };\nconst SRBASE: SRow = { n: 1, f: (k: int32): int32 => k };\nconst SRA: Readonly<SRow> = SRBASE;\nstruct SKept { s: Cursor<Readonly<SRow>>; }\n";
	assert errors(hostShape + byValue + inTask + "const k: SKept = { s: SR }; return k.s!.n; });", "stores the module const 'SR' into the field 's' of an object literal") == 0;
	assert errors(hostShape + byValue + inTask + "const k: SKept = { s: SRA }; return k.s!.n; });", "uses module-level 'SRA'") == 1;
}

const podShapes = "struct Pod { name: string; base: int32; }\nstruct GPod<T> { name: string; base: int32; v: T; }\nstruct Wrap<T> { inner: GPod<T>; }\nclass Cell { n: int32 = 0; }\n";
const moduleRule = "module state crosses threads only as";

test "readonlyReturn: a module const of a generic struct instance holding only values crosses threads as a value, as its non-generic twin does" {
	assert errors(podShapes + "const P: Readonly<Pod> = { name: \"p\", base: 1 };\nconst w = spawn((): int32 => P.base);", moduleRule) == 0;
	assert errors(podShapes + "const P: Readonly<GPod<int32>> = { name: \"p\", base: 1, v: 2 };\nconst w = spawn((): int32 => P.base + P.v);", moduleRule) == 0;
	assert errors(podShapes + "const P: Readonly<Wrap<string>> = { inner: { name: \"p\", base: 1, v: \"x\" } };\nconst w = spawn((): int32 => P.inner.base);", moduleRule) == 0;
	assert errors(podShapes + "let P: GPod<int32> = { name: \"p\", base: 1, v: 2 };\nconst w = spawn((): int32 => P.base);", moduleRule) == 1;
	assert errors(podShapes + "let P: GPod<Cell> = { name: \"p\", base: 1, v: new Cell() };\nconst w = spawn((): int32 => P.base);", moduleRule) == 1;
}
