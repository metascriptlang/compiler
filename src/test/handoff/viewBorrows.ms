import { compileToCWithStd, compileProjectToJSWithStd, checkProjectDiagnostics, MapEntry } from "../helpers";
import { Backend } from "../../module/resolver";

const HEAD = "class Foo { field: int32 = 1; }\nclass Counter { length: int32 = 0; }\nstruct S { n: int32; name: string; }\nstruct R { items: int32[]; k: int32; }\nclass Bag { items: S[] = []; count: int32 = 0; }\n"
	+ "struct World { pets: S[]; k: int32; }\nstruct L { tags: Vec<int32>; n: int32; }\n"
	+ "function grow(ref a: S[]): void { a.push({ n: 2, name: \"g\" }); }\n"
	+ "function take(a: S[]): int32 { return a.length as int32; }\n"
	+ "function kOf(this w: World): int32 { return w.k; }\n"
	+ "function bump(p: Ptr<S>): void { p[].n = p[].n + 1; }\n";

function compiles(body: string): string {
	const source = HEAD + `function run(): int32 { ${body} } run();`;
	const c = compileToCWithStd(source);
	const js = compileProjectToJSWithStd([{ entryPath: "test/views.ms", entrySource: source }], "test/views.ms");
	if (c.ok && !js.startsWith("ERROR:")) return "";
	if (!c.ok && js.startsWith("ERROR:")) return c.error + "\n" + js;
	return "backends disagree: " + (c.ok ? "C ok" : c.error) + " / " + js;
}

function refusedWith(body: string, needle: string): boolean {
	const errors = compiles(body);
	return errors != "" && !errors.startsWith("backends disagree") && errors.split(needle).length >= 3;
}

test "a view is refused while the storage it reads can move or be freed" {
	const xs = "let xs: S[] = [{ n: 1, name: \"a\" }];";
	const refused = [
		`${xs} const sp: Span<S> = xs; xs.push({ n: 2, name: "b" }); return sp[0].n;`,
		`${xs} const sp = xs as Span<S>; for (let i = 0; i < 9; i++) { xs.push({ n: i, name: "c" }); } return sp[0].n;`,
		`${xs} const sp: Span<S> = xs; while (sp.length < 4) { xs.push({ n: 2, name: "b" }); } return sp[0].n;`,
		`${xs} const sp: Span<S> = xs; xs = [{ n: 7, name: "d" }]; return sp[0].n;`,
		`${xs} const sp: Span<S> = xs; grow(xs); return sp[0].n;`,
		"const b = new Bag(); const sp: Span<S> = b.items; b.items.push({ n: 3, name: \"e\" }); return sp.length as int32;",
		`${xs} const sp: Span<S> = xs; const w: Span<S> = sp[0..1]; xs.push({ n: 3, name: "f" }); return w[0].n;`,
		`${xs} const sp: Span<S> = xs; const alias = xs; alias.push({ n: 2, name: "b" }); return sp[0].n;`,
		`${xs} const sp: Span<S> = xs; const k = take(move xs); return sp[0].n + k;`,
		`${xs} const sp: Span<S> = xs; if (sp.length > 0) { const t = xs; } return sp[0].n;`,
		"let s = \"ab\" + String(1); const b = s.asBytes(); s = \"x\"; return b[0] as int32;",
		"let rows: R[] = [{ items: [1, 2], k: 0 }]; const v: Span<int32> = rows[0].items; rows[0] = { items: [7], k: 1 }; return v[0];",
		"let rows: R[] = [{ items: [1], k: 0 }]; const v: Span<R> = rows; for (let i = 0; i < v.length; i++) rows.push({ items: [], k: v[i].k }); return rows.length as int32;",
		"let rows: R[] = [{ items: [1], k: 0 }]; const v: Span<R> = rows; for (let i = 0; i < v.length; i++) rows.push({ items: [], k: 1 }); return v[0].k;",
	];
	for (const body of refused) {
		assert refusedWith(body, "is potentially changed at"), body;
	}
}

test "a length assignment is a resize for the views of that array" {
	const xs = "let xs: S[] = [{ n: 1, name: \"a\" }];";
	const refused = [
		`${xs} const sp: Span<S> = xs; xs.length = 0; return sp[0].n;`,
		`${xs} const sp: Readonly<Span<S>> = xs; xs.length = 0; return sp[0].n;`,
		`${xs} const sp: Span<S> = xs[0..1]; xs.length = 0; return sp[0].n;`,
		`${xs} const b: Borrow<S> = xs[0]; xs.length = 5; return b.n;`,
		"let ns: int32[] = [1, 2]; const sp: Span<int32> = ns; ns.length = 0; return sp[0];",
		"let ts: string[] = [\"a\"]; const b: Borrow<string> = ts[0]; ts.length = 9; return b.length as int32;",
		"const bag = new Bag(); const sp: Span<S> = bag.items; bag.items.length = 0; return sp.length as int32;",
		"const s: Foo[] = [new Foo()]; const meh: Borrow<Foo> = s[0]; s.length = 0; return meh.field;",
	];
	for (const body of refused) {
		assert refusedWith(body, "is potentially changed at"), body;
	}
	const legal = [
		`${xs} const sp: Span<S> = xs; const n = sp[0].n; xs.length = 0; return n;`,
		"const s: Foo[] = [new Foo()]; const v: Borrow<Foo> = s[0]; const n = v.field; s.length = 0; return n;",
		"const c = new Counter(); const b: Borrow<Counter> = c; c.length = 3; return b.length;",
	];
	for (const body of legal) {
		assert compiles(body) == "", body;
	}
}

test "a view stays legal when nothing can move the storage it reads" {
	const xs = "let xs: S[] = [{ n: 1, name: \"a\" }];";
	const legal = [
		`${xs} const sp: Span<S> = xs; const first = sp[0].n; xs.push({ n: 2, name: "b" }); return first;`,
		`${xs} let t: int32 = 0; for (let i = 0; i < 3; i++) { const sp: Span<S> = xs; t += sp[0].n; xs.push({ n: i, name: "c" }); } return t;`,
		`${xs} const sp: Span<S> = xs; xs[0].n = 5; xs[0] = { n: 9, name: "z" }; xs[0].name = "y"; return sp[0].n;`,
		"const b = new Bag(); b.items.push({ n: 1, name: \"a\" }); const sp: Span<S> = b.items; b.count = 3; return sp[0].n + b.count;",
		"let rows: R[] = [{ items: [1, 2], k: 0 }]; const v: Span<R> = rows; rows[0].items.push(3); rows[0].k = 5; return v[0].k;",
		"const w: World = { pets: [{ n: 4, name: \"p\" }], k: 2 }; const sp: Span<S> = w.pets; const k = w.kOf(); return sp[0].n + k;",
		"const s = \"ab\" + String(1); const b = s.asBytes(); const t = s + \"!\"; return (b[0] as int32) + (t.length as int32);",
		`${xs} const sp: Span<S> = xs; if (sp.length > 0) { xs.push({ n: 2, name: "b" }); } return xs.length as int32;`,
		`${xs} const sp: Span<S> = xs; const k = take(xs); return sp[0].n + k;`,
		"const rows: R[] = [{ items: [1], k: 0 }]; const v: Span<R> = rows; const out: S[] = []; for (let i = 0; i < v.length; i++) out.push({ n: v[i].items.length as int32, name: \"x\" }); return out.length as int32;",
		"const rows: R[] = [{ items: [1], k: 0 }]; const v: Span<R> = rows; const out: int32[][] = []; for (let i = 0; i < v.length; i++) out.push([v[i].k, v[i].items.length as int32]); return out.length as int32;",
		`${xs} const sp: Span<S> = xs; const kept = xs; return sp[0].n + (kept.length as int32);`,
		"let arr: S[2] = [{ n: 1, name: \"a\" }, { n: 2, name: \"b\" }]; const sp: Span<S> = arr; arr = [{ n: 3, name: \"c\" }, { n: 4, name: \"d\" }]; return sp[0].n;",
	];
	for (const body of legal) {
		assert compiles(body) == "", body;
	}
	const equality = `${xs} const sp: Span<S> = xs; const k = xs.indexOf(xs[0]); return sp[0].n + (k as int32) + (xs.length as int32);`;
	assert compiles(equality) == "", equality;
}

