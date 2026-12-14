import { compileToCWithStd, compileProjectToJSWithStd } from "../helpers";

test "value storage writes require a mutable root through every access path" {
	const writes = ["s.a = 2;", "s.inner.v = 3;", "s.xs[0] = 4;", "k = 2;", "limit = 2;", "take(s);", "s.a += 1;", "k++;"];
	for (const binding of ["const", "let"]) {
		for (const body of writes) {
			const result = compileToCWithStd(`
struct Inner { v: int32; }
struct State { a: int32; inner: Inner; xs: int32[3]; }
function take(ref s: State): void { s.a = 1; }
${binding} limit: int32 = 1;
function run(): void {
	${binding} s: State = { a: 1, inner: { v: 1 }, xs: [1, 2, 3] };
	${binding} k: int32 = 1;
	${body}
	console.log(s.a, k, limit);
}
run();
`);
			assert result.ok == (binding == "let"), binding + ": " + body;
		}
	}
}

test "a const Vec<T> is refused on a user this ref arr: Vec<T> receiver, a let Vec<T> and a field are not" {
	const head = "struct Bag { items: Vec<int32>; }\nfunction grow(this ref arr: Vec<int32>): void { arr.push(1); }\n";
	for (const body of ["const v: Vec<int32> = [1]; v.grow();", "const bag: Bag = { items: [] }; bag.items.grow();"]) {
		const source = head + `function run(): void { ${body} } run();`;
		const c = compileToCWithStd(source);
		const js = compileProjectToJSWithStd([{ entryPath: "test/mutator.ms", entrySource: source }], "test/mutator.ms");
		assert !c.ok && c.error.contains("is const (use 'let')"), body;
		assert js.startsWith("ERROR:") && js.contains("is const (use 'let')"), body;
	}
	const legal = head + "function run(): void { let v: Vec<int32> = [1]; v.grow(); let bag: Bag = { items: [] }; bag.items.grow(); } run();";
	const c = compileToCWithStd(legal);
	assert c.ok, c.ok ? "" : c.error;
}

test "a mutating array method writes the value storage of its receiver" {
	const head = "struct Bag { items: Vec<int32>; shared: int32[]; }\nclass Box { items: Vec<int32> = []; }\ntype Loose = { items: Vec<int32> };\n";
	const refused = [
		"const v: Vec<int32> = [1]; v.push(2);",
		"const bag: Bag = { items: [], shared: [] }; bag.items.push(1);",
		"const rows: Vec<Vec<int32>> = [[1]]; rows[0].pop();",
		"function grow<T>(x: T): int32 { const v: Vec<T> = [x]; v.push(x); return v.length; } grow(1);",
	];
	for (const body of refused) {
		const source = head + `function run(): void { ${body} } run();`;
		const c = compileToCWithStd(source);
		const js = compileProjectToJSWithStd([{ entryPath: "test/mutator.ms", entrySource: source }], "test/mutator.ms");
		assert !c.ok && c.error.contains("is const (use 'let')"), body;
		assert js.startsWith("ERROR:") && js.contains("is const (use 'let')"), body;
	}
	const legal = head + `function run(): void {
	let v: Vec<int32> = [1]; v.push(2);
	const a: int32[] = [1]; a.push(2);
	const bag: Bag = { items: [], shared: [] }; bag.shared.push(3);
	const box = new Box(); box.items.push(4);
	const loose: Loose = { items: [] }; loose.items.push(5);
	const byKey = new HashMap<string, int32[]>(); byKey.set("k", [1]);
	const bucket = byKey.get("k"); if (bucket != null) bucket.push(6);
	console.log(v.length, a.length, bag.shared[0], box.items[0], loose.items[0], byKey.get("k")!.length);
} run();`;
	const c = compileToCWithStd(legal);
	assert c.ok, c.ok ? "" : c.error;
	const js = compileProjectToJSWithStd([{ entryPath: "test/mutator.ms", entrySource: legal }], "test/mutator.ms");
	assert !js.startsWith("ERROR:"), js;
}

test "an array receiver declared Span<T> writes the value storage it is called on, Vec<T> only reads it" {
	const head = "struct Bag { items: Vec<int32>; }\nclass C { n: int32 = 1; }\nfunction zero(this arr: Span<int32>): void { arr[0] = 0; }\nfunction firstOf<T>(this arr: Vec<T>): T { return arr[0]; }\n";
	const refused = [
		"const v: Vec<int32> = [1, 2]; v.zero();",
		"const bag: Bag = { items: [1] }; bag.items.zero();",
		"const rows: Vec<Vec<int32>> = [[1]]; rows[0].zero();",
	];
	for (const body of refused) {
		const source = head + `function run(): void { ${body} } run();`;
		const c = compileToCWithStd(source);
		const js = compileProjectToJSWithStd([{ entryPath: "test/receiver.ms", entrySource: source }], "test/receiver.ms");
		assert !c.ok && c.error.contains("cannot view") && c.error.contains("as a writable Span") && c.error.contains("is const (use 'let')"), body;
		assert js.startsWith("ERROR:") && js.contains("is const (use 'let')"), body;
	}
	const param = head + "function relay(v: Vec<int32>): void { v.zero(); }";
	const cp = compileToCWithStd(param);
	assert !cp.ok && cp.error.contains("value parameters are read-only views"), cp.ok ? "accepted" : cp.error;
	const legal = head + `function run(): void {
	let w: Vec<int32> = [1, 2]; w.zero();
	const shared: int32[] = [3, 4]; shared.zero();
	const v: Vec<int32> = [5, 6];
	const cs: Vec<C> = [new C()]; cs.firstOf().n = 7;
	const words: Vec<string> = ["a", "b"];
	console.log(w[0], shared[0], v.firstOf(), shared.firstOf(), cs[0].n, v.indexOf(6), v.includes(5), v.join(","),
		v.slice(1).length, v.at(0), v.concat([7]).length, v.map((x: int32, i: number): int32 => x + 1)[0], words.join("-"));
} run();`;
	const c = compileToCWithStd(legal);
	assert c.ok, c.ok ? "" : c.error;
	const js = compileProjectToJSWithStd([{ entryPath: "test/receiver.ms", entrySource: legal }], "test/receiver.ms");
	assert !js.startsWith("ERROR:"), js;
}

test "a value Vec<T> is refused where the receiver is a heap T[] written in MetaScript" {
	const head = "struct Bag { items: Vec<int32>; }\nclass Keeper { a: int32[]; constructor(a: int32[]) { this.a = a; } }\nfunction zero(this arr: int32[]): void { arr[0] = 0; }\nfunction keep(this arr: int32[]): Keeper { return new Keeper(arr); }\nfunction keepAll<T>(this arr: T[]): T[] { return arr; }\nfunction* valuesOf<T>(this arr: T[]): Iterator<T> { for (let i = 0; i < arr.length; i += 1) yield arr[i]; }\n";
	const refused = [
		"let v: Vec<int32> = [1, 2]; v.zero();",
		"let bag: Bag = { items: [1] }; bag.items.zero();",
		"let v: Vec<int32> = [1, 2]; v.keep();",
		"let bag: Bag = { items: [1] }; bag.items.keep();",
		"let v: Vec<int32> = [1, 2]; v.keepAll();",
		"let v: Vec<int32> = [1, 2]; for (const x of v.valuesOf()) console.log(x);",
	];
	for (const body of refused) {
		const source = head + `function run(): void { ${body} } run();`;
		const c = compileToCWithStd(source);
		const js = compileProjectToJSWithStd([{ entryPath: "test/receiver.ms", entrySource: source }], "test/receiver.ms");
		assert !c.ok && c.error.contains("' takes a heap array receiver (") && c.error.contains("cannot take the value Vec<int32>") && c.error.contains("'this arr: Vec<T>' to read") && c.error.contains("'this arr: Span<T>' to write elements") && c.error.contains("'this ref arr: Vec<T>' to resize"), body;
		assert js.startsWith("ERROR:") && js.contains("takes a heap array receiver"), body;
	}
	const legal = head + "function run(): void { const shared: int32[] = [3, 4]; shared.zero(); shared.keep(); shared.keepAll(); for (const x of shared.valuesOf()) console.log(x); } run();";
	const c = compileToCWithStd(legal);
	assert c.ok, c.ok ? "" : c.error;
	const js = compileProjectToJSWithStd([{ entryPath: "test/receiver.ms", entrySource: legal }], "test/receiver.ms");
	assert !js.startsWith("ERROR:"), js;
}


