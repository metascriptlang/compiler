import { compileToC, compileToJSWithStd } from "../helpers";

const SHAPES = "class N { key: int32 = 7; kids: Vec<Owned<N>> = []; }\n"
	+ "class R { pos: int32 = 0; buf: int32[] = [1]; child: N = new N(); items: Vec<int32> = [1, 2]; }\n"
	+ "struct S { a: int32; b: int32; }\n"
	+ "function setFirst(ref e: int32, n: int32): void { e = n; }\n"
	+ "function seven(x: int32): int32 { return x; }\n";

function errorsOnBothBackends(source: string): string {
	let c: Result<string, string>;
	try { c = compileToC(source); } catch (e) { return "C threw: " + (e as Error).message; }
	let js: Result<string, string>;
	try { js = compileToJSWithStd(source); } catch (e) { return "JS threw: " + (e as Error).message; }
	return (c.ok ? "" : "C: " + c.error) + (js.ok ? "" : " JS: " + js.error);
}

function refusedTwice(source: string, fragment: string): string {
	const errors = errorsOnBothBackends(source);
	return errors.split(fragment).length == 3 ? "" : (errors == "" ? "C and JS compiled" : errors);
}

test "refExclusive: a ref to an element of an array the callee can reach and may resize is refused on every backend" {
	const refused = [
		{ name: "an element of a shared array parameter", body: "function g(xs: int32[], ref e: int32): void { xs.push(0); e = 5; }\nexport function run(a: int32[], b: int32[]): void { g(a, b[0]); }" },
		{ name: "a shared array beside one of its elements", body: "function g(xs: int32[], ref e: int32): void { xs.push(0); e = 5; }\nexport function run(): void { const xs: int32[] = [1]; g(xs, xs[0]); }" },
		{ name: "an element of a value array inside an object", body: "function g(ref e: int32, b: R): void { b.items.push(0); e = 5; }\nexport function run(a: R, b: R): void { g(a.items[0], b); }" },
		{ name: "an element of a module-level array", body: "let G: Vec<int32> = [1];\nfunction ve(ref e: int32): void { G.push(0); e = 5; }\nexport function run(): void { ve(G[0]); }" },
		{ name: "a field of a struct element", body: "class H { rows: Vec<S> = [{ a: 1, b: 2 }]; }\nfunction g(ref v: int32, b: H): void { b.rows.push({ a: 0, b: 0 }); v = 5; }\nexport function run(a: H, b: H): void { g(a.rows[0].a, b); }" },
		{ name: "a local array and one of its elements, both by ref", body: "function g(ref xs: Vec<int32>, ref e: int32): void { xs.push(0); e = 5; }\nexport function run(): void { let xs: Vec<int32> = [1]; g(xs, xs[0]); }" },
		{ name: "an owned array inside an object and one of its elements", body: "function g(ref xs: Vec<Owned<N>>, ref e: Owned<N>): int32 { xs.push(new N()); return e.key; }\nexport function run(): int32 { const h: Owned<N> = new N(); h.kids.push(new N()); return g(h.kids, h.kids[0]); }" },
		{ name: "an element of an array of a class reaching that array, when the callee swaps it and then grows the array", body: "class T { n: int32 = 0; kids: T[] = []; }\nfunction swapThenGrow(ref a: T, t: T): void { let other = new T(); swap(a, other); t.kids.push(other); }\nexport function run(t: T): void { swapThenGrow(t.kids[0], t); }" },
		{ name: "an element of a let array a closure of the function can grow", body: "function poke(ref e: int32, hook: () => void): void { hook(); e = 1; }\nexport function run(later: () => void): void { let xs: Vec<int32> = [1]; const grow = (): void => { xs.push(1); }; grow(); poke(xs[0], later); }" },
	];
	for (const item of refused) {
		const why = refusedTwice(SHAPES + item.body, "can reach another way and may resize");
		assert why == "", item.name + ": " + why;
	}
	const kept = [
		{ name: "a field of an object", body: "export function run(): void { const r = new R(); setFirst(r.child.key, 1); }" },
		{ name: "an element when the callee resizes nothing", body: "export function run(): void { const r = new R(); setFirst(r.items[0], 1); setFirst(r.buf[0], 2); }" },
		{ name: "a shared array beside its element when the callee resizes nothing", body: "function g(xs: int32[], ref e: int32): void { e = xs.length as int32; }\nexport function run(): void { const xs: int32[] = [1]; g(xs, xs[0]); }" },
		{ name: "two elements of an array of a class reaching that array, swapped", body: "class T { n: int32 = 0; kids: T[] = []; }\nexport function run(t: T): void { swap(t.kids[0], t.kids[1]); }" },
		{ name: "two elements of an array of a class reaching that array, swapped through a generic ref helper", body: "class T { n: int32 = 0; kids: T[] = []; }\nfunction exchange<V>(ref a: V, ref b: V): void { swap(a, b); }\nexport function run(t: T): void { exchange(t.kids[0], t.kids[1]); }" },
		{ name: "an element of a local value array beside another array the callee grows", body: "function setAndPush(ref e: int32, other: int32[]): void { other.push(9); e = 6; }\nexport function run(): void { let mine: Vec<int32> = [0]; const other: int32[] = []; setAndPush(mine[0], other); }" },
	];
	for (const item of kept) {
		const errors = errorsOnBothBackends(SHAPES + item.body);
		assert errors == "", item.name + ": " + errors;
	}
}