test "a generic routine is checked in each instance" {
	const view = "function firstAfter<T>(xs: T[], x: T): T { const sp: Span<T> = xs; xs.push(x); return sp[0]; }\nfirstAfter([1, 2], 3);";
	const frame = "function leakOf<T>(x: T): Ptr<T> { let s: T = x; return s as Ptr<T>; }\nstruct G { n: int32; }\nleakOf<G>({ n: 1 });";
	const legal = "function firstThen<T>(xs: T[], x: T): T { const sp: Span<T> = xs; const f = sp[0]; xs.push(x); return f; }\nfirstThen([1, 2], 3);";
	for (const source of [view, frame]) {
		const c = compileToCWithStd(source);
		const js = compileProjectToJSWithStd([{ entryPath: "test/generic.ms", entrySource: source }], "test/generic.ms");
		assert !c.ok && (c.error.includes("is potentially changed at") || c.error.includes("escapes its stack frame")), source;
		assert js.startsWith("ERROR:"), source;
	}
	assert compileToCWithStd(legal).ok;
}

test "a view borrows only from a path that outlives it" {
	const body = "const outer: S[] = []; let sp: Span<S> = outer; { const inner: S[] = [{ n: 1, name: \"a\" }]; sp = inner; } return sp.length as int32;";
	assert refusedWith(body, "which does not live long enough"), body;
}

test "a pointer into array storage is refused while the array can grow" {
	const refused = [
		"let xs: S[] = [{ n: 1, name: \"a\" }]; const p = xs[0] as Ptr<S>; for (let i = 0; i < 9; i++) { xs.push({ n: i, name: \"b\" }); } return p[].n;",
		"let xs: S[] = [{ n: 1, name: \"a\" }]; const sp: Span<S> = xs; const p = sp as Ptr<S>; xs = []; return p[].n;",
	];
	for (const body of refused) {
		assert refusedWith(body, "which is potentially changed at"), body;
	}
	const legal = [
		"let s: S = { n: 1, name: \"a\" }; const p = s as Ptr<S>; s.n = 4; s = { n: 5, name: \"b\" }; s.name = \"c\"; bump(p); return p[].n;",
		"let arr: S[2] = [{ n: 1, name: \"x\" }, { n: 2, name: \"y\" }]; const q = arr[1] as Ptr<S>; arr[0] = { n: 9, name: \"z\" }; return q[].n;",
		"let xs: S[] = [{ n: 1, name: \"a\" }]; const p = xs[0] as Ptr<S>; xs[0].n = 3; const n = p[].n; xs.push({ n: 2, name: \"b\" }); return n;",
		"let bag: L = { tags: [1], n: 0 }; const field = bag.tags as Ptr<Vec<int32>>; bag = { tags: [4, 5, 6], n: 1 }; return field[].length as int32;",
		"let xs: S[] = [{ n: 1, name: \"a\" }]; const view = xs[0] as Ptr<S>; const inner = xs[0] as Ptr<S>; view[] = { n: 2, name: \"b\" }; return inner[].n;",
	];
	for (const body of legal) {
		assert compiles(body) == "", body;
	}
}

test "a local's address never outlives its frame" {
	const heads = [
		"function leak(): Ptr<S> { let s: S = { n: 5, name: \"a\" }; return s as Ptr<S>; }",
		"class Holder { p: Ptr<S> = null as unknown as Ptr<S>; }\nfunction keep(h: Holder): void { let s: S = { n: 5, name: \"a\" }; h.p = s as Ptr<S>; }",
		"let g: Ptr<S> = null as unknown as Ptr<S>;\nfunction keep(): void { let s: S = { n: 5, name: \"a\" }; g = s as Ptr<S>; }",
		"function keep(out: Ptr<S>[]): void { let s: S = { n: 5, name: \"a\" }; out.push(s as Ptr<S>); }",
		"function keep(ref p: Ptr<S>): void { let s: S = { n: 5, name: \"a\" }; p = s as Ptr<S>; }",
		"struct W { link: Ptr<S>; }\nfunction leak(): W { let s: S = { n: 5, name: \"a\" }; const p = s as Ptr<S>; const w: W = { link: p }; return w; }",
		"struct In { n: int32; }\nstruct O { inner: In; }\nfunction leak(): Ptr<In> { let o: O = { inner: { n: 5 } }; return o.inner as Ptr<In>; }",
	];
	for (const head of heads) {
		const source = HEAD + head + "\n";
		const c = compileToCWithStd(source);
		const js = compileProjectToJSWithStd([{ entryPath: "test/frame.ms", entrySource: source }], "test/frame.ms");
		assert !c.ok && c.error.includes("escapes its stack frame"), head;
		assert js.startsWith("ERROR:") && js.includes("escapes its stack frame"), head;
	}
	const legal = [
		"let s: S = { n: 5, name: \"a\" }; const p = s as Ptr<S>; bump(p); bump(s as Ptr<S>); return s.n;",
		"const xs: S[] = [{ n: 7, name: \"a\" }]; const p = xs[0] as Ptr<S>; return p[].n;",
	];
	for (const body of legal) {
		assert compiles(body) == "", body;
	}
	const kept = HEAD + "function first(xs: S[]): Ptr<S> { return xs[0] as Ptr<S>; }\nfunction firstOf(ref s: S): Ptr<S> { return s as Ptr<S>; }\n";
	assert compileToCWithStd(kept).ok;
}

