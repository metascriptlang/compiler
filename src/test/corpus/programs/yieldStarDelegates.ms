// @stdout: gen=56 array=45 two=1212 tree=1234567 generic=a1,a2,b1,b2 break=122 string=x|é|😀
function* inner(n: int32): Iterator<int32> {
	yield n;
	yield n + 1;
}

function* viaGen(): Iterator<int32> {
	yield* inner(5);
}

function* viaArray(): Iterator<int32> {
	yield* [4, 5];
}

function* two(n: int32): Iterator<int32> {
	yield* inner(n);
	yield* inner(n);
}

function* walk(lo: int32, hi: int32): Iterator<int32> {
	if (lo > hi) return;
	const mid = (lo + hi) >> 1;
	yield* walk(lo, mid - 1);
	yield mid;
	yield* walk(mid + 1, hi);
}

function* twice<T>(a: T, b: T): Iterator<T> {
	yield a;
	yield b;
}

function* both<T>(x: T[], y: T[]): Iterator<T> {
	yield* x;
	yield* twice(y[0], y[1]);
}

function* firstTwo(): Iterator<int32> {
	yield* inner(1);
	yield 99;
}

function* letters(): Iterator<string> {
	yield* "xé\u{1F600}";
}

function digits(it: Iterator<int32>): string {
	let s = "";
	for (const v of it) { s = s + String(v); }
	return s;
}

function join(it: Iterator<string>): string {
	let s = "";
	for (const v of it) { s = s == "" ? v : s + "|" + v; }
	return s;
}

function genericJoin(): string {
	let out: string[] = [];
	for (const v of both(["a1", "a2"], ["b1", "b2"])) { out.push(v); }
	return out.join(",");
}

function breakEarly(): string {
	let s = "";
	for (const v of firstTwo()) {
		if (v == 99) break;
		s = s + String(v);
	}
	return s + "2";
}

console.log("gen=" + digits(viaGen()) + " array=" + digits(viaArray()) + " two=" + digits(two(1)) + " tree=" + digits(walk(1, 7)) + " generic=" + genericJoin() + " break=" + breakEarly() + " string=" + join(letters()));
