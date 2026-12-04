// @xfail(raiser): a view held in a struct reads a freed array on the Raiser once the call replaces its source: card .inbox/compiler/2026-12-04-raiser-a-view-held-in-a-struct-argument-reads-a-freed-array
// @stdout: held 10 10 10 10 10
function churn(): int32 {
	const junk: string[] = [];
	for (let i = 0; i < 64; i++) junk.push("x" + i.toString() + "y");
	const nums: int32[][] = [];
	for (let i = 0; i < 64; i++) nums.push([9, 9, 9, 9, 9, 9, 9, 9]);
	return junk.length + nums.length;
}

function sumInts(v: Readonly<Span<int32>>): int32 {
	let sum = 0;
	for (let i = 0; i < v.length; i++) sum = sum + v[i];
	return sum;
}

function four(): int32[] {
	const a: int32[] = [];
	for (let i: int32 = 1; i <= 4; i++) a.push(i);
	return a;
}

struct Held {
	s: Readonly<Span<int32>>;
	n: int32;
}

struct Pair {
	a: int32[];
	n: int32;
}

function heldOf(p: Pair): Held {
	return { s: p.a, n: p.n };
}

function emptiedThenSum(ref p: Pair, h: Held): int32 {
	p.a = [];
	churn();
	return sumInts(h.s);
}

function replacedThenSum(h: Held, out p: Pair): int32 {
	p = { a: [], n: 0 };
	churn();
	return sumInts(h.s);
}

class Shelf {
	a: int32[] = four();

	held(): Held {
		return { s: this.a, n: 1 };
	}

	emptyThenSum(h: Held): int32 {
		this.a = [];
		churn();
		return sumInts(h.s);
	}
}

function shelfEmptiedThenSum(o: Shelf, h: Held): int32 {
	o.a = [];
	churn();
	return sumInts(h.s);
}

function held(): string {
	let p: Pair = { a: four(), n: 1 };
	const viaCall = emptiedThenSum(p, heldOf(p));
	let q: Pair = { a: four(), n: 1 };
	const viaOut = replacedThenSum(heldOf(q), out q);
	let r: Pair = { a: four(), n: 1 };
	const literal = emptiedThenSum(r, { s: r.a, n: 1 });
	const o = new Shelf();
	const method = shelfEmptiedThenSum(o, o.held());
	const k = new Shelf();
	const receiver = k.emptyThenSum(k.held());
	return `held ${viaCall} ${viaOut} ${literal} ${method} ${receiver}`;
}
console.log(held());