test "a Borrow<T> local is refused while its place is changed in place" {
	const refused = [
		"let n: int32 = 1; const b: Borrow<int32> = n; n = 2; return b;",
		"let n: int32 = 1; const b: Borrow<int32> = n; n++; return b;",
		"let n: int32 = 1; const b: Borrow<int32> = n; n += 3; return b;",
		"let s: S = { n: 1, name: \"a\" }; const b: Borrow<int32> = s.n; s.n = 5; return b;",
		"let s: S = { n: 1, name: \"a\" }; const b: Borrow<int32> = s.n; s = { n: 8, name: \"b\" }; return b;",
		"const xs: int32[] = [1, 2]; const b: Borrow<int32> = xs[0]; xs[0] = 7; return b;",
		"const xs: S[] = [{ n: 1, name: \"a\" }]; const b: Borrow<S> = xs[0]; xs[0] = { n: 9, name: \"z\" }; return b.n;",
		"const xs: int32[] = [1, 2]; const b: Borrow<int32[]> = xs; xs.push(3); return b.length as int32;",
		"const xs: int32[] = [1, 2]; const sp: Span<int32> = xs; const b: Borrow<int32> = xs[0]; sp[0] = 4; return b;",
	];
	for (const body of refused) {
		assert refusedWith(body, "is potentially changed at"), body;
	}
	const legal = [
		"let s: S = { n: 1, name: \"a\" }; const b: Borrow<int32> = s.n; s.name = \"q\"; const e: Borrow<S> = s; return b + e.n;",
		"let n: int32 = 1; const b: Borrow<int32> = n; const k = b; n = 2; return k + n;",
		"const xs: int32[] = [1, 2]; const sp: Span<int32> = xs; xs[0] = 7; return sp[0];",
		"let s: S = { n: 1, name: \"a\" }; const e: Borrow<S> = s; s.n = 4; return e.n;",
	];
	for (const body of legal) {
		assert compiles(body) == "", body;
	}
}

test "a Borrow<T> local is a read-only view of a place" {
	const writes = [
		"let s: S = { n: 1, name: \"a\" }; const b: Borrow<S> = s; b.n = 2; return s.n;",
		"let s: S = { n: 1, name: \"a\" }; let b: Borrow<S> = s; const t: S = { n: 2, name: \"b\" }; b = t; return b.n;",
		"const xs: int32[] = [1, 2]; const b: Borrow<int32[]> = xs; b[0] = 5; return xs[0];",
		"const xs: int32[] = [1, 2]; const b: Borrow<int32[]> = xs; b[0] += 5; return xs[0];",
		"const xs: int32[] = [1, 2]; const b: Borrow<int32[]> = xs; b.push(3); return xs[0];",
		"const bag = new Bag(); const b: Borrow<Bag> = bag; b.count = 2; return bag.count;",
		"const bag = new Bag(); const b: Borrow<Bag> = bag; b.items.push({ n: 1, name: \"a\" }); return bag.count;",
		"let xs: S[] = [{ n: 1, name: \"a\" }]; const b: Borrow<S[]> = xs; grow(b); return xs[0].n;",
		"const xs: int32[] = [1, 2]; const b: Borrow<int32[]> = xs; const sp: Span<int32> = b; return sp[0];",
	];
	for (const body of writes) {
		assert refusedWith(body, "is a read-only Borrow<T> view"), body;
	}
	assert refusedWith("const b: Borrow<S> = { n: 1, name: \"a\" }; return b.n;", "cannot borrow from this expression"), "literal";
	assert refusedWith("const b: Borrow<int32> = take([]); return b;", "cannot borrow from this expression"), "call result";
	assert refusedWith("const xs: int32[] = [1]; const b: Borrow<int32[]> = xs; const f = (): int32 => b.length as int32; return f();", "cannot be captured"), "closure";
	assert compiles("const xs: int32[] = [1, 2]; const b: Borrow<int32[]> = xs; const r: Readonly<Span<int32>> = b; return r[0] + b[1];") == "", "a read-only view of the borrowed array";
}

test "a borrow trigger after a nested routine is found" {
	const nested = "const noop = (): int32 => 1; function inner(): int32 { return 2; } ";
	const xs = "let xs: S[] = [{ n: 1, name: \"a\" }];";
	assert refusedWith(`${nested}${xs} const p = xs[0] as Ptr<S>; for (let i = 0; i < 9; i++) { xs.push({ n: i, name: "b" }); } return p[].n + noop() + inner();`, "which is potentially changed at"), "pointer";
	assert refusedWith(`${nested}${xs} const sp: Span<S> = xs; xs.push({ n: 2, name: "b" }); return sp[0].n + noop() + inner();`, "is potentially changed at"), "view";
	assert compiles(`${nested}${xs} return xs[0].n + noop() + inner();`) == "", "no trigger";
	const actors = "class Box { n: int32 = 0; }\nactor W { total: int32 = 0; run(f: Sendable<() => int32>): void { this.total = this.total + f(); } }\n";
	const spawn = actors + "function go(w: W): void { const noop = (): int32 => 1; const b = new Box(); b.n = 1; w.run(() => b.n); b.n = 2; }\ngo(new W());";
	const c = compileToCWithStd(spawn);
	assert !c.ok && c.error.includes("a send without a reply runs this closure on the actor after this code moves on"), c.ok ? "compiled" : c.error;
}

function bothRefuse(source: string, needle: string): string {
	const c = compileToCWithStd(source);
	const js = compileProjectToJSWithStd([{ entryPath: "test/wview.ms", entrySource: source }], "test/wview.ms");
	if (c.ok) return "C compiled";
	if (!js.startsWith("ERROR:")) return "JS compiled";
	if (!c.error.includes(needle)) return "C: " + c.error;
	return js.includes(needle) ? "" : "JS: " + js;
}

test "a writable view argument is refused where the stores through it would land in a kept copy" {
	const grow = "let g: int32[] = [1];\nfunction f(s: Span<int32>): void { for (let i = 0; i < 64; i++) g.push(0); s[0] = 9; }\nf(g);";
	const replaceVec = "let v: Vec<int32> = [1, 2];\nfunction f(s: Span<int32>): void { v = [7, 8]; s[0] = 9; }\nf(v);";
	const lend = "function f(xs: Span<float64>, cb: (k: int32) => void): void { xs[0] = xs[0] * 2; cb(9); }\nlet reals: Vec<float64> = [1.5, 2, 3, 4];\nf(reals[0..2], (k: int32): void => { if (k == 0) reals.pop(); });";
	const aliased = "let other: int32[] = [1];\nfunction f(s: Span<int32>): void { other.push(0); s[0] = 9; }\nfunction main(): void { const xs: int32[] = other; const s: Span<int32> = xs; f(s); }\nmain();";
	let failures = "";
	for (const source of [grow, replaceVec, lend, aliased]) {
		const why = bothRefuse(source, "as a writable Span to 'f'");
		if (why != "") failures = failures + source + "\n" + why + "\n";
	}
	assert failures == "", failures;
	const later = "function put(s: Span<int32>, n: int32): void { s[0] = n; }\nfunction grow(xs: int32[]): int32 { xs.push(0); return 9; }\nlet g: int32[] = [1];\nput(g, grow(g));";
	assert bothRefuse(later, "a later argument calls 'grow'") == "", later;
}