test "refExclusive: a ref to an element of an array the callee replaces by name or grows by length is refused on every backend" {
	const refused = [
		{ name: "a module-level value array the callee replaces by name", body: "let G: Vec<int32> = [1, 2];\nfunction rep(ref e: int32): void { G = [7, 8]; e = 9; }\nexport function run(): void { rep(G[0]); }" },
		{ name: "the same with an out formal", body: "let G: Vec<int32> = [1, 2];\nfunction rep(out e: int32): void { G = [7, 8]; e = 9; }\nexport function run(): void { rep(G[0]); }" },
		{ name: "a module-level value array the callee clears by name", body: "let G: Vec<int32> = [1, 2];\nfunction clr(ref e: int32): void { G = []; e = 9; }\nexport function run(): void { clr(G[0]); }" },
		{ name: "a string element of a module-level value array", body: "let G: Vec<string> = [\"a\", \"b\"];\nfunction rep(ref e: string): void { G = [\"x\", \"y\"]; e = \"z\"; }\nexport function run(): void { rep(G[0]); }" },
		{ name: "a class element of a module-level value array", body: "class O { n: int32 = 0; }\nlet G: Vec<O> = [new O()];\nfunction rep(ref e: O): void { G = [new O()]; e = new O(); }\nexport function run(): void { rep(G[0]); }" },
		{ name: "a module-level struct holding a value array, replaced by name", body: "struct Bag { xs: Vec<int32>; n: int32; }\nlet B: Bag = { xs: [1, 2], n: 0 };\nfunction rep(ref e: int32): void { B = { xs: [7, 8], n: 1 }; e = 9; }\nexport function run(): void { rep(B.xs[0]); }" },
		{ name: "a replacement made by the callee's callee", body: "let G: Vec<int32> = [1, 2];\nfunction wipe(): void { G = []; }\nfunction rep(ref e: int32): void { wipe(); e = 9; }\nexport function run(): void { rep(G[0]); }" },
		{ name: "a value array a closure of the function replaces by name", body: "function poke(ref e: int32, hook: () => void): void { hook(); e = 1; }\nexport function run(later: () => void): void { let xs: Vec<int32> = [1]; const swap = (): void => { xs = [5]; }; swap(); poke(xs[0], later); }" },
		{ name: "a length set on a module-level value array", body: "let G: Vec<int32> = [1, 2];\nfunction grow(ref e: int32): void { G.length = 100; e = 9; }\nexport function run(): void { grow(G[0]); }" },
		{ name: "a length set on a shared array field", body: "class A { a: int32[] = [1, 2]; }\nlet C0: A = new A();\nfunction grow(ref e: int32): void { C0.a.length = 100; e = 9; }\nexport function run(): void { grow(C0.a[0]); }" },
		{ name: "a length set on an array parameter", body: "function g(xs: int32[], ref e: int32): void { xs.length = 0; e = 5; }\nexport function run(): void { const xs: int32[] = [1]; g(xs, xs[0]); }" },
	];
	for (const item of refused) {
		const why = refusedTwice(SHAPES + item.body, "can reach another way and may resize or replace");
		assert why == "", item.name + ": " + why;
	}
	const kept = [
		{ name: "a module-level shared array replaced by name", body: "let G: int32[] = [1, 2];\nfunction rep(ref e: int32): void { G = [7, 8]; e = 9; }\nexport function run(): void { rep(G[0]); }" },
		{ name: "a callee-local array of the module array's name and type", body: "let G: Vec<int32> = [1, 2];\nfunction rep(ref e: int32): void { let G: Vec<int32> = [3]; G = [7, 8]; e = G[0]; }\nexport function run(): void { rep(G[0]); }" },
		{ name: "a by-value array parameter the callee replaces", body: "function rep(ref e: int32, xs: Vec<int32>): void { xs = [7, 8]; e = xs[0]; }\nexport function run(): void { let mine: Vec<int32> = [1]; rep(mine[0], [3]); }" },
		{ name: "an element of a local array while the callee replaces a module array", body: "let G: Vec<int32> = [1, 2];\nfunction rep(ref e: int32): void { G = [7, 8]; e = 9; }\nexport function run(): void { let mine: Vec<int32> = [1]; rep(mine[0]); }" },
		{ name: "a length set on an unrelated array of another element type", body: "let G: Vec<int32> = [1, 2];\nlet H: Vec<string> = [\"a\"];\nfunction grow(ref e: int32): void { H.length = 100; e = 9; }\nexport function run(): void { grow(G[0]); }" },
		{ name: "a length read", body: "let G: Vec<int32> = [1, 2];\nfunction look(ref e: int32): void { e = G.length as int32; }\nexport function run(): void { look(G[0]); }" },
	];
	for (const item of kept) {
		const errors = errorsOnBothBackends(SHAPES + item.body);
		assert errors == "", item.name + ": " + errors;
	}
}