test "a ref array receiver is the write a ref argument is, through every field path of a const" {
	const head = "struct Inner { columns: Vec<string>; n: int32; }\nstruct Account { name: string; columns: Vec<string>; inner: Inner; }\nclass Box { items: Vec<string> = []; }\nfunction grow(this ref v: Vec<string>): void { v.push(\"x\"); }\nfunction bump(this ref i: Inner): void { i.n = i.n + 1; }\nconst accounts: Account = { name: \"a\", columns: [\"id\"], inner: { columns: [\"id\"], n: 1 } };\n";
	const refused = [
		"accounts.columns.grow();",
		"accounts.inner.columns.grow();",
		"accounts.inner.bump();",
		"const cols: Vec<string> = [\"id\"]; cols.grow();",
	];
	for (const body of refused) {
		const source = head + `function run(): void { ${body} } run();`;
		const c = compileToCWithStd(source);
		const js = compileProjectToJSWithStd([{ entryPath: "test/receiver.ms", entrySource: source }], "test/receiver.ms");
		assert !c.ok && c.error.contains("to a 'ref' parameter") && c.error.contains("is const (use 'let')"), body;
		assert js.startsWith("ERROR:") && js.contains("is const (use 'let')"), body;
	}
	const ro = head + "function f(r: Readonly<Account>): void { r.columns.grow(); }";
	const cr = compileToCWithStd(ro);
	assert !cr.ok && cr.error.contains("a read-only view never converts back to the mutable type"), cr.ok ? "accepted" : cr.error;
	const legal = head + `function run(): void {
	let mine: Account = { name: "b", columns: ["id"], inner: { columns: [], n: 1 } };
	mine.columns.grow(); mine.inner.columns.grow(); mine.inner.bump();
	const box = new Box(); box.items.grow();
	console.log(mine.columns.length, mine.inner.columns.length, mine.inner.n, box.items.length);
} run();`;
	const c = compileToCWithStd(legal);
	assert c.ok, c.ok ? "" : c.error;
	const js = compileProjectToJSWithStd([{ entryPath: "test/receiver.ms", entrySource: legal }], "test/receiver.ms");
	assert !js.startsWith("ERROR:"), js;
}

test "a ref receiver or a value Vec mutated in place must name a place, not a copy of one" {
	const head = "struct Inner { columns: Vec<string>; n: int32; }\nfunction grow(this ref v: Vec<string>): void { v.push(\"x\"); }\nfunction bump(this ref i: Inner): void { i.n = i.n + 1; }\nfunction mk(): Vec<string> { return []; }\nfunction mkI(): Inner { return { columns: [], n: 0 }; }\n";
	const refused = [
		"let f = true; let v: Vec<string> = []; let o: Vec<string> = []; (f ? v : o).grow();",
		"mk().grow();",
		"mk()!.grow();",
		"let f = true; let s: Inner = mkI(); let o: Inner = mkI(); (f ? s : o).bump();",
		"let f = true; let s: Inner = mkI(); let o: Inner = mkI(); (f ? s : o)!.bump();",
		"mkI().bump();",
		"(mkI() as Inner).bump();",
		"let f = true; let v: Vec<string> = []; let o: Vec<string> = []; (f ? v : o).push(\"x\");",
		"let f = true; let s: Inner = mkI(); let o: Inner = mkI(); (f ? s : o).columns.push(\"x\");",
		"let s: Inner | null = mkI(); let o: Inner = mkI(); (s ?? o).columns.push(\"x\");",
	];
	for (const body of refused) {
		const source = head + `function run(): void { ${body} } run();`;
		const c = compileToCWithStd(source);
		const js = compileProjectToJSWithStd([{ entryPath: "test/receiver.ms", entrySource: source }], "test/receiver.ms");
		assert !c.ok && (c.error.contains("parameter requires a variable") || c.error.contains("would be lost")), body;
		assert js.startsWith("ERROR:"), body;
	}
	const legal = head + `function run(): void {
	let v: Vec<string> = []; v.grow(); (v).grow();
	let s: Inner = mkI(); s.bump(); s.columns.grow();
	const sorted = mk().concat(["b", "a"]).sort();
	console.log(v.length, s.n, s.columns.length, sorted.length);
} run();`;
	const c = compileToCWithStd(legal);
	assert c.ok, c.ok ? "" : c.error;
	const js = compileProjectToJSWithStd([{ entryPath: "test/receiver.ms", entrySource: legal }], "test/receiver.ms");
	assert !js.startsWith("ERROR:"), js;
}

