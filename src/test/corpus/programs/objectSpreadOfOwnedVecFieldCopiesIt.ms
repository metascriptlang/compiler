
// @stdout: 113
// @stdout: 7
// @stdout: 3 3 4
// @stdout: a b 3
// @stdout: 1 8 3
struct S { x: int32; items: Vec<int32>; }
struct Names { n: int32; names: Vec<string>; }
struct V { view: Span<int32>; }

let calls: int32 = 0;
function source(): S { calls += 1; return { x: 1, items: [2] }; }

function spreadCounts(): void {
	const base = source();
	let changed: S = { ...base, x: 3 };
	changed.items.push(4);
	console.log(calls * 100 + base.items.length * 10 + changed.x);
}

function spanCopy(): int32 {
	let a: Vec<int32> = [1];
	let view: Span<int32> = a;
	let box: V = { view: a };
	let copy = box;
	view[0] = 4;
	copy.view[0] = 7;
	return a[0];
}

function spreadIsIndependent(): void {
	const base: S = { x: 1, items: [2] };
	let changed: S = { ...base, x: 3 };
	changed.items.push(3);
	changed.items.push(4);
	console.log(`${changed.items.length} ${base.items.length + 2} ${changed.items[2]}`);
}

function spreadOfStrings(): void {
	const base: Names = { n: 1, names: ["a", "b"] };
	let changed: Names = { ...base, n: 3 };
	changed.names[0] = "x";
	console.log(`${base.names[0]} ${base.names[1]} ${changed.n}`);
}

function spreadOverride(): void {
	const base: S = { x: 1, items: [2] };
	let changed: S = { ...base, items: [8] };
	console.log(`${base.x} ${changed.items[0]} ${changed.items.length + 2}`);
}

spreadCounts();
console.log(spanCopy());
spreadIsIndependent();
spreadOfStrings();
spreadOverride();