test "refExclusive: a view over a value array is refused when a call in its live range sets the array's length, and kept beside a replaced module array" {
	const refused = "export function run(): int32 { let v: Vec<int32> = [1, 2, 3]; const grow = (): void => { v.length = 100; }; const sp: Span<int32> = v; grow(); return sp[0]; }";
	const why = refusedTwice(refused, "potentially changed");
	assert why == "", "a closure that sets the length: " + why;
	const kept = "let G: Vec<int32> = [4];\nfunction reset(): void { G = [5, 6]; }\nexport function run(): int32 { let mine: Vec<int32> = [1, 2, 3]; const sp: Span<int32> = mine; reset(); return sp[0] + G[0]; }";
	const errors = errorsOnBothBackends(kept);
	assert errors == "", "a view of a local array while a call replaces a module array: " + errors;
}

test "refExclusive: a later argument that resizes the array of a ref element is refused on every backend" {
	const refused = [
		{ name: "a nested call that grows the array by ref", body: "function grow(ref v: Vec<int32>): int32 { v.push(1); return 0; }\nexport function run(): void { let xs: Vec<int32> = [1]; setFirst(xs[0], grow(xs)); }" },
		{ name: "a push on the array", body: "export function run(): void { let xs: Vec<int32> = [1]; setFirst(xs[0], xs.push(4) as int32); }" },
		{ name: "a nested call that may resize the module-level array", body: "let G: Vec<int32> = [1];\nfunction grow(): int32 { G.push(0); return 1; }\nexport function run(): void { setFirst(G[0], grow()); }" },
	];
	for (const item of refused) {
		const why = refusedTwice(SHAPES + item.body, "a later argument");
		assert why == "", item.name + ": " + why;
	}
	const kept = [
		{ name: "a later call that changes nothing", body: "export function run(): void { let xs: Vec<int32> = [1]; setFirst(xs[0], seven(7)); }" },
		{ name: "a nested call that reads the array by ref", body: "function count(ref v: Vec<int32>): int32 { return v.length as int32; }\nexport function run(): void { let xs: Vec<int32> = [1]; setFirst(xs[0], count(xs)); }" },
		{ name: "a later call beside a module-level scalar", body: "let g: int32 = 100;\nexport function run(): void { setFirst(g, seven(7)); }" },
	];
	for (const item of kept) {
		const errors = errorsOnBothBackends(SHAPES + item.body);
		assert errors == "", item.name + ": " + errors;
	}
}