test "a non-null assertion or a cast to the operand's own type names the operand's place" {
	const head = "struct Inner { columns: Vec<string>; n: int32; }\nstruct Pair { inner: Inner2; }\nstruct Inner2 { n: int32; }\nclass Cell { n: int32 = 0; }\nclass Sub extends Cell { m: int32 = 0; }\nclass Keep { c: Cell = new Cell(); s: Sub = new Sub(); m: Inner | null = null; }\n"
		+ "function grow(this ref v: Vec<string>): void { v.push(\"x\"); }\nfunction bump(this ref i: Inner): void { i.n = i.n + 1; }\nfunction bumpArg(ref i: Inner): void { i.n = i.n + 1; }\nfunction heal(this ref i: Inner2): void { i.n = 5; }\nfunction inc(ref x: int32): void { x = x + 1; }\nfunction inc64(ref x: int64): void { x = x + 1; }\nfunction reset(out i: Inner): void { i = { columns: [], n: 7 }; }\nfunction mkI(): Inner { return { columns: [], n: 0 }; }\n";
	const legal = head + `function run(): void {
	let v: Vec<string> = []; v!.grow(); (v as Vec<string>).grow(); v!!.grow(); v!.push("x"); (v as Vec<string>).push("x");
	let s: Inner = mkI(); s!.bump(); (s as Inner).bump(); bumpArg(s!); bumpArg(s as Inner); s.columns!.grow(); s!.n = 5; (s as Inner).n += 1; s!.n++; reset(out s!);
	let c: int32 = 0; inc(c!); inc(c as int32); c! += 2; c!++;
	v! = ["a"]; (v as Vec<string>) = ["b"];
	let n: Vec<string> | null = []; n!.grow(); n!.push("x"); n! = ["c"];
	let ns: Inner | null = mkI(); ns!.bump(); bumpArg(ns!); ns!.n = 5; ns! = mkI();
	const k = new Keep(); k.m = mkI(); k.m!.bump(); bumpArg(k.m!);
	console.log(v.length, s.n, c, n!.length, ns!.n, k.m!.n);
} run();`;
	const c = compileToCWithStd(legal);
	assert c.ok, c.ok ? "" : c.error;
	const js = compileProjectToJSWithStd([{ entryPath: "test/place.ms", entrySource: legal }], "test/place.ms");
	assert !js.startsWith("ERROR:"), js;
	const refused: string[][] = [
		["const k: Vec<string> = []; k!.grow();", "'k' is const"],
		["const k: Vec<string> = []; (k as Vec<string>).push(\"x\");", "'k' is const"],
		["const k: Inner = mkI(); bumpArg(k!);", "'k' is const"],
		["const k: Inner = mkI(); (k as Inner).n = 2;", "'k' is const"],
		["let c: int32 = 0; inc64(c as int64);", "parameter requires a variable"],
		["let c: int32 = 0; (c as int64) += 1;", "cannot be assigned to"],
		["let n: Vec<string> | null = []; n! = null;", ""],
		["mkI().n++;", "cannot be assigned to"],
		["let c: int32 = 0; (c as int64)++;", "cannot be assigned to"],
		["const h: Arc<Pair> = new Arc({ inner: { n: 2 } }); (h.inner as Inner2).n = 3;", "SHARE is immutable"],
		["const h: Arc<Pair> = new Arc({ inner: { n: 2 } }); h.inner!.heal();", "SHARE is immutable"],
		["let cs: Inner[] = [mkI()]; for (const e of cs) { e!.bump(); }", "value-type loop variable"],
	];
	for (const row of refused) {
		const source = head + `function run(): void { ${row[0]} } run();`;
		const rc = compileToCWithStd(source);
		const rjs = compileProjectToJSWithStd([{ entryPath: "test/place.ms", entrySource: source }], "test/place.ms");
		assert !rc.ok && rc.error.contains(row[1]), row[0] + " -> " + (rc.ok ? "accepted" : rc.error);
		assert rjs.startsWith("ERROR:") && rjs.contains(row[1]), row[0];
	}
	const views: string[][] = [
		["function f(b: Borrow<Keep>): void { b.c!.n = 1; }", "read-only Borrow<T> view"],
		["function f(b: Borrow<Keep>): void { (b.s as Cell).n = 1; }", "read-only Borrow<T> view"],
		["function f(b: Borrow<Keep>): void { b.m!.bump(); }", "read-only Borrow<T> view"],
		["function f(r: Readonly<Keep>): void { r.m!.bump(); }", "a read-only view never converts back"],
		["function f(p: Inner): void { p!.bump(); }", "value-type parameter"],
		["function f(p: Inner): void { bumpArg(p as Inner); }", "value-type parameter"],
	];
	for (const row of views) {
		const source = head + row[0];
		const rc = compileToCWithStd(source);
		const rjs = compileProjectToJSWithStd([{ entryPath: "test/place.ms", entrySource: source }], "test/place.ms");
		assert !rc.ok && rc.error.contains(row[1]), row[0] + " -> " + (rc.ok ? "accepted" : rc.error);
		assert rjs.startsWith("ERROR:") && rjs.contains(row[1]), row[0];
	}
}

test "a read-only array view refuses a receiver declared T[] or Span<T>" {
	const head = "function zero(this arr: int32[]): void { arr[0] = 0; }\nfunction setFirst(this s: Span<int32>, x: int32): void { s[0] = x; }\nfunction firstOf<T>(this arr: Vec<T>): T { return arr[0]; }\n";
	const refused = [
		"const r: Readonly<int32[]> = [1, 2]; r.zero();",
		"const r: Readonly<int32[]> = [1, 2]; r.push(3);",
		"let t: int32[2] = [1, 2]; const rs: Readonly<Span<int32>> = t; rs.setFirst(5);",
		"const items: int32[] = [1]; const f = spawn(() => { items.zero(); return 0; }); await f;",
	];
	for (const body of refused) {
		const source = head + `async function run(): Promise<void> { ${body} } run();`;
		const c = compileToCWithStd(source);
		const js = compileProjectToJSWithStd([{ entryPath: "test/receiver.ms", entrySource: source }], "test/receiver.ms");
		assert !c.ok && c.error.contains("mutates its receiver") && c.error.contains("is a read-only view (PARALOCK E24)"), body;
		assert js.startsWith("ERROR:") && js.contains("mutates its receiver"), body;
	}
	const legal = head + `function run(): void {
	const r: Readonly<int32[]> = [1, 2];
	console.log(r.firstOf(), r.indexOf(2), r.join(","), r.slice(0).length, r.at(1));
} run();`;
	const c = compileToCWithStd(legal);
	assert c.ok, c.ok ? "" : c.error;
	const js = compileProjectToJSWithStd([{ entryPath: "test/receiver.ms", entrySource: legal }], "test/receiver.ms");
	assert !js.startsWith("ERROR:"), js;
}

test "a read-only Map view refuses its mutators and a write through any value it reads" {
	const head = "class Tally { n: int32 = 0; }\n";
	const refused = [
		["m.set(\"k\", new Tally());", "cannot call 'set'"],
		["m.delete(\"k\");", "cannot call 'delete'"],
		["m.clear();", "cannot call 'clear'"],
		["const t = m.get(\"k\"); if (t != null) t.n = 1;", "cannot write through Readonly<Tally>"],
		["for (const t of m.values()) t.n = 1;", "cannot write through Readonly<Tally>"],
		["for (const [k, t] of m) t.n = 1;", "cannot write through Readonly<Tally>"],
		["m.forEach((t: Readonly<Tally>, k: string) => { t.n = 1; });", "cannot write through Readonly<Tally>"],
	];
	for (const [body, message] of refused) {
		const source = head + `function run(m: Readonly<Map<string, Tally>>): void { ${body} }\nrun(new Map<string, Tally>());`;
		const c = compileToCWithStd(source);
		const js = compileProjectToJSWithStd([{ entryPath: "test/mapView.ms", entrySource: source }], "test/mapView.ms");
		assert !c.ok && c.error.contains(message) && c.error.contains("PARALOCK E24"), body + ": " + (c.ok ? "accepted" : c.error);
		assert js.startsWith("ERROR:") && js.contains(message), body + ": " + js;
	}
	const writable = head + `function run(m: Map<string, Tally>): void {
	const t = m.get("k");
	if (t != null) t.n = 1;
	for (const v of m.values()) v.n = 2;
	for (const [k, v] of m) v.n = 3;
	m.forEach((v: Tally, k: string) => { v.n = 4; });
}
run(new Map<string, Tally>());`;
	const c = compileToCWithStd(writable);
	assert c.ok, c.ok ? "" : c.error;
	const js = compileProjectToJSWithStd([{ entryPath: "test/mapView.ms", entrySource: writable }], "test/mapView.ms");
	assert !js.startsWith("ERROR:"), js;
}

