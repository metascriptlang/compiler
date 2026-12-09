// A fused iterator chain stops at its limit, at an exhausted source, at a break in the body
// and at a throw in a callback; each prints what the lazy chain printed before it fused, and a
// generator source runs its finally once on every way out.
// @stdout: limit 4,10,14,20 | exhausted 4,10,14,20,22 | zero  | three 4,10,14 | break 4,10 | limit-gen 0,2,4 | closed fin | break-gen 0,2 | closed fin | throw 0,2,4 caught | closed fin | sums 40 18 0 15 -1 | strings 2,2 | nested 66
const data: int32[] = [2, 3, 5, 7, 9, 10, 11, 12];

function chain(limit: int32): int32[] {
	const out: int32[] = [];
	for (const x of data.values().map((v: int32): int32 => v * 2).filter((v: int32): boolean => v % 3 != 0).take(limit)) out.push(x);
	return out;
}

function broken(): int32[] {
	const out: int32[] = [];
	for (const x of data.values().map((v: int32): int32 => v * 2).filter((v: int32): boolean => v % 3 != 0).take(100)) {
		if (x > 10) break;
		out.push(x);
	}
	return out;
}

let fin = 0;
function* source(n: int32): Iterator<int32> {
	try {
		for (let i: int32 = 0; i < n; i++) yield i;
	} finally {
		fin += 1;
	}
}

function closedOnce(): string {
	const text = fin == 1 ? "closed fin" : `fin=${fin}`;
	fin = 0;
	return text;
}

function sumTake(values: int32[], limit: int32): int32 {
	let total: int32 = 0;
	for (const x of values.values().map((v: int32): int32 => v + 1).filter((v: int32): boolean => v % 2 == 0).take(limit)) total += x;
	return total;
}

function returnsEarly(values: int32[]): int32 {
	for (const x of values.values().map((v: int32): int32 => v * 3).take(10)) {
		if (x > 10) return x;
	}
	return -1;
}

function nested(): int32 {
	let total: int32 = 0;
	for (const a of [1, 2, 3].values().take(2)) {
		for (const b of [10, 20, 30].values().take(2)) total += a + b;
	}
	return total;
}

const log: string[] = [];
log.push(`limit ${chain(4).join(",")}`);
log.push(`exhausted ${chain(100).join(",")}`);
log.push(`zero ${chain(0).join(",")}`);
log.push(`three ${chain(3).join(",")}`);
log.push(`break ${broken().join(",")}`);

const gen: int32[] = [];
for (const x of source(100).map((v: int32): int32 => v * 2).take(3)) gen.push(x);
log.push(`limit-gen ${gen.join(",")}`);
log.push(closedOnce());

const gb: int32[] = [];
for (const x of source(100).map((v: int32): int32 => v * 2)) {
	if (x > 2) break;
	gb.push(x);
}
log.push(`break-gen ${gb.join(",")}`);
log.push(closedOnce());

const thrown: int32[] = [];
let caught = "";
try {
	for (const x of source(100).map((v: int32): int32 => {
		if (v == 3) throw new Error("boom");
		return v * 2;
	}).take(50)) thrown.push(x);
} catch (e) {
	caught = "caught";
}
log.push(`throw ${thrown.join(",")} ${caught}`);
log.push(closedOnce());

log.push(`sums ${sumTake(data, 100)} ${sumTake(data, 3)} ${sumTake([], 5)} ${returnsEarly(data)} ${returnsEarly([1, 2])}`);
log.push(`strings ${["a", "bb", "cc", "d"].values().filter((s: string): boolean => s.length == 2).map((s: string): int32 => s.length * 1).take(2).toArray().join(",")}`);
log.push(`nested ${nested()}`);
console.log(log.join(" | "));