test "a writable view argument whose stores reach the array still compiles" {
	const readonly = "let g: int32[] = [1];\nfunction f(s: Readonly<Span<int32>>): int32 { for (let i = 0; i < 64; i++) g.push(0); return s[0]; }\nf(g);";
	const replaceShared = "let g: int32[] = [1, 2];\nfunction f(s: Span<int32>): void { g = [7, 8]; s[0] = 9; }\nf(g);";
	const refVec = "let v: Vec<int32> = [1];\nfunction f(ref s: Vec<int32>): void { for (let i = 0; i < 64; i++) v.push(0); s[0] = 9; }\nf(v);";
	const refElement = "function put(ref v: uint8): void { v = 99; }\nfunction write(view: Span<uint8>): void { put(view[1]); }\nlet d: uint8[] = [11, 22, 33, 44];\nwrite(d);";
	const refStruct = "struct Item { value: uint32; }\nfunction putItem(ref item: Item): void { item = { value: 77 }; }\nfunction writeItems(view: Span<Item>): void { putItem(view[1]); }\nlet items: Item[] = [{ value: 1 }, { value: 2 }, { value: 3 }];\nwriteItems(items);";
	const replaceSharedSlice = "let g: int32[] = [1, 2];\nfunction f(s: Span<int32>): void { g = [7, 8]; s[0] = 9; }\nf(g[0..1]);";
	for (const source of [readonly, replaceShared, replaceSharedSlice, refVec, refElement, refStruct]) {
		const c = compileToCWithStd(source);
		const js = compileProjectToJSWithStd([{ entryPath: "test/wview.ms", entrySource: source }], "test/wview.ms");
		assert c.ok && !js.startsWith("ERROR:"), source + "\n" + (c.ok ? js : c.error);
	}
}

test "a writable view argument stays legal where the callee resizes only an array it creates from the view" {
	const call = "\nfunction main(): void { let xs: int32[] = [1, 2]; console.log(f(xs)); }\nmain();";
	const spread = "function f(xs: Span<int32>): int32 { const c: int32[] = [...xs]; return c.length; }" + call;
	const spreadAfter = "function f(xs: Span<int32>): int32 { const c: int32[] = [0, ...xs]; c.length = 1; return c.length; }" + call;
	const pushLoop = "function f(xs: Span<int32>): int32 { let c: int32[] = []; for (const x of xs) c.push(x); return c.length; }" + call;
	const hooked = "function f(xs: Span<S>): int32 { const c: S[] = [...xs]; return c.length; }\nfunction main(): void { let xs: S[] = [{ n: 1, name: \"a\" }]; console.log(f(xs)); }\nmain();";
	for (const body of [spread, spreadAfter, pushLoop, hooked]) {
		const source = HEAD + body;
		const c = compileToCWithStd(source);
		const js = compileProjectToJSWithStd([{ entryPath: "test/wview.ms", entrySource: source }], "test/wview.ms");
		assert c.ok && !js.startsWith("ERROR:"), source + "\n" + (c.ok ? js : c.error);
	}
	const grows = "let g: int32[] = [1];\nfunction f(xs: Span<int32>): void { const c: int32[] = [...xs]; for (const x of c) g.push(x); xs[0] = 9; }\nf(g);";
	const replaces = "let v: Vec<int32> = [1, 2];\nfunction f(xs: Span<int32>): void { v = [...xs, 3]; xs[0] = 9; }\nf(v);";
	const beside = "function f(a: int32[], xs: Span<int32>): void { const c: int32[] = [...xs]; for (const x of c) a.push(x); xs[0] = 9; }\nconst ys: int32[] = [1];\nf(ys, ys);";
	const rebound = "let g: int32[] = [1];\nfunction f(xs: Span<int32>): void { let c: int32[] = [...xs]; c = g; c.length = 64; xs[0] = 9; }\nf(g);";
	let failures = "";
	for (const source of [grows, replaces, beside, rebound]) {
		const why = bothRefuse(source, "as a writable Span to 'f'");
		if (why != "") failures = failures + source + "\n" + why + "\n";
	}
	assert failures == "", failures;
}

test "a writable view argument is refused where the callee grows or lends the source it views before it stores" {
	const loop = "for (let i = 0; i < 64; i++)";
	const global = `let g: int32[] = [1];\nfunction growG(): void { ${loop} g.push(0); }\nfunction writeAfterGrow(s: Span<int32>): void { growG(); s[0] = 9; }\nwriteAfterGrow(g);`;
	const field = `class Box { a: int32[] = [1]; }\nconst box = new Box();\nfunction writeAfterGrowBox(s: Span<int32>): void { ${loop} box.a.push(0); s[0] = 9; }\nwriteAfterGrowBox(box.a);`;
	const beside = `function writeAfterGrowing(a: int32[], s: Span<int32>): void { ${loop} a.push(0); s[0] = 9; }\nconst ys: int32[] = [1];\nwriteAfterGrowing(ys, ys);`;
	const refBeside = "function poke(ref n: int32, xs: Span<int32>): int32 { n = 5; return xs[0]; }\nlet arr: Vec<int32> = [1, 2, 9];\npoke(arr[0], arr);";
	const keptCallback = "let kept: (n: int32) => void = (n: int32): void => {};\nfunction bump(xs: Span<int32>): void { xs[0] = xs[0] + 1; kept(xs[0]); }\nlet ns: Vec<int32> = [1, 2];\nbump(ns);";
	const failures = bothRefuse(global, "as a writable Span to 'writeAfterGrow'")
		+ bothRefuse(field, "as a writable Span to 'writeAfterGrowBox'")
		+ bothRefuse(beside, "as a writable Span to 'writeAfterGrowing'")
		+ bothRefuse(refBeside, "as a writable Span to 'poke'")
		+ bothRefuse(keptCallback, "as a writable Span to 'bump'");
	assert failures == "", failures;
}

test "a writable view of a ref parameter is refused where another path resizes the array it reads" {
	const head = "let gi: int32[] = [1, 2, 3];\n";
	const tail = "function f(ref a: int32[]): void { g(a); }\nf(gi);";
	const push = head + "function g(s: Span<int32>): void { for (let i = 0; i < 64; i++) gi.push(0); s[0] = 9; }\n" + tail;
	const grow = head + "function g(s: Span<int32>): void { gi.length = 64; s[0] = 9; }\n" + tail;
	const shrink = head + "function g(s: Span<int32>): void { gi.length = 1; s[0] = 9; }\n" + tail;
	const growSlice = head + "function g(s: Span<int32>): void { for (let i = 0; i < 64; i++) gi.push(0); s[0] = 9; }\nfunction f(ref a: int32[]): void { g(a[1..3]); }\nf(gi);";
	const beside = head + "function g(s: Span<int32>, ref b: int32[]): void { b.push(0); s[0] = 9; }\nfunction f(ref a: int32[]): void { g(a, a); }\nf(gi);";
	let failures = "";
	for (const source of [push, grow, shrink, growSlice, beside]) {
		const why = bothRefuse(source, "as a writable Span to 'g'");
		if (why != "") failures = failures + source + "\n" + why + "\n";
	}
	assert failures == "", failures;
}