test "a getter reads through a read-only view only while its body leaves the receiver alone" {
	const head = `class Tally {
	n: int32 = 0;
	cache: int32 = 0;
	items: int32[] = [1];
	bump(): void { this.n += 1; }
	get lazy(): int32 { if (this.cache == 0) this.cache = 7; return this.cache; }
	get viaHelper(): int32 { this.bump(); return this.n; }
	get grows(): int32 { this.items.push(2); return this.items.length; }
	get viaAlias(): int32 { const xs = this.items; xs[0] = 5; return xs.length; }
	get viaGetter(): int32 { return this.lazy + 1; }
	get list(): int32[] { return this.items; }
	get size(): int32 { return this.items.length; }
	get first(): int32 { return this.items[0]; }
}
class Counted extends Tally { get size(): int32 { this.n += 1; return this.n; } }
struct Pair { items: int32[]; get grows(): int32 { this.items.push(1); return this.items.length; } }
`;
	const refused = [
		["t.lazy", "cannot read 'lazy' through Readonly<Tally>, a read-only view: its getter writes 'this.cache'"],
		["t.viaHelper", "its getter calls 'bump', whose receiver is not read-only"],
		["t.grows", "its getter calls 'push', whose receiver is not read-only"],
		["t.viaAlias", "its getter writes 'xs[…]'"],
		["t.viaGetter", "its getter reads 'lazy'"],
		["t.size", "its getter as overridden in 'Counted' writes 'this.n'"],
		["p.grows", "cannot read 'grows' through Readonly<Pair>, a read-only view: its getter calls 'push', whose receiver is not read-only"],
		["t.list.push(3)", "'push' mutates its receiver, and Readonly<int32[]> is a read-only view"],
	];
	for (const [read, message] of refused) {
		const source = head + `function run(t: Readonly<Tally>, p: Readonly<Pair>): void { console.log(${read}); }\nrun(new Tally(), { items: [1] });`;
		const c = compileToCWithStd(source);
		const js = compileProjectToJSWithStd([{ entryPath: "test/getterView.ms", entrySource: source }], "test/getterView.ms");
		assert !c.ok && c.error.contains(message) && c.error.contains("PARALOCK E24"), read + ": " + (c.ok ? "accepted" : c.error);
		assert js.startsWith("ERROR:") && js.contains(message), read + ": " + js;
	}
	const spawned = (read: string): string => head + `async function go(): Promise<void> { const t = new Tally(); const f = spawn(() => ${read}); console.log(await f); }\ngo();`;
	const lazyInSpawn = compileToCWithStd(spawned("t.lazy"));
	assert !lazyInSpawn.ok && lazyInSpawn.error.contains("cannot read 'lazy' through Readonly<Tally>"), lazyInSpawn.ok ? "accepted" : lazyInSpawn.error;
	const firstInSpawn = compileToCWithStd(spawned("t.first"));
	assert firstInSpawn.ok, firstInSpawn.ok ? "" : firstInSpawn.error;
	const writable = head + `function run(t: Tally): void { console.log(t.lazy, t.viaHelper, t.grows, t.viaAlias, t.viaGetter, t.size); t.list.push(3); }\nrun(new Tally());`;
	const c = compileToCWithStd(writable);
	assert c.ok, c.ok ? "" : c.error;
	const js = compileProjectToJSWithStd([{ entryPath: "test/getterView.ms", entrySource: writable }], "test/getterView.ms");
	assert !js.startsWith("ERROR:"), js;
}

test "a writable Span over a value container writes that container" {
	const head = "type Row = int32[2];\nstruct Holder { t: int32[4]; }\nfunction poke(s: Span<int32>, i: int32): void { s[i] = 42; }\nfunction peek(s: Readonly<Span<int32>>, i: int32): int32 { return s[i]; }\nfunction setFirst(this s: Span<int32>, x: int32): void { s[0] = x; }\nconst MODT: int32[4] = [3, 5, 7, 9];\n";
	const refused = [
		"const t: int32[4] = [1, 2, 3, 4]; poke(t, 1);",
		"poke(MODT, 1);",
		"const v: Vec<int32> = [1, 2]; poke(v, 0);",
		"const h: Holder = { t: [1, 2, 3, 4] }; poke(h.t, 0);",
		"const g: Row[2] = [[1, 2], [3, 4]]; poke(g[1], 0);",
		"const t: int32[4] = [1, 2, 3, 4]; poke(t[1..3], 0);",
		"const t: int32[4] = [1, 2, 3, 4]; t.setFirst(5);",
		"const t: int32[4] = [1, 2, 3, 4]; const w: Span<int32> = t; w[0] = 1;",
		"const t: int32[4] = [1, 2, 3, 4]; let w: Span<int32> = t[0..1]; w = t;",
	];
	for (const body of refused) {
		const source = head + `function run(): void { ${body} } run();`;
		const c = compileToCWithStd(source);
		const js = compileProjectToJSWithStd([{ entryPath: "test/view.ms", entrySource: source }], "test/view.ms");
		assert !c.ok && c.error.contains("is const (use 'let')"), body;
		assert js.startsWith("ERROR:") && js.contains("is const (use 'let')"), body;
	}
	const param = head + "function relay(v: Vec<int32>): void { poke(v, 0); }";
	const cp = compileToCWithStd(param);
	assert !cp.ok && cp.error.contains("value parameters are read-only views"), cp.ok ? "accepted" : cp.error;
	const legal = head + `function relay(s: Span<int32>): void { poke(s, 0); poke(s[1..2], 0); }
function run(): void {
	let t: int32[4] = [1, 2, 3, 4]; poke(t, 1); relay(t); t.setFirst(5);
	const c: int32[4] = [9, 8, 7, 6]; const r: Readonly<Span<int32>> = c;
	const a: int32[] = [1, 2]; poke(a, 0);
	console.log(t[0], t[1], peek(c, 2), peek(MODT, 3), r[1], a[0]);
} run();`;
	const c = compileToCWithStd(legal);
	assert c.ok, c.ok ? "" : c.error;
	const js = compileProjectToJSWithStd([{ entryPath: "test/view.ms", entrySource: legal }], "test/view.ms");
	assert !js.startsWith("ERROR:"), js;
}

test "a cast to a writable Span is refused where the const rule keeps the storage unwritable" {
	const head = "struct Holder { t: int32[4]; }\nconst MODT: int32[4] = [3, 5, 7, 9];\nfunction peek(s: Readonly<Span<int32>>, i: int32): int32 { return s[i]; }\n";
	const refused = [
		"const t: int32[4] = [1, 2, 3, 4]; (t as Span<int32>)[0] = 9;",
		"(MODT as Span<int32>)[0] = 9;",
		"const v: Vec<int32> = [1, 2]; (v as Span<int32>)[0] = 9;",
		"const h: Holder = { t: [1, 2, 3, 4] }; (h.t as Span<int32>)[0] = 9;",
		"const t: int32[4] = [1, 2, 3, 4]; const w = t as Span<int32>; console.log(w[0]);",
	];
	for (const body of refused) {
		const source = head + `function run(): void { ${body} } run();`;
		const c = compileToCWithStd(source);
		const js = compileProjectToJSWithStd([{ entryPath: "test/cast.ms", entrySource: source }], "test/cast.ms");
		assert !c.ok && c.error.contains("as a writable Span") && c.error.contains("is const (use 'let')"), c.ok ? body : c.error;
		assert js.startsWith("ERROR:") && js.contains("is const (use 'let')"), body + ": " + js.slice(0, 200);
	}
	const throughPtr = head + "function run(): void { const t: int32[4] = [1, 2, 3, 4]; ((t as Span<int32>) as Ptr<int32>)[0] = 9; } run();";
	const cp = compileToCWithStd(throughPtr);
	assert !cp.ok && cp.error.contains("is const (use 'let')"), cp.ok ? "accepted" : cp.error;
	for (const param of ["t: Readonly<int32[4]>", "t: int32[4]"]) {
		const source = head + `function poke(${param}): void { (t as Span<int32>)[0] = 9; }`;
		const c = compileToCWithStd(source);
		assert !c.ok && c.error.contains("value parameters are read-only views"), c.ok ? param : c.error;
	}
	const legal = head + `function fill(dst: Span<int32>): void { (dst as Span<int32>)[0] = 6; }
function grow(ref h: Holder): void { (h.t as Span<int32>)[1] = 4; }
function run(): void {
	let t: int32[4] = [1, 2, 3, 4]; (t as Span<int32>)[0] = 9; fill(t);
	const c: int32[4] = [9, 8, 7, 6]; const r = c as Readonly<Span<int32>>;
	const a: int32[] = [1, 2]; (a as Span<int32>)[0] = 5;
	let h: Holder = { t: [1, 2, 3, 4] }; grow(h);
	console.log(t[0], r[1], peek(MODT as Readonly<Span<int32>>, 3), a[0], h.t[1]);
} run();`;
	const c = compileToCWithStd(legal);
	assert c.ok, c.ok ? "" : c.error;
	const js = compileProjectToJSWithStd([{ entryPath: "test/cast.ms", entrySource: legal }], "test/cast.ms");
	assert !js.startsWith("ERROR:"), js;
}

