// @stdout: two [1,2,3,4,5]
// @stdout: empty first [4,5]
// @stdout: empty last [1]
// @stdout: empty both []
// @stdout: three [1,2,0,1,30,40]
// @stdout: break first [1]
// @stdout: break second [1,4]
// @stdout: break third []
// @stdout: never [1,4,0,1,2]
// @stdout: continue [2,4,6]
// @stdout: entries [0a,1b,0x]
// @stdout: got 100
// @stdout: closed
// @stdout: mixed [1,2,7,8]
// @stdout: four [1,2,1,2,1,2,1,2]
// @stdout: order a b v1 v2
// Iterator.concat of two or three sources walks them one after another, each source's loop carrying the body:
// a break leaves all sources, a continue moves to the next element, an empty or generator source takes part,
// a closed generator source runs its finally, and a source that is not a plain iterator call still joins in order.
function* upTo(n: int32): Iterator<int32> {
	for (let i: int32 = 0; i < n; i++) yield i;
}

function* guarded(n: int32): Iterator<int32> {
	try {
		for (let i: int32 = 0; i < n; i++) yield 100 + i;
	} finally {
		console.log("closed");
	}
}

function show(out: int32[]): string {
	return `[${out.join(",")}]`;
}

function two(a: int32[], b: int32[]): string {
	const out: int32[] = [];
	for (const x of Iterator.concat(a.values(), b.values())) out.push(x);
	return show(out);
}

function three(a: int32[], b: int32[]): string {
	const out: int32[] = [];
	for (const x of Iterator.concat(a.values(), upTo(2), b.values().map((v) => v * 10))) out.push(x);
	return show(out);
}

function stopAt(a: int32[], b: int32[], limit: int32): string {
	const out: int32[] = [];
	for (const x of Iterator.concat(a.values(), b.values(), upTo(3))) {
		if (x == limit) break;
		out.push(x);
	}
	return show(out);
}

function skipOdd(a: int32[], b: int32[]): string {
	const out: int32[] = [];
	for (const x of Iterator.concat(a.values(), b.values())) {
		if (x % 2 == 1) continue;
		out.push(x);
	}
	return show(out);
}

function pairs(a: string[], b: string[]): string {
	const out: string[] = [];
	for (const [i, s] of Iterator.concat(a.entries(), b.entries())) out.push(`${i}${s}`);
	return `[${out.join(",")}]`;
}

function closing(): void {
	for (const x of Iterator.concat(guarded(3), guarded(2))) {
		if (x == 101) break;
		console.log(`got ${x}`);
	}
}

function mixed(a: int32[], other: Iterator<int32>): string {
	const out: int32[] = [];
	for (const x of Iterator.concat(a.values(), other)) out.push(x);
	return show(out);
}

function four(a: int32[]): string {
	const out: int32[] = [];
	for (const x of Iterator.concat(a.values(), a.values(), a.values(), a.values())) out.push(x);
	return show(out);
}

function order(): string {
	const log: string[] = [];
	const a = [1];
	const b = [2];
	const src = (name: string, arr: int32[]): Iterator<int32> => {
		log.push(name);
		return arr.values();
	};
	for (const x of Iterator.concat(src("a", a), src("b", b))) log.push(`v${x}`);
	return log.join(" ");
}

console.log("two", two([1, 2, 3], [4, 5]));
console.log("empty first", two([], [4, 5]));
console.log("empty last", two([1], []));
console.log("empty both", two([], []));
console.log("three", three([1, 2], [3, 4]));
console.log("break first", stopAt([1, 2, 3], [4], 2));
console.log("break second", stopAt([1], [4, 5, 6], 5));
console.log("break third", stopAt([1], [4], 1));
console.log("never", stopAt([1], [4], 9));
console.log("continue", skipOdd([1, 2, 3], [4, 5, 6]));
console.log("entries", pairs(["a", "b"], ["x"]));
closing();
console.log("mixed", mixed([1, 2], [7, 8].values()));
console.log("four", four([1, 2]));
console.log("order", order());