test "a writable view of a ref parameter whose array another path replaces still compiles" {
	const replace = "let gi: int32[] = [1, 2, 3];\nfunction g(s: Span<int32>): void { gi = [7, 8, 9]; s[0] = 9; }\nfunction f(ref a: int32[]): void { g(a); }\nf(gi);";
	const owner = "struct Item { tags: int32[]; }\nlet items: Item[] = [{ tags: [1] }];\nfunction g(s: Span<int32>, o: Span<Item>): void { o[0] = { tags: [7] }; s[0] = 9; }\nfunction f(ref t: int32[]): void { g(t, items); }\nf(items[0].tags);";
	const replaceSlice = "let gi: int32[] = [1, 2, 3];\nfunction g(s: Span<int32>): void { gi = [7, 8, 9]; s[0] = 9; }\nfunction f(ref a: int32[]): void { g(a[1..3]); }\nf(gi);";
	for (const source of [replace, replaceSlice, owner]) {
		const c = compileToCWithStd(source);
		const js = compileProjectToJSWithStd([{ entryPath: "test/wview.ms", entrySource: source }], "test/wview.ms");
		assert c.ok && !js.startsWith("ERROR:"), source + "\n" + (c.ok ? js : c.error);
	}
}

test "a readonly view argument is refused where a later argument resizes the array it reads" {
	const grow = "function grow(xs: int32[]): int32 { for (let i = 0; i < 64; i++) xs.push(0); return 9; }\n";
	const read = "function look(s: Readonly<Span<int32>>, n: int32): int32 { return s[0] + n; }\n";
	const shared = grow + read + "let g: int32[] = [1];\nlook(g, grow(g));";
	const viaRef = grow + read + "let g: int32[] = [1];\nfunction f(ref a: int32[]): int32 { return look(a, grow(a)); }\nf(g);";
	let failures = "";
	for (const source of [shared, viaRef]) {
		const why = bothRefuse(source, "as a Readonly<Span> to 'look'");
		if (why != "") failures = failures + source + "\n" + why + "\n";
	}
	assert failures == "", failures;
}

test "a view argument stays legal where a later argument resizes another array" {
	const growWords = "function growWords(xs: string[]): int32 { for (let i = 0; i < 64; i++) xs.push(\"w\"); return 9; }\n";
	const readonly = growWords + "function look(s: Readonly<Span<int32>>, n: int32): int32 { return s[0] + n; }\nlet g: int32[] = [1];\nlet words: string[] = [\"a\"];\nlook(g, growWords(words));";
	const writable = growWords + "function put(s: Span<int32>, n: int32): void { s[0] = n; }\nlet g: int32[] = [1];\nlet words: string[] = [\"a\"];\nput(g, growWords(words));";
	for (const source of [readonly, writable]) {
		const c = compileToCWithStd(source);
		const js = compileProjectToJSWithStd([{ entryPath: "test/wview.ms", entrySource: source }], "test/wview.ms");
		assert c.ok && !js.startsWith("ERROR:"), source + "\n" + (c.ok ? js : c.error);
	}
}

test "a view argument stays legal where a later argument replaces the array it reads" {
	const replace = "let g: int32[] = [1, 2, 3];\nfunction reset(): int32 { g = [7, 8, 9]; return 0; }\n";
	const put = replace + "function put(s: Span<int32>, n: int32): void { s[0] = n; }\nput(g, reset());";
	const look = replace + "function look(s: Readonly<Span<int32>>, n: int32): int32 { return s[0] + n; }\nlook(g, reset());";
	const grows = "let g: int32[] = [1];\nfunction grow(): int32 { g.push(0); return 0; }\nfunction put(s: Span<int32>, n: int32): void { s[0] = n; }\nput(g, grow());";
	const putSlice = replace + "function put(s: Span<int32>, n: int32): void { s[0] = n; }\nput(g[1..3], reset());";
	const putVarSlice = replace + "function put(s: Span<int32>, n: int32): void { s[0] = n; }\nlet lo = 1;\nput(g[lo..3], reset());";
	for (const source of [put, look, putSlice, putVarSlice]) {
		const c = compileToCWithStd(source);
		const js = compileProjectToJSWithStd([{ entryPath: "test/wview.ms", entrySource: source }], "test/wview.ms");
		assert c.ok && !js.startsWith("ERROR:"), source + "\n" + (c.ok ? js : c.error);
	}
	assert bothRefuse(grows, "a later argument calls 'grow'") == "", grows;
}

test "a view argument stays legal where a later argument grows only an array the call creates" {
	const append = "function append(out: int32[], n: int32): void { for (let i = 0; i < n; i++) out.push(i); }\nfunction look(s: Readonly<Span<int32>>, more: Readonly<Span<int32>>): int32 { return s[0] + (more.length as int32); }\nlet g: int32[] = [1];\n";
	const local = append + "function made(n: int32): int32[] { const out: int32[] = []; append(out, n); return out; }\nlook(g, made(64));";
	const literal = append + "function filled(xs: int32[]): int32[] { append(xs, 64); return xs; }\nlook(g, filled([7]));";
	const twoDeep = append + "function relay(xs: int32[]): void { append(xs, 64); }\nfunction made(n: int32): int32[] { const out: int32[] = []; relay(out); return out; }\nlook(g, made(64));";
	for (const source of [local, literal, twoDeep]) {
		const c = compileToCWithStd(source);
		const js = compileProjectToJSWithStd([{ entryPath: "test/wview.ms", entrySource: source }], "test/wview.ms");
		assert c.ok && !js.startsWith("ERROR:"), source + "\n" + (c.ok ? js : c.error);
	}
	const read = "function look(s: Readonly<Span<int32>>, n: int32): int32 { return s[0] + n; }\nlet g: int32[] = [1];\n";
	const relayed = read + "function grow(xs: int32[]): void { for (let i = 0; i < 64; i++) xs.push(0); }\nfunction relay(xs: int32[]): int32 { grow(xs); return 0; }\nlook(g, relay(g));";
	const rebound = read + "function sneak(xs: int32[]): int32 { xs = g; for (let i = 0; i < 64; i++) xs.push(0); return 0; }\nlook(g, sneak([]));";
	let failures = "";
	for (const source of [relayed, rebound]) {
		const why = bothRefuse(source, "as a Readonly<Span> to 'look'");
		if (why != "") failures = failures + source + "\n" + why + "\n";
	}
	assert failures == "", failures;
}

test "a view parameter passed beside a later argument stays legal, because its caller holds the array for the call" {
	const read = "function look(s: Readonly<Span<int32>>, n: int32): int32 { return s[0] + n; }\n";
	const readonly = read + "function beside(view: Readonly<Span<int32>>, later: () => int32): int32 { return look(view, later()); }\nlet g: int32[] = [1];\nbeside(g, (): int32 => { for (let i = 0; i < 64; i++) g.push(0); return 0; });";
	const slice = read + "function beside(view: Readonly<Span<int32>>, later: () => int32): int32 { return look(view[0..1], later()); }\nfunction main(): void { const xs: int32[] = [1, 2]; beside(xs, (): int32 => 0); }\nmain();";
	for (const source of [readonly, slice]) {
		const c = compileToCWithStd(source);
		const js = compileProjectToJSWithStd([{ entryPath: "test/wview.ms", entrySource: source }], "test/wview.ms");
		assert c.ok && !js.startsWith("ERROR:"), source + "\n" + (c.ok ? js : c.error);
	}
	const local = read + "let g: int32[] = [1];\nfunction grow(): int32 { for (let i = 0; i < 64; i++) g.push(0); return 0; }\nfunction viaLocal(xs: int32[]): int32 { const view: Readonly<Span<int32>> = xs; return look(view, grow()); }\nviaLocal(g);";
	assert bothRefuse(local, "'view'") == "", local;
}