test "a slice bound by inference over storage the const rule keeps unwritable is a read-only view" {
	const head = "struct Doc { bytes: Vec<int32>; }\nconst MODD: Doc = { bytes: [3, 5] };\nfunction poke(s: Span<int32>): void { s[0] = 42; }\nfunction peek(s: Readonly<Span<int32>>): int32 { return s[0]; }\n";
	const refused = [
		"const v: Vec<int32> = [1, 2]; const w = v[0..2]; w[0] = 9;",
		"const w = MODD.bytes[0..2]; w[0] = 9;",
		"const w = MODD.bytes[0..2]; const x = w[0..1]; x[0] = 9;",
		"const v: Vec<int32> = [1, 2]; const w = v[0..2]; poke(w);",
		"const w = MODD.bytes[0..2]; const p = w as Ptr<int32>; p[0] = 7;",
		"const t: int32[4] = [1, 2, 3, 4]; t[1..3][0] = 7;",
	];
	for (const body of refused) {
		const source = head + `function run(): void { ${body} } run();`;
		const c = compileToCWithStd(source);
		const js = compileProjectToJSWithStd([{ entryPath: "test/slice.ms", entrySource: source }], "test/slice.ms");
		assert !c.ok && c.error.contains("Readonly<"), c.ok ? body : c.error;
		assert js.startsWith("ERROR:") && js.contains("Readonly<"), body;
	}
	const param = head + "function relay(v: Vec<int32>): void { const w = v[0..1]; w[0] = 1; }";
	const cp = compileToCWithStd(param);
	assert !cp.ok && cp.error.contains("Readonly<"), cp.ok ? "accepted" : cp.error;
	const task = head + "function w(): int32 { const v = MODD.bytes[0..2]; v[0] = 7; return 1; }\nconst h = spawn(() => w());\nconsole.log(await h);";
	const ct = compileToCWithStd(task);
	assert !ct.ok && ct.error.contains("Readonly<"), ct.ok ? "accepted" : ct.error;
	const legal = head + `function run(): void {
	let t: Vec<int32> = [1, 2]; const w = t[0..2]; w[0] = 7; poke(t[0..1]);
	const c: Vec<int32> = [9, 8]; const r = c[0..2];
	const m = MODD.bytes[0..2];
	console.log(t[0], peek(r), r[1], m[1], peek(m[1..2]));
} run();
function read(): int32 { const v = MODD.bytes[0..2]; return v[0] + v[1]; }
const h = spawn(() => read());
console.log(await h);`;
	const c = compileToCWithStd(legal);
	assert c.ok, c.ok ? "" : c.error;
	const js = compileProjectToJSWithStd([{ entryPath: "test/slice.ms", entrySource: legal }], "test/slice.ms");
	assert !js.startsWith("ERROR:"), js;
}

test "a string reaches only a read-only Span, its slices too" {
	const head = "function poke(s: Span<char>): void { s[0] = 65 as char; }\nfunction setFirst(this s: Span<char>): void { s[0] = 66 as char; }\nfunction count<T>(s: Span<T>): int32 { return s.length as int32; }\nfunction title(): string { return \"abc\"; }\n";
	const refused = [
		"const lit = \"hello\"; poke(lit);",
		"let built = \"x\".repeat(3); poke(built);",
		"poke(title());",
		"const lit = \"hello\"; poke(lit[1..3]);",
		"const lit = \"hello\"; const w: Span<char> = lit;",
		"let built = \"x\".repeat(3); let w: Span<char> = built[0..1]; w = built;",
		"const lit = \"hello\"; lit.setFirst();",
		"const lit = \"hello\"; count(lit);",
		"const lit = \"hello\"; const mid = lit[1..3]; mid[0] = 65 as char;",
	];
	for (const body of refused) {
		const source = head + `function run(): void { ${body} } run();`;
		const c = compileToCWithStd(source);
		const js = compileProjectToJSWithStd([{ entryPath: "test/text.ms", entrySource: source }], "test/text.ms");
		assert !c.ok, body;
		assert js.startsWith("ERROR:"), body;
	}
	const legal = `function peek(s: Readonly<Span<char>>): int32 { return s[0] as int32; }
function size<T>(s: Readonly<Span<T>>): int32 { return s.length as int32; }
function firstOf(this s: Readonly<Span<char>>): int32 { return s[0] as int32; }
function run(): void {
	const lit = "hello";
	let built = "x".repeat(3);
	const r: Readonly<Span<char>> = built;
	const mid = lit[1..3];
	console.log(peek(lit), peek(built), peek(lit[1..2]), r.length, size(lit), lit.firstOf(), peek("raw"), mid[0]);
} run();`;
	const c = compileToCWithStd(legal);
	assert c.ok, c.ok ? "" : c.error;
	const js = compileProjectToJSWithStd([{ entryPath: "test/text.ms", entrySource: legal }], "test/text.ms");
	assert !js.startsWith("ERROR:"), js;
}

test "string byte views permit reads and detached writes but never mutable aliases" {
	const refused = [
		"const b = s.asBytes(); b[0] = 65;",
		"const b = s.asBytes(); b.push(66);",
		"const b: uint8[] = s.asBytes();",
		"const b: Span<uint8> = s.asBytes();",
		"function w(b: Span<uint8>): void {} w(s.asBytes());",
		"function view(t: string): Readonly<Span<uint8>> { return t.asBytes(); }",
		"class H { b: Readonly<uint8[]> = []; } const h = new H(); h.b = s.asBytes();",
		"const kept: Readonly<uint8[]>[] = []; kept.push(s.asBytes());",
		"function g(t: string): () => int32 { const v = t.asBytes(); return (): int32 => v[0] as int32; }",
	];
	for (const body of refused) {
		const source = `const s = "x".repeat(4); ${body}`;
		const c = compileToCWithStd(source);
		const js = compileProjectToJSWithStd([{ entryPath: "test/view.ms", entrySource: source }], "test/view.ms");
		assert !c.ok, body;
		assert js.startsWith("ERROR:"), body;
	}
	const source = `function run(): void { const s = "x".repeat(4); const view = s.asBytes(); const copy = view.slice(0, view.length); copy[0] = 65; copy.push(66); console.log(view[0], copy.asString()); } run();`;
	const c = compileToCWithStd(source);
	const js = compileProjectToJSWithStd([{ entryPath: "test/view.ms", entrySource: source }], "test/view.ms");
	assert c.ok, c.ok ? "" : c.error;
	assert !js.startsWith("ERROR:"), js;
}