test "refExclusive: a value array passed by value beside a ref into it is refused on every backend" {
	const shapes = "struct Bag { xs: Vec<int32>; n: int32; }\nstruct Big { x: int32; a: int64; b: int64; c: int64; }\n";
	const refused = [
		{ name: "the same array by value and by ref", body: "function vv(v: Vec<int32>, ref w: Vec<int32>): int32 { w.push(1); w[0] = 9; return v[0] + (v.length as int32) * 100; }\nexport function run(): int32 { let a: Vec<int32> = [1, 2, 3]; return vv(a, a); }" },
		{ name: "an element write only", body: "function e(v: Vec<int32>, ref w: Vec<int32>): int32 { w[0] = 9; return v[0]; }\nlet m: Vec<int32> = [1, 2, 3];\nexport function run(): int32 { return e(m, m); }" },
		{ name: "the array by value beside a ref to one of its elements", body: "function e(v: Vec<int32>, ref x: int32): int32 { x = 9; return v[0]; }\nexport function run(): int32 { let a: Vec<int32> = [1, 2, 3]; return e(a, a[0]); }" },
		{ name: "an array field by value beside a ref to its struct", body: "function f(v: Vec<int32>, ref b: Bag): int32 { b.xs[0] = 9; return v[0]; }\nexport function run(): int32 { let bag: Bag = { xs: [1], n: 1 }; return f(bag.xs, bag); }" },
		{ name: "a ref receiver beside itself", body: "function addAll(this ref dst: Vec<int32>, src: Vec<int32>): void { for (const x of src) dst.push(x); }\nexport function run(): int32 { let a: Vec<int32> = [1, 2]; a.addAll(a); return a.length as int32; }" },
	];
	for (const item of refused) {
		const why = refusedTwice(shapes + item.body, "the array is read in place");
		assert why == "", item.name + ": " + why;
	}
	const kept = [
		{ name: "another array by ref", body: "function vv(v: Vec<int32>, ref w: Vec<int32>): int32 { w.push(1); return v[0]; }\nexport function run(): int32 { let a: Vec<int32> = [1]; let b: Vec<int32> = [2]; return vv(a, b); }" },
		{ name: "a struct by value beside a ref to it, which every backend copies", body: "function k(ref n: int32, p: Big): int32 { n = 5; return p.x; }\nexport function run(): int32 { let b: Big = { x: 1, a: 0, b: 0, c: 0 }; return k(b.x, b); }" },
		{ name: "a struct holding an array by value beside a ref to it", body: "function sv(p: Bag, ref q: Bag): int32 { q.xs.push(1); q.n = 5; return p.n; }\nexport function run(): int32 { let s: Bag = { xs: [1], n: 1 }; return sv(s, s); }" },
		{ name: "a sibling array field beside a ref to another field", body: "struct Two { a: Vec<int32>; b: Vec<int32>; }\nfunction f(v: Vec<int32>, ref w: Vec<int32>): int32 { w.push(1); return v[0]; }\nexport function run(): int32 { let t: Two = { a: [1], b: [2] }; return f(t.a, t.b); }" },
	];
	for (const item of kept) {
		const errors = errorsOnBothBackends(shapes + item.body);
		assert errors == "", item.name + ": " + errors;
	}
}

test "refExclusive: a Borrow of an element of an array the callee can reach and may resize is refused on every backend" {
	const refused = [
		{ name: "an element beside its shared array", body: "function g(p: Borrow<S>, a: S[]): int32 { a.push({ a: 0, b: 0 }); return p.a; }\nexport function run(): int32 { const xs: S[] = [{ a: 7, b: 8 }]; return g(xs[0], xs); }" },
		{ name: "an element a call returns as a Borrow", body: "function g(p: Borrow<S>, a: S[]): int32 { a.push({ a: 0, b: 0 }); return p.a; }\nfunction pick(a: S[]): Borrow<S> { return a[0]; }\nexport function run(xs: S[]): int32 { return g(pick(xs), xs); }" },
		{ name: "an element of a module-level array", body: "let G: Vec<S> = [{ a: 1, b: 2 }];\nfunction g(p: Borrow<S>): int32 { G.push({ a: 0, b: 0 }); return p.a; }\nexport function run(): int32 { return g(G[0]); }" },
		{ name: "an int32 element beside its shared array", body: "function g(p: Borrow<int32>, a: int32[]): int32 { a.push(0); return p; }\nexport function run(xs: int32[]): int32 { return g(xs[0], xs); }" },
	];
	for (const item of refused) {
		const why = refusedTwice(SHAPES + item.body, "can reach another way and may resize");
		assert why == "", item.name + ": " + why;
	}
	const later = refusedTwice(SHAPES + "function g(p: Borrow<S>, n: int32): int32 { return p.a + n; }\nexport function run(xs: Vec<S>): int32 { return g(xs[0], xs.push({ a: 0, b: 0 }) as int32); }", "a later argument resizes");
	assert later == "", "a later argument that grows the array: " + later;
	const kept = [
		{ name: "an element when the callee resizes nothing", body: "function g(p: Borrow<S>, a: S[]): int32 { return p.a + a.length as int32; }\nexport function run(xs: S[]): int32 { return g(xs[0], xs); }" },
		{ name: "an element beside another array the callee grows", body: "function g(p: Borrow<S>, other: S[]): int32 { other.push({ a: 0, b: 0 }); return p.a; }\nexport function run(): int32 { let mine: Vec<S> = [{ a: 3, b: 4 }]; const other: S[] = []; return g(mine[0], other); }" },
		{ name: "a local struct", body: "function g(p: Borrow<S>, a: S[]): int32 { a.push({ a: 0, b: 0 }); return p.a; }\nexport function run(xs: S[]): int32 { const s: S = { a: 1, b: 2 }; return g(s, xs); }" },
		{ name: "a copy of the element", body: "function g(p: Borrow<S>, a: S[]): int32 { a.push({ a: 0, b: 0 }); return p.a; }\nexport function run(xs: S[]): int32 { const s: S = xs[0]; return g(s, xs); }" },
	];
	for (const item of kept) {
		const errors = errorsOnBothBackends(SHAPES + item.body);
		assert errors == "", item.name + ": " + errors;
	}
}