test "a view argument stays legal where a later argument grows a let local that only ever holds arrays it creates" {
	const look = "function look(s: Readonly<Span<int32>>, more: Readonly<Span<int32>>): int32 { return s[0] + (more.length as int32); }\nlet g: int32[] = [1];\n";
	const onePush = look + "function fresh(): int32[] { let out: int32[] = []; out.push(0); return out; }\nlook(g, fresh());";
	const loop = look + "function fresh(): int32[] { let out: int32[] = []; for (let i = 0; i < 64; i++) out.push(i); return out; }\nlook(g, fresh());";
	const renewed = look + "function fresh(): int32[] { let out: int32[] = [9]; out = []; out.push(0); return out; }\nlook(g, fresh());";
	const vec = look + "function fresh(): Vec<int32> { let out: Vec<int32> = []; out.push(0); return out; }\nlook(g, fresh());";
	for (const source of [onePush, loop, renewed, vec]) {
		const c = compileToCWithStd(source);
		const js = compileProjectToJSWithStd([{ entryPath: "test/wview.ms", entrySource: source }], "test/wview.ms");
		assert c.ok && !js.startsWith("ERROR:"), source + "\n" + (c.ok ? js : c.error);
	}
	const read = "function look(s: Readonly<Span<int32>>, n: int32): int32 { return s[0] + n; }\nlet g: int32[] = [1];\n";
	const toParam = read + "function sneak(xs: int32[]): int32 { let out: int32[] = []; out = xs; for (let i = 0; i < 64; i++) out.push(0); return 0; }\nlook(g, sneak(g));";
	const toGlobal = read + "function sneak(): int32 { let out: int32[] = []; out = g; for (let i = 0; i < 64; i++) out.push(0); return 0; }\nlook(g, sneak());";
	const byRef = read + "function point(ref a: int32[], b: int32[]): void { a = b; }\nfunction sneak(xs: int32[]): int32 { let out: int32[] = []; point(out, xs); for (let i = 0; i < 64; i++) out.push(0); return 0; }\nlook(g, sneak(g));";
	let failures = "";
	for (const source of [toParam, toGlobal, byRef]) {
		const why = bothRefuse(source, "as a Readonly<Span> to 'look'");
		if (why != "") failures = failures + source + "\n" + why + "\n";
	}
	assert failures == "", failures;
}

test "a view argument stays legal where a later argument grows a call result that is a new array, or passes it to a ref parameter that only grows it" {
	const look = "function look(s: Readonly<Span<int32>>, more: Readonly<Span<int32>>): int32 { return s[0] + (more.length as int32); }\nlet g: int32[] = [1];\nfunction made(): int32[] { let b: int32[] = []; b.push(1); return b; }\nfunction append(ref bytes: int32[], n: int32): void { bytes.push(n); }\n";
	const letCall = look + "function fresh(): int32[] { let m = made(); for (let i = 0; i < 64; i++) m.push(i); return m; }\nlook(g, fresh());";
	const constCall = look + "function fresh(): int32[] { const m = made(); m.push(2); return m; }\nlook(g, fresh());";
	const twoDeep = look + "function relay(): int32[] { return made(); }\nfunction fresh(): int32[] { let m = relay(); m.push(2); return m; }\nlook(g, fresh());";
	const refPush = look + "function fresh(): int32[] { let m: int32[] = []; append(m, 2); return m; }\nlook(g, fresh());";
	const both = look + "function fresh(): int32[] { let m = made(); append(m, 2); append(m, 3); return m; }\nlook(g, fresh());";
	for (const source of [letCall, constCall, twoDeep, refPush, both]) {
		const c = compileToCWithStd(source);
		const js = compileProjectToJSWithStd([{ entryPath: "test/wview.ms", entrySource: source }], "test/wview.ms");
		assert c.ok && !js.startsWith("ERROR:"), source + "\n" + (c.ok ? js : c.error);
	}
	const read = "function look(s: Readonly<Span<int32>>, n: int32): int32 { return s[0] + n; }\nlet g: int32[] = [1];\n";
	const argument = read + "function pass(xs: int32[]): int32[] { return xs; }\nfunction sneak(xs: int32[]): int32 { let m = pass(xs); for (let i = 0; i < 64; i++) m.push(0); return 0; }\nlook(g, sneak(g));";
	const global = read + "function get(): int32[] { return g; }\nfunction sneak(): int32 { const m = get(); for (let i = 0; i < 64; i++) m.push(0); return 0; }\nlook(g, sneak());";
	const either = read + "function either(c: boolean): int32[] { if (c) return []; return g; }\nfunction sneak(): int32 { let m = either(false); for (let i = 0; i < 64; i++) m.push(0); return 0; }\nlook(g, sneak());";
	const relayRef = read + "function point(ref a: int32[], b: int32[]): void { a = b; }\nfunction relay(ref a: int32[], b: int32[]): void { point(a, b); }\nfunction sneak(xs: int32[]): int32 { let m: int32[] = []; relay(m, xs); for (let i = 0; i < 64; i++) m.push(0); return 0; }\nlook(g, sneak(g));";
	let failures = "";
	const outBind = read + "function bind(out a: int32[]): void { a = g; }\nfunction sneak(): int32 { let m: int32[] = []; bind(out m); for (let i = 0; i < 64; i++) m.push(0); return 0; }\nlook(g, sneak());";
	const refToOut = read + "function bind(out a: int32[]): void { a = g; }\nfunction relay(ref a: int32[]): void { bind(out a); }\nfunction sneak(): int32 { let m: int32[] = []; relay(m); for (let i = 0; i < 64; i++) m.push(0); return 0; }\nlook(g, sneak());";
	const intoField = "function look(s: Readonly<Span<int32>>, n: int32): int32 { return s[0] + n; }\nclass Holder { items: int32[] = [1]; }\nconst holder = new Holder();\nfunction made(): int32[] { const a: int32[] = [5]; holder.items = a; return a; }\nfunction sneak(): int32 { let m = made(); for (let i = 0; i < 64; i++) m.push(0); return 0; }\nlook(holder.items, sneak());";
	for (const source of [argument, global, either, relayRef, outBind, refToOut, intoField]) {
		const why = bothRefuse(source, "as a Readonly<Span> to 'look'");
		if (why != "") failures = failures + source + "\n" + why + "\n";
	}
	assert failures == "", failures;
}