test "a view borrows only from a path that outlives it and stays unchanged while it is read" {
	const refused = [
		"function f(): int32 { let v: Readonly<Span<uint8>> = \"\".asBytes(); { const s = \"ab\".repeat(2); v = s.asBytes(); } return v[0] as int32; }",
		"function f(): int32 { let v: Readonly<Span<uint8>> = \"\".asBytes(); let i = 0; while (i < 2) { const s = \"ab\".repeat(i + 1); v = s.asBytes(); i += 1; } return v.length as int32; }",
		"function f(): int32 { let s = \"ab\".repeat(2); const v = s.asBytes(); s = \"cd\".repeat(2); return v[0] as int32; }",
		"function f(): int32 { const a: uint8[] = [1, 2]; const v: Span<uint8> = a; a.push(3); return v[0] as int32; }",
		"function f(): int32 { const a: uint8[] = [1]; const v: Readonly<Span<uint8>> = a; let t: int32 = 0; for (let i = 0; i < 3; i += 1) { t += v[0] as int32; a.push(1); } return t; }",
		"function grow(a: uint8[]): void { a.push(1); } function f(): int32 { const a: uint8[] = [1, 2]; const v: Readonly<Span<uint8>> = a; grow(a); return v[0] as int32; }",
		"let buf: uint8[] = [1, 2]; function f(): int32 { const v: Span<uint8> = buf; return v[0] as int32; }",
		"class Holder { bytes: Span<int32>; constructor(b: Span<int32>) { this.bytes = b; } }",
		"function f(s: string): int32 { const vs: Readonly<Span<uint8>>[] = []; return vs.length as int32; }",
		"function f(vs: Span<uint8>[]): int32 { return vs.length as int32; }",

		"function f(ref n: int32): () => int32 { return (): int32 => n; }",
		"function fill(s: Span<uint8>): void { s[0] = 7; } function f(): void { const v: Vec<uint8> = new Array(2); fill(v); }",
		"function f(): void { const v: Vec<uint8> = new Array(2); const view: Span<uint8> = v; view[0] = 1; }",
		"function f(): int32 { const a: uint8[] = [1, 2]; const alias = a; const v: Readonly<Span<uint8>> = a; alias.push(9); return v[0] as int32; }",
		"function myAppend(this a: uint8[]): void { a.push(1); } function f(): int32 { const a: uint8[] = [1]; const v: Readonly<Span<uint8>> = a; a.myAppend(); return v[0] as int32; }",
		"function f(c: boolean): int32 { const a: uint8[] = [1]; const b: uint8[] = [2]; let v: Readonly<Span<uint8>> = a; if (c) { v = b; } a.push(3); return v[0] as int32; }",
		"function f(): int32 { const s = \"ab\".repeat(2); const v = s.asBytes(); { const t = s; console.log(t); } return v[0] as int32; }",
		"function f(): int32 { const a: uint8[] = [1]; let v: Readonly<Span<uint8>> = a; a.push(2); v = a; return v.length as int32; }",
		"function same(a: uint8[]): uint8[] { return a; } function f(): int32 { const a: uint8[] = [1]; const v: Readonly<Span<uint8>> = a; const b = same(a); b.push(2); return v[0] as int32; }",
		"function viewOf(a: uint8[], b: uint8[]): int32 { const v: Readonly<Span<uint8>> = a; b.push(1); return v[0] as int32; }",
		"function f(): int32 { const a: uint8[] = [1]; const grow = (): void => { a.push(1); }; const v: Readonly<Span<uint8>> = a; grow(); return v[0] as int32; }",
		"let keep: uint8[] = []; function growKeep(): void { keep.push(1); } function f(): int32 { const a: uint8[] = [1]; keep = a; const v: Readonly<Span<uint8>> = a; growKeep(); return v[0] as int32; }",
	];
	for (const body of refused) {
		const c = compileToCWithStd(body);
		const js = compileProjectToJSWithStd([{ entryPath: "test/borrow.ms", entrySource: body }], "test/borrow.ms");
		assert !c.ok, body;
		assert js.startsWith("ERROR:"), body;
	}
	const accepted = [
		"function f(text: string): int32 { const b = text.asBytes(); return b[0] as int32; }",
		"function f(): int32 { const s = \"ab\".repeat(2); const b = s.asBytes(); return b[1] as int32; }",
		"function f(): int32 { const a: uint8[] = [1, 2, 3]; const v: Span<uint8> = a; v[0] = 9; const n = a.length; return (v[0] as int32) + (n as int32); }",
		"function f(): int32 { const a: uint8[] = [1, 2]; const v: Readonly<Span<uint8>> = a; const x = v[0] as int32; a.push(3); return x; }",
		"function f(): int32 { const a: uint8[] = [1]; const v: Readonly<Span<uint8>> = a; const x = v[0] as int32; a.push(2); const w: Readonly<Span<uint8>> = a; return x + (w.length as int32); }",
		"function f(): int32 { const a: uint8[] = [1, 2]; const alias = a; const v: Readonly<Span<uint8>> = a; const n = alias.length; return (v[0] as int32) + (n as int32); }",
		"function f(): int32 { const s = \"ab\".repeat(2); const v = s.asBytes(); const i = s.indexOf(\"b\"); return (v[0] as int32) + (i as int32); }",
		"function f(): int32 { const s = \"ab\".repeat(2); const v = s.asBytes(); const x = v[0] as int32; const t = s; return x + (t.length as int32); }",
		"function copied(t: string): uint8[] { return [...t.asBytes()]; } function f(): int32 { const s = \"ab\".repeat(2); const v = s.asBytes(); const kept = copied(s); kept.push(1); return (v[0] as int32) + (kept.length as int32); }",
		"function g(ref n: int32, s: string): int32 { const v = s.asBytes(); n = v.length as int32; return v[0] as int32; }",
		"const text = \"abc\"; function f(): int32 { const b = text.asBytes(); return b[0] as int32; }",
		"function count(a: Readonly<uint8[]>): int32 { return a.length as int32; } function f(): int32 { const a: uint8[] = [1, 2]; const v: Readonly<Span<uint8>> = a; const n = count(a); return (v[0] as int32) + n; }",
		"function fill(s: Span<uint8>): void { s[0] = 7; } function f(): void { let v: Vec<uint8> = new Array(2); fill(v); }",
		"struct S { xs: uint8[]; } function f(s: S): int32 { const v: Readonly<Span<uint8>> = s.xs; return v[0] as int32; }",
		"function f(): int32 { const v: Readonly<Span<uint8>> = [5, 6]; return v[1] as int32; }",
		"function f(b: Span<uint8>): int32 { const w = b; return w.length as int32; }",
		"function f(): int32 { const a: uint8[] = [1]; const v: Readonly<Span<uint8>> = a; const x = v[0] as int32; const g = (): int32 => a.length as int32; return x + g(); }",
		"function count(a: Readonly<uint8[]>): int32 { return a.length as int32; } function f(a: uint8[]): int32 { const v: Readonly<Span<uint8>> = a; const n = count(a); return (v[0] as int32) + n; }",
		"const s = \"ab\"; const top = s.asBytes(); console.log(top[0]);",
		"function mk(): string { return \"ab\".repeat(2); } function f(): int32 { const v = mk().asBytes(); return v[0] as int32; }",
		"function f(t: string): () => int32 { const s = t; return (): int32 => { const v = s.asBytes(); return v[0] as int32; }; }",
		"struct Chunk { bytes: Readonly<Span<uint8>>; }",
		"struct TextWindow { chars: Readonly<Span<char>>; }",
		"function f(): int32 { const s = \"ab\".repeat(2); const v = s.asBytes(); const pair = [s, \"x\"]; return (v[0] as int32) + (pair.length as int32); }",
		"function f(): int32 { const xs = [\"ab\".repeat(2)]; let t: int32 = 0; for (const s of xs) { const v = s.asBytes(); xs[0] = \"z\"; t += v[0] as int32; } return t; }",
		"function f(): int32 { const a: uint8[] = [1]; let t: int32 = 0; for (let i = 0; i < 3; i += 1) { const v: Readonly<Span<uint8>> = a; t += v.length as int32; a.push(1); } return t; }",
		"function f(): int32 { const a: uint8[] = [1, 2]; const v: Readonly<Span<uint8>> = a; const i = a.indexOf(2); return (v[0] as int32) + (i as int32); }",
		"function f(): int32 { const s = \"ab\".repeat(2); const v = s.asBytes(); { const g = (): int32 => s.length as int32; console.log(g()); } return v[0] as int32; }",
	];
	for (const body of accepted) {
		const c = compileToCWithStd(body);
		const js = compileProjectToJSWithStd([{ entryPath: "test/borrow.ms", entrySource: body }], "test/borrow.ms");
		assert c.ok, body + (c.ok ? "" : " — " + c.error);
		assert !js.startsWith("ERROR:"), body + " — " + js;
	}
}