test "refExclusive: a struct a call returns holding a view is refused where the callee may move the array it reads" {
	const shapes = "struct W { s: Readonly<Span<int32>>; n: int32; }\nstruct QV { items: Vec<int32>; n: int32; }\nstruct QA { items: int32[]; n: int32; }\nclass HV { items: Vec<int32> = [1]; }\n"
		+ "function ofV(q: QV): W { return { s: q.items, n: q.n }; }\nfunction ofA(q: QA): W { return { s: q.items, n: q.n }; }\nfunction ofH(q: HV): W { return { s: q.items, n: 1 }; }\nfunction ofVec(v: Vec<int32>): W { return { s: v, n: 1 }; }\n";
	const refused = [
		{ name: "a Vec field replaced", body: "function f(ref a: QV, w: W): int32 { a.items = [5]; return w.s[0]; }\nexport function run(): void { let q: QV = { items: [1], n: 1 }; f(q, ofV(q)); }" },
		{ name: "a Vec field grown", body: "function f(ref a: QV, w: W): int32 { a.items.push(5); return w.s[0]; }\nexport function run(): void { let q: QV = { items: [1], n: 1 }; f(q, ofV(q)); }" },
		{ name: "the whole struct replaced", body: "function f(ref a: QV, w: W): int32 { a = { items: [5], n: 2 }; return w.s[0]; }\nexport function run(): void { let q: QV = { items: [1], n: 1 }; f(q, ofV(q)); }" },
		{ name: "a shared array field grown", body: "function f(ref a: QA, w: W): int32 { a.items.push(5); return w.s[0]; }\nexport function run(): void { let q: QA = { items: [1], n: 1 }; f(q, ofA(q)); }" },
		{ name: "a Vec field of an object replaced", body: "function f(a: HV, w: W): int32 { a.items = [5]; return w.s[0]; }\nexport function run(): void { const q = new HV(); f(q, ofH(q)); }" },
		{ name: "a module Vec replaced", body: "let g: Vec<int32> = [1];\nfunction f(w: W): int32 { g = [5]; return w.s[0]; }\nexport function run(): void { f(ofVec(g)); }" },
	];
	for (const item of refused) {
		const why = refusedTwice(shapes + item.body, "may resize or replace while the view reads it");
		assert why == "", item.name + ": " + why;
	}
	const kept = [
		{ name: "another field written", body: "function f(ref a: QV, w: W): int32 { a.n = 5; return w.s[0]; }\nexport function run(): void { let q: QV = { items: [1], n: 1 }; f(q, ofV(q)); }" },
		{ name: "a callee that writes nothing", body: "function f(w: W): int32 { return w.s[0]; }\nexport function run(): void { let q: QV = { items: [1], n: 1 }; f(ofV(q)); }" },
		{ name: "a shared array field replaced", body: "function f(ref a: QA, w: W): int32 { a.items = [5]; return w.s[0]; }\nexport function run(): void { let q: QA = { items: [1], n: 1 }; f(q, ofA(q)); }" },
	];
	for (const item of kept) {
		const errors = errorsOnBothBackends(shapes + item.body);
		assert errors == "", item.name + ": " + errors;
	}
}

test "refExclusive: a writable view in a struct literal is refused where its writes would land in a kept copy" {
	const why = refusedTwice("struct W { s: Span<int32>; n: int32; }\nstruct QV { items: Vec<int32>; n: int32; }\nfunction f(ref a: QV, w: W): void { a.items = [1, 2]; w.s[1] = 55; }\nexport function run(): void { let q: QV = { items: [7, 8], n: 1 }; f(q, { s: q.items, n: 1 }); }",
		"as a writable Span to 'f'");
	assert why == "", why;
}