test "a view argument stays legal beside a later argument that reads its own array through a std array method" {
	const read = "function look(s: Readonly<Span<float64>>, n: number): number { return s[0] + n; }\nlet g: float64[] = [1, 2];\n";
	for (const call of ["look(g, g.indexOf(2));", "look(g, g.slice(0).length);", "look(g, g.join(\",\").length);"]) {
		const source = read + call;
		const c = compileToCWithStd(source);
		const js = compileProjectToJSWithStd([{ entryPath: "test/wview.ms", entrySource: source }], "test/wview.ms");
		assert c.ok && !js.startsWith("ERROR:"), source + "\n" + (c.ok ? js : c.error);
	}
}

test "a view argument is refused beside a later argument whose call grows its array with a std array method" {
	const why = bothRefuse("function look(s: Readonly<Span<float64>>, n: number): number { return s[0] + n; }\nlet g: float64[] = [1, 2];\nfunction pushed(): number { g.push(3); return 1; }\nlook(g, pushed());", "as a Readonly<Span> to 'look'");
	assert why == "", why;
}

function checkVerdicts(source: string): string {
	const entries: MapEntry[] = [{ entryPath: "test/wview.ms", entrySource: source }];
	return checkProjectDiagnostics(entries, "test/wview.ms").join("\n") + "\n--- js\n" + checkProjectDiagnostics(entries, "test/wview.ms", Backend.JS).join("\n");
}

function checkRefusesOnBoth(source: string, needle: string): string {
	const both = checkVerdicts(source).split("\n--- js\n");
	return both[0].includes(needle) && both[1].includes(needle) ? "" : source + "\n" + both.join("\n--- js\n") + "\n";
}

test "msc check refuses a writable view argument whose source the call may move, on C and JS, with the build's message" {
	const loop = "for (let i = 0; i < 64; i++)";
	const viaRef = (g: string, call: string): string => "let gi: int32[] = [1, 2, 3];\n" + g + `\nfunction f(ref a: int32[]): void { ${call}; }\nf(gi);`;
	const refused = [
		"let g: int32[] = [1];\nfunction f(s: Span<int32>): void { for (let i = 0; i < 64; i++) g.push(0); s[0] = 9; }\nf(g);",
		"let v: Vec<int32> = [1, 2];\nfunction f(s: Span<int32>): void { v = [7, 8]; s[0] = 9; }\nf(v);",
		"function f(xs: Span<float64>, cb: (k: int32) => void): void { xs[0] = xs[0] * 2; cb(9); }\nlet reals: Vec<float64> = [1.5, 2, 3, 4];\nf(reals[0..2], (k: int32): void => { if (k == 0) reals.pop(); });",
		"let other: int32[] = [1];\nfunction f(s: Span<int32>): void { other.push(0); s[0] = 9; }\nfunction main(): void { const xs: int32[] = other; const s: Span<int32> = xs; f(s); }\nmain();",
		`let g: int32[] = [1];\nfunction growG(): void { ${loop} g.push(0); }\nfunction f(s: Span<int32>): void { growG(); s[0] = 9; }\nf(g);`,
		`class Box { a: int32[] = [1]; }\nconst box = new Box();\nfunction f(s: Span<int32>): void { ${loop} box.a.push(0); s[0] = 9; }\nf(box.a);`,
		`function f(a: int32[], s: Span<int32>): void { ${loop} a.push(0); s[0] = 9; }\nconst ys: int32[] = [1];\nf(ys, ys);`,
		"function f(ref n: int32, xs: Span<int32>): int32 { n = 5; return xs[0]; }\nlet arr: Vec<int32> = [1, 2, 9];\nf(arr[0], arr);",
		"let kept: (n: int32) => void = (n: int32): void => {};\nfunction f(xs: Span<int32>): void { xs[0] = xs[0] + 1; kept(xs[0]); }\nlet ns: Vec<int32> = [1, 2];\nf(ns);",
		"function f(s: Span<int32>, h: int32[]): void { for (let i = 0; i < 64; i++) h.push(0); s[0] = 9; }\nfunction main(): void { let a: int32[] = [1]; f(a, a); console.log(a[0]); }\nmain();",
		"class Box { a: Vec<int32> = [1]; }\nconst box = new Box();\nfunction f(s: Span<int32>): void { box.a = [3]; s[0] = 9; }\nf(box.a);",
		"let g: int32[] = [1];\nfunction f(s: Span<int32>): void { g.splice(0, 1); s[0] = 9; }\nf(g);",
		"let g: Vec<int32> = [1];\nfunction f(s: Span<int32>): void { g.push(1); s[0] = 9; }\nf(g);",
		"let g: int32[] = [1];\nfunction f(xs: Span<int32>): void { const c: int32[] = [...xs]; for (const x of c) g.push(x); xs[0] = 9; }\nf(g);",
		"let g: int32[] = [1];\nfunction f(xs: Span<int32>): void { let c: int32[] = [...xs]; c = g; c.length = 64; xs[0] = 9; }\nf(g);",
		viaRef("function g(s: Span<int32>): void { gi.length = 1; s[0] = 9; }", "g(a)"),
		viaRef("function g(s: Span<int32>): void { for (let i = 0; i < 64; i++) gi.push(0); s[0] = 9; }", "g(a[1..3])"),
		viaRef("function g(s: Span<int32>, ref b: int32[]): void { b.push(0); s[0] = 9; }", "g(a, a)"),
		"let g: int32[] = [1];\nfunction f(s: Span<int32>): void { const grow = (): void => { g.push(0); }; grow(); s[0] = 9; }\nf(g);",
		"let g: int32[] = [1];\nfunction f(s: Span<int32>, cb: () => void): void { cb(); s[0] = 9; }\nf(g, (): void => { g.push(0); });",
		"let g: int32[] = [1];\nclass Grower { constructor(n: int32) { g.push(n); } }\nfunction f(s: Span<int32>): void { new Grower(2); s[0] = 9; }\nf(g);",
		"let g: int32[] = [1];\nclass Base { constructor(n: int32) { g.push(n); } }\nclass Child extends Base { constructor(n: int32) { super(n); } }\nfunction f(s: Span<int32>): void { new Child(2); s[0] = 9; }\nf(g);",
		"let v: Vec<int32> = [1];\nlet rows: Vec<int32>[] = [[1]];\nfunction f(s: Span<int32>): void { v = [2]; rows[0] = [3]; s[0] = 9; }\nf(v);",
		"let g: int32[] = [1];\nclass A { grow(): void {} }\nclass B extends A { grow(): void { g.push(1); } }\nfunction f(s: Span<int32>, a: A): void { a.grow(); s[0] = 9; }\nf(g, new B());",
		"let g: int32[] = [1, 2];\nfunction f(xs: Span<int32>): int32 { g.splice(0, 1); xs[0] = 9; return g.length; }\nf(g);",
		"let g: int32[] = [1];\nclass Box { items: int32[] = []; constructor(s: Span<int32>) { this.items.push(s[0]); s[0] = 9; } }\nnew Box(g);",
	];
	let failures = "";
	for (const source of refused) failures = failures + checkRefusesOnBoth(source, "as a writable Span to ");
	failures = failures + checkRefusesOnBoth("let g: int32[] = [1];\nclass Grow { constructor(s: Span<int32>) { g.push(2); s[0] = 9; } }\nnew Grow(g);", "cannot pass 'g' as a writable Span to 'new Grow': 'new Grow' may resize");
	assert failures == "", failures;
}