test "an async or generator function refuses a view or ref parameter" {
	const refused = [
		"async function g(b: Readonly<Span<uint8>>): Promise<int32> { return b[0] as int32; }",
		"async function g(b: Span<int32>): Promise<int32> { return b[0]; }",
		"async function g(ref n: int32): Promise<void> { n = 1; }",
		"function* g(b: Span<int32>): Iterator<int32> { yield b[0]; }",
		"class C { async m(b: Span<int32>): Promise<int32> { return b[0]; } }",
		"const g = async (b: Span<int32>): Promise<int32> => b[0];",
	];
	for (const body of refused) {
		const c = compileToCWithStd(body);
		const js = compileProjectToJSWithStd([{ entryPath: "test/suspparam.ms", entrySource: body }], "test/suspparam.ms");
		assert !c.ok, body;
		assert js.startsWith("ERROR:"), body;
	}
}

test "an async or generator function keeps a view parameter its body never reads" {
	const accepted = [
		"async function g(b: Span<int32>): Promise<int32> { const f = (b: int32): int32 => b + 1; return f(2); }",
		"function* g(xs: Span<int32>): Iterator<int32> { for (const n of [1, 2]) { const xs = n * 10; yield xs; } }",
		"async function g(b: Span<int32>): Promise<int32> { return 1; }",
	];
	for (const body of accepted) {
		const c = compileToCWithStd(body);
		const js = compileProjectToJSWithStd([{ entryPath: "test/suspparam.ms", entrySource: body }], "test/suspparam.ms");
		assert c.ok, body + (c.ok ? "" : " — " + c.error);
		assert !js.startsWith("ERROR:"), body + " — " + js;
	}
}

test "a view local does not live across an await or a yield" {
	const refused = [
		"async function f(a: uint8[]): Promise<int32> { const v: Readonly<Span<uint8>> = a; const h = spawn((): int32 => 1); await h; return v[0] as int32; }",
		"function* f(a: uint8[]): Iterator<int32> { const v: Readonly<Span<uint8>> = a; yield 1; const n = v[0] as int32; yield n; }",
	];
	for (const body of refused) {
		const c = compileToCWithStd(body);
		const js = compileProjectToJSWithStd([{ entryPath: "test/suspend.ms", entrySource: body }], "test/suspend.ms");
		assert !c.ok, body;
		assert js.startsWith("ERROR:"), body;
	}
	const accepted = [
		"async function f(a: uint8[]): Promise<int32> { const v: Readonly<Span<uint8>> = a; const n = v[0] as int32; const h = spawn((): int32 => 1); await h; return n; }",
	];
	for (const body of accepted) {
		const c = compileToCWithStd(body);
		const js = compileProjectToJSWithStd([{ entryPath: "test/suspend.ms", entrySource: body }], "test/suspend.ms");
		assert c.ok, body + (c.ok ? "" : " — " + c.error);
		assert !js.startsWith("ERROR:"), body + " — " + js;
	}
}

test "a read-only Span refuses writes and a Span binding never escapes into a closure" {
	const refused = [
		"function w(b: Readonly<Span<int32>>): void { b[0] = 1; }",
		"function w(b: Readonly<Span<int32>>): void { const m: Span<int32> = b; }",
		"function g(b: Span<int32>): () => int32 { return (): int32 => b[0]; }",
		"function g(b: Span<int32>): int32 { const f = (): int32 => b.length as int32; return f(); }",
	];
	for (const body of refused) {
		const c = compileToCWithStd(body);
		const js = compileProjectToJSWithStd([{ entryPath: "test/span.ms", entrySource: body }], "test/span.ms");
		assert !c.ok, body;
		assert js.startsWith("ERROR:"), body;
	}
	const source = `function sum(b: Readonly<Span<int32>>): int32 { let t: int32 = 0; for (const x of b) { t = t + x; } return t; }
function bump(b: Span<int32>): void { b[0] = b[0] + 1; }
const xs: int32[] = [1, 2, 3];
const ro: Readonly<int32[]> = xs;
bump(xs);
const each = (b: Readonly<Span<int32>>): int32 => sum(b);
console.log(sum(xs), sum(ro), each(xs));`;
	const c = compileToCWithStd(source);
	const js = compileProjectToJSWithStd([{ entryPath: "test/span.ms", entrySource: source }], "test/span.ms");
	assert c.ok, c.ok ? "" : c.error;
	assert !js.startsWith("ERROR:"), js;
}

test "an unprojected discriminant is not writable even through a parameter" {
	const source = `struct Point { kind: "point"; x: int32; } interface Named { kind: "named"; name: string; } export function write(value: Point | Named): void { value.kind = "point"; }`;
	const c = compileToCWithStd(source);
	assert !c.ok;
}

test "only a variable, a field or an element is an assignment target" {
	const head = "struct Inner { v: int32; }\nstruct P { v: int32; inner: Inner; }\nclass C { v: int32 = 0; inner: Inner = { v: 0 }; get(): int32 { return this.v; } }\n"
		+ "let p: P = { v: 1, inner: { v: 1 } };\nlet x: int32 = 0;\nconst c = new C();\n"
		+ "function g(): int32 { return 1; }\nfunction h(): P { return p; }\nfunction getC(): C { return c; }\n";
	for (const body of ["g() = 4;", "(g()) = 5;", "c.get() = 6;", "g() += 1;", "h().v = 5;", "h().inner.v = 5;"]) {
		const cr = compileToCWithStd(head + body);
		assert !cr.ok && cr.error.contains("cannot be assigned to"), body;
		const js = compileProjectToJSWithStd([{ entryPath: "test/target.ms", entrySource: head + body }], "test/target.ms");
		assert js.startsWith("ERROR:") && js.contains("cannot be assigned to"), body;
	}
	const ok = head + "(x) = 7;\nc.v = 2;\nx += g();\ngetC().v = 3;\ngetC().inner.v = 4;\np.inner.v = 5;\nconsole.log(x, c.v, c.inner.v, p.inner.v);";
	const cr = compileToCWithStd(ok);
	assert cr.ok, cr.ok ? "" : cr.error;
	const js = compileProjectToJSWithStd([{ entryPath: "test/target.ms", entrySource: ok }], "test/target.ms");
	assert !js.startsWith("ERROR:"), js;
}

test "an Arc interior binds no ref or out parameter, as it takes no write" {
	const prelude = `struct Ctr { n: int32; }
struct Holder { inner: Ctr; }
function bump(ref c: Ctr): void { c.n = 9; }
function reset(out c: Ctr): void { c = { n: 0 }; }
function heal(this ref c: Ctr): void { c.n = 5; }
function swap(ref a: Arc<Ctr>): void { a = new Arc({ n: 3 }); }
`;
	const refused = [
		"const s: Arc<Ctr> = new Arc({ n: 1 }); bump(s[]);",
		"const s: Arc<Ctr> = new Arc({ n: 1 }); reset(s[]);",
		"const s: Arc<Ctr> = new Arc({ n: 1 }); s[].heal();",
		"const h: Arc<Holder> = new Arc({ inner: { n: 2 } }); bump(h.inner);",
	];
	for (const body of refused) {
		const source = prelude + `function run(): void { ${body} } run();`;
		const c = compileToCWithStd(source);
		const js = compileProjectToJSWithStd([{ entryPath: "test/arc.ms", entrySource: source }], "test/arc.ms");
		assert !c.ok && c.error.contains("SHARE is immutable"), body;
		assert js.startsWith("ERROR:") && js.contains("SHARE is immutable"), body;
	}
}

test "an out argument written as `out b.val` reaches the field of a local" {
	const head = "struct Inner { v: int32; }\nstruct Box { val: int32; inner: Inner; }\nfunction setInt(out x: int32): void { x = 42; }\nfunction h(): Box { return { val: 0, inner: { v: 0 } }; }\n";
	const ok = head + "function run(): void { let b: Box = { val: 0, inner: { v: 0 } }; setInt(out b.val); setInt(out b.inner.v); console.log(b.val + b.inner.v); }\nrun();\n";
	const cr = compileToCWithStd(ok);
	assert cr.ok, cr.ok ? "" : cr.error;
	const js = compileProjectToJSWithStd([{ entryPath: "test/out.ms", entrySource: ok }], "test/out.ms");
	assert !js.startsWith("ERROR:"), js;
	const bad = head + "function run(): void { setInt(out h().val); }\nrun();\n";
	const cb = compileToCWithStd(bad);
	assert !cb.ok && cb.error.contains("requires a variable"), cb.ok ? "accepted" : cb.error;
}

test "an expression passed to a ref parameter is refused as a ref parameter, to an out parameter as an out parameter" {
	const refBad = compileToCWithStd("function bump(ref count: int32): void { count += 1; }\nbump(41);\n");
	assert !refBad.ok && refBad.error.contains("'bump' arg 0: ref parameter requires a variable, not an expression"), refBad.ok ? "accepted" : refBad.error;
	const outBad = compileToCWithStd("function put(out count: int32): void { count = 1; }\nput(41);\n");
	assert !outBad.ok && outBad.error.contains("'put' arg 0: out parameter requires a variable, not an expression"), outBad.ok ? "accepted" : outBad.error;
}

test "a ref receiver refuses a struct or a Vec a call returns and takes the heap array a T[] call returns" {
	const head = "struct Box { n: int32; }\nfunction bump(this ref b: Box): void { b.n += 1; }\nfunction grow(this ref arr: Vec<int32>, x: int32): void { arr.push(x); }\nfunction mkBox(): Box { return { n: 1 }; }\nfunction mkVec(): Vec<int32> { return [1]; }\nconst held: int32[] = [1];\nfunction heldArr(): int32[] { return held; }\n";
	for (const call of ["mkBox().bump();", "mkVec().grow(2);"]) {
		const c = compileToCWithStd(head + call + "\n");
		assert !c.ok && c.error.contains("receiver: ref parameter requires a variable, not an expression"), c.ok ? `accepted: ${call}` : c.error;
	}
	const ok = compileToCWithStd(head + "heldArr().grow(2);\nconsole.log(held.length);\n");
	assert ok.ok, ok.ok ? "" : ok.error;
}

test "a const binding of a reference type is rebound neither by an assignment nor by a ref argument" {
	const head = "class Leaf { n: number; constructor(n: number) { this.n = n; } }\nfunction put(ref slot: Leaf, v: Leaf): void { slot = v; }\nfunction reset(ref f: () => int32): void { f = (): int32 => 0; }\n";
	const writes = ["c = new Leaf(2);", "put(c, new Leaf(2));", "f = (): int32 => 2;", "reset(f);"];
	for (const binding of ["const", "let"]) {
		for (const body of writes) {
			const source = head + `function run(): void { ${binding} c = new Leaf(1); ${binding} f = (): int32 => 1; ${body} console.log(c.n, f()); }\nrun();\n`;
			const c = compileToCWithStd(source);
			const js = compileProjectToJSWithStd([{ entryPath: "test/rebind.ms", entrySource: source }], "test/rebind.ms");
			if (binding == "let") {
				assert c.ok, c.ok ? "" : body + ": " + c.error;
				assert !js.startsWith("ERROR:"), body + ": " + js;
			} else {
				assert !c.ok && c.error.contains("is const (use 'let')"), body;
				assert js.startsWith("ERROR:") && js.contains("is const (use 'let')"), body;
			}
		}
	}
}

test "a ref Span parameter writes the elements of a const array, not its binding" {
	const head = "function fill(ref buf: Span<int32>): void { buf[0] = 7; }\n";
	for (const decl of ["const xs: int32[] = [0, 0];", "let xs: int32[] = [0, 0];"]) {
		const source = head + `function run(): void { ${decl} fill(xs); console.log(xs[0]); }\nrun();\n`;
		const c = compileToCWithStd(source);
		assert c.ok, c.ok ? "" : decl + ": " + c.error;
	}
	const sized = compileToCWithStd(head + "function run(): void { const xs: SizedArray<int32, 2> = [0, 0]; fill(xs); }\nrun();\n");
	assert !sized.ok, "a const fixed array's elements are refused";
}

test "a readonly field passed to a ref or out parameter is refused as the write it stands for" {
	const head = "class Leaf { n: number; constructor(n: number) { this.n = n; } }\nstruct P { x: int32; }\nclass Holder { readonly ro: Leaf = new Leaf(1); readonly p: P = { x: 1 }; rw: Leaf = new Leaf(1); }\nfunction put(ref slot: Leaf, v: Leaf): void { slot = v; }\nfunction fill(out slot: P): void { slot = { x: 2 }; }\n";
	const refused = [{ call: "put(h.ro, new Leaf(2));", field: "ro" }, { call: "fill(out h.p);", field: "p" }];
	for (const r of refused) {
		const source = head + `const h = new Holder();\n${r.call}\n`;
		const c = compileToCWithStd(source);
		const js = compileProjectToJSWithStd([{ entryPath: "test/readonlyRef.ms", entrySource: source }], "test/readonlyRef.ms");
		assert !c.ok && c.error.contains(`cannot assign to '${r.field}' because it is a read-only property`), r.call;
		assert js.startsWith("ERROR:") && js.contains(`cannot assign to '${r.field}' because it is a read-only property`), r.call;
	}
	const legal = compileToCWithStd(head + "const h = new Holder();\nput(h.rw, new Leaf(2));\n");
	assert legal.ok, legal.ok ? "" : legal.error;
}

test "a ref or out parameter never escapes into a closure" {
	const refused = [
		"function twice(ref n: int32): void { const add = (): void => { n = n + 10; }; add(); }",
		"function read(ref n: int32): () => int32 { return (): int32 => n; }",
		"function fill(out v: int32): void { const set = (): void => { v = 1; }; set(); }",
		"function grow(this ref n: int32): void { const f = (): int32 => n; n = f() + 1; }",
	];
	for (const body of refused) {
		const c = compileToCWithStd(body);
		const js = compileProjectToJSWithStd([{ entryPath: "test/ref.ms", entrySource: body }], "test/ref.ms");
		assert !c.ok && c.error.includes("which cannot be captured as it would violate memory safety"), body;
		assert js.includes("which cannot be captured as it would violate memory safety"), body;
	}
	const source = `function twice(ref n: int32): void { const add = (k: int32): int32 => k + 10; n = add(add(n)); }
let k: int32 = 1;
twice(k);
console.log(k);`;
	const c = compileToCWithStd(source);
	assert c.ok, c.ok ? "" : c.error;
}