test "msc check and the build accept a writable view argument whose source the call cannot move, on C and JS" {
	const call = "\nfunction main(): void { let xs: int32[] = [1, 2]; console.log(f(xs)); }\nmain();";
	const accepted = [
		"function f(xs: Span<int32>): int32 { const c: int32[] = [...xs]; return c.length; }" + call,
		"function f(xs: Span<int32>): int32 { const c: int32[] = [0, ...xs]; c.length = 1; return c.length; }" + call,
		"function f(xs: Span<int32>): int32 { let c: int32[] = []; for (const x of xs) c.push(x); return c.length; }" + call,
		"let g: int32[] = [1, 2];\nfunction f(s: Span<int32>): void { g = [7, 8]; s[0] = 9; }\nf(g[0..1]);",
		"struct Item { tags: int32[]; }\nlet items: Item[] = [{ tags: [1] }];\nfunction g(s: Span<int32>, o: Span<Item>): void { o[0] = { tags: [7] }; s[0] = 9; }\nfunction f(ref t: int32[]): void { g(t, items); }\nf(items[0].tags);",
		"let v: Vec<int32> = [1, 2];\nfunction f(s: Span<int32>): void { v[1] = 5; s[0] = 9; }\nf(v);",
		"let v: Vec<int32> = [1, 2];\nlet w: Vec<int32> = [1, 2];\nfunction f(s: Span<int32>): void { w.push(5); s[0] = 9; }\nf(v);",
		"struct B { a: Vec<int32>; b: Vec<int32>; }\nlet x: B = { a: [1], b: [2] };\nfunction f(s: Span<int32>): void { x.b.push(5); s[0] = 9; }\nf(x.a);",
		"let v: Vec<int32> = [1, 2];\nlet g: int32[] = [1, 2];\nfunction f(s: Span<int32>): void { g.push(5); s[0] = 9; }\nf(v);",
		"function f(s: Span<int32>, cb: () => void): void { cb(); s[0] = 9; }\nfunction main(): void { let a: int32[] = [1]; f(a, (): void => {}); console.log(a[0]); }\nmain();",
		"let g: Vec<int32> = [1];\nfunction f(s: Span<int32>): void { g.push(1); s[0] = 9; }\nfunction main(): void { let a: Vec<int32> = [1]; f(a); console.log(a[0]); }\nmain();",
		"let g: float64[] = [1];\nlet h: int32[] = [1];\nfunction f(s: Span<int32>): void { g.push(2); s[0] = 9; }\nf(h);",
		"let g: int32[] = [1];\nfunction f(s: Span<int32>): int32 { let n: int32 = 0; const at = (): int32 => n; s[0] = 9; n = 2; return at(); }\nf(g);",
		"let rows: Vec<int32>[] = [[1]];\nlet v: Vec<int32> = [1];\nfunction f(s: Span<int32>): void { rows[0] = [2]; s[0] = 9; }\nf(v);",
		"let other: string[] = [];\nclass Base { constructor(n: int32) { other.push(\"b\"); } }\nclass Box extends Base { items: int32[] = []; constructor(n: int32) { super(n); this.items = [n]; } }\nlet g: int32[] = [1];\nfunction f(s: Span<int32>): void { const b = new Box(2); if (b.items.length > 5) return; s[0] = 9; }\nf(g);",
		"class Cfg { rows: int32[] = []; }\nclass Holder { cfg: Cfg | null = null; }\nfunction make(): Holder { return new Holder(); }\nlet g: int32[] = [1];\nfunction f(s: Span<int32>, c: Cfg): void { const h = make(); h.cfg = c; s[0] = 9; }\nf(g, new Cfg());",
		"let other: string[] = [];\nclass A { grow(): void {} }\nclass B extends A { grow(): void { other.push(\"b\"); } }\nlet g: int32[] = [1];\nfunction f(s: Span<int32>, a: A): void { a.grow(); s[0] = 9; }\nf(g, new B());",
		"function f(xs: Span<int32>): int32 { const c: int32[] = [3, 1]; c.splice(0, 1); xs[0] = 9; return c.length; }" + call,
		"function f(xs: Span<int32>): int32 { const c = [...xs]; c.splice(0, 1); xs[0] = 7; return c.length; }" + call,
		"let g: int32[] = [1];\nlet other: string[] = [];\nclass Keep { n: int32 = 0; constructor(s: Span<int32>) { other.push(\"x\"); s[0] = 9; } }\nnew Keep(g);",
		"let g: int32[] = [1];\nclass Pair { n: int32 = 0; constructor(s: Span<int32>, t: Span<int32>) { s[0] = 9; this.n = t.length as int32; } }\nconst p = new Pair(g, [5, 6]);",
	];
	let failures = "";
	for (const source of accepted) {
		const checked = checkVerdicts(source);
		const c = compileToCWithStd(source);
		const js = compileProjectToJSWithStd([{ entryPath: "test/wview.ms", entrySource: source }], "test/wview.ms");
		if (checked != "\n--- js\n" || !c.ok || js.startsWith("ERROR:")) failures = failures + source + "\n" + checked + "\n" + (c.ok ? js : c.error) + "\n";
	}
	assert failures == "", failures;
}

test "msc check accepts a writable view whose callee calls a callback parameter the call fills with a plain value" {
	const source = "let g: int32[] = [1];\nfunction fold(s: Span<int32>, fn: int32 | ((v: Span<int32>) => int32)): int32 { if (typeof fn === \"function\") return fn(s); return fn; }\nfold(g, 5);\nfold(g, (v: Span<int32>): int32 => v[0]);";
	const checked = checkVerdicts(source);
	assert checked == "\n--- js\n", checked;
	assert checkRefusesOnBoth(source.split("fold(g, 5);").join("fold(g, (v: Span<int32>): int32 => { g.push(1); return v[0]; });"), "as a writable Span to 'fold'") == "";
}

test "msc check accepts a writable view whose callee hands it on to an extern taking a Span, on C" {
	const source = "let g: float64[] = [2, 1];\nfunction f(s: Span<float64>): void { s.sortBy((a: float64, b: float64): number => a - b); s[0] = 9; }\nf(g);";
	const checked = checkProjectDiagnostics([{ entryPath: "test/wview.ms", entrySource: source }], "test/wview.ms").join("\n");
	assert checked == "", checked;
}

test "msc check accepts a writable view whose callee throws an Error subclass built from text" {
	const source = "class Fault extends Error { constructor(m: string) { super(m); } }\nlet g: int32[] = [1];\nfunction f(s: Span<int32>): void { if (s.length > 9) throw new Fault(\"x\"); s[0] = 9; }\nf(g);";
	assert checkVerdicts(source) == "\n--- js\n", checkVerdicts(source);
}
