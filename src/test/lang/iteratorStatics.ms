struct Point {
	x: int32;
	y: int32;
}

function counter(name: string, n: int32, log: string[]): Iterator<int32> {
	let k: int32 = 0;
	return {
		next: () => {
			log.push(`${name}.next`);
			if (k >= n) return { value: 0, done: true };
			k += 1;
			return { value: k, done: false };
		},
		return: () => {
			log.push(`${name}.return`);
			return { value: 0, done: true };
		},
	};
}

function failingNext(log: string[]): Iterator<int32> {
	return {
		next: () => {
			log.push("f.next");
			throw new Error("source failed");
		},
		return: () => {
			log.push("f.return");
			return { value: 0, done: true };
		},
	};
}

function messageOf(body: () => void): string {
	try {
		body();
	} catch (e) {
		return e.message;
	}
	return "no throw";
}

test "iterator concat: opens each source lazily and in order, closing none that finish" {
	const log: string[] = [];
	const c = Iterator.concat<int32>(counter("a", 2, log), counter("b", 1, log));
	assert log.length == 0;
	assert c.toArray().join(",") == "1,2,1";
	assert log.join(",") == "a.next,a.next,a.next,b.next,b.next";
}

test "iterator concat: an early exit closes only the source that is open" {
	const log: string[] = [];
	const r = Iterator.concat<int32>(counter("a", 3, log), counter("b", 3, log)).take(2).toArray();
	assert r.join(",") == "1,2";
	assert log.join(",") == "a.next,a.next,a.return";
}

test "iterator concat: an early exit in the second source leaves the first untouched" {
	const log: string[] = [];
	const r = Iterator.concat<int32>(counter("a", 1, log), counter("b", 3, log)).take(2).toArray();
	assert r.join(",") == "1,1";
	assert log.join(",") == "a.next,a.next,b.next,b.return";
}

test "iterator concat: a source whose next throws is not closed and later sources never open" {
	const log: string[] = [];
	assert messageOf((): void => {
		Iterator.concat<int32>(counter("a", 1, log), failingNext(log), counter("c", 1, log)).toArray();
	}) == "source failed";
	assert log.join(",") == "a.next,a.next,f.next";
}

test "iterator concat: no sources is empty and string elements concatenate" {
	assert Iterator.concat<int32>().toArray().length == 0;
	const words: string[] = ["x", "y"];
	const more: string[] = ["z"];
	const r = Iterator.concat<string>(words.values(), more.values()).toArray();
	assert r.join(",") == "x,y,z";
}

test "iterator concat: composes with the helpers" {
	const log: string[] = [];
	const r = Iterator.concat<int32>(counter("a", 2, log), counter("b", 2, log))
		.map((x: int32, i: number): int32 => x * 10)
		.toArray();
	assert r.join(",") == "10,20,10,20";
}

function rows<T>(r: T[][]): string {
	const out: string[] = [];
	for (const row of r) out.push(row.join(","));
	return out.join("|");
}

test "iterator zip: shortest is the default and closes the others when one finishes" {
	const log: string[] = [];
	const r = Iterator.zip<int32>([counter("a", 2, log), counter("b", 3, log)]).toArray();
	assert rows(r) == "1,1|2,2";
	assert log.join(",") == "a.next,b.next,a.next,b.next,a.next,b.return";
}

test "iterator zip: the finishing source is not closed, the others are" {
	const log: string[] = [];
	const r = Iterator.zip<int32>([counter("a", 3, log), counter("b", 1, log)]).toArray();
	assert rows(r) == "1,1";
	assert log.join(",") == "a.next,b.next,a.next,b.next,a.return";
}

test "iterator zip longest: finished sources are padded and never pulled again" {
	const log: string[] = [];
	const r = Iterator.zip<int32>(
		[counter("a", 1, log), counter("b", 2, log)],
		{ mode: "longest", padding: [0, 9] },
	).toArray();
	assert rows(r) == "1,1|0,2";
	assert log.join(",") == "a.next,b.next,a.next,b.next,b.next";
}

test "iterator zip: a for-of that keeps every pair in an outer array sees each pair intact" {
	const kept: int32[][] = [];
	for (const pair of Iterator.zip<int32>([[1, 2, 3].values(), [10, 20, 30].values()])) kept.push(pair);
	assert rows(kept) == "1,10|2,20|3,30";
	const words: string[][] = [];
	for (const pair of Iterator.zip<string>([["a", "b"].values(), ["x", "y"].values()])) words.push(pair);
	assert rows(words) == "a,x|b,y";
}

test "iterator zip: a pair held across the next step keeps its values" {
	const it = Iterator.zip<int32>([[1, 2, 3].values(), [10, 20, 30].values()]);
	const r1 = it.next();
	const r2 = it.next();
	const r3 = it.next();
	assert r1.value.join(",") == "1,10";
	assert r2.value.join(",") == "2,20";
	assert r3.value.join(",") == "3,30";
}

test "iterator zip: a pair held after the loop keeps its values" {
	let held: int32[] = [];
	let total: int32 = 0;
	for (const pair of Iterator.zip<int32>([[1, 2, 3].values(), [10, 20, 30].values()])) {
		if (pair[0] == 2) held = pair;
		total += pair[0] * pair[1];
	}
	assert held.join(",") == "2,20";
	assert total == 10 + 40 + 90;
}

test "iterator zip longest: a pair kept from before the padding starts is not overwritten by it" {
	const kept: int32[][] = [];
	for (const pair of Iterator.zip<int32>([[1, 2].values(), [10].values()], { mode: "longest", padding: [0, -1] })) kept.push(pair);
	assert rows(kept) == "1,10|2,-1";
}

test "iterator zip longest: a consumer that keeps nothing reads padded rows in order" {
	let seen = "";
	for (const pair of Iterator.zip<int32>([[1, 2, 3].values(), [10].values()], { mode: "longest", padding: [0, -1] })) seen += pair.join(",") + ";";
	assert seen == "1,10;2,-1;3,-1;";
}

test "iterator zip longest: missing padding fails at the call and closes every source in reverse" {
	const log: string[] = [];
	assert messageOf((): void => {
		Iterator.zip<int32>([counter("a", 1, log), counter("b", 1, log)], { mode: "longest" });
	}) == "zip: mode longest needs one padding value per iterator";
	assert log.join(",") == "b.return,a.return";
}

test "iterator zip strict: equal lengths finish without a close" {
	const log: string[] = [];
	const r = Iterator.zip<int32>(
		[counter("a", 1, log), counter("b", 1, log)],
		{ mode: "strict" },
	).toArray();
	assert rows(r) == "1,1";
	assert log.join(",") == "a.next,b.next,a.next,b.next";
}

test "iterator zip strict: the first source finishing early throws and closes the rest" {
	const log: string[] = [];
	assert messageOf((): void => {
		Iterator.zip<int32>([counter("a", 1, log), counter("b", 2, log)], { mode: "strict" })
			.toArray();
	}) == "zip: iterators have different lengths";
	assert log.join(",") == "a.next,b.next,a.next,b.next,b.return";
}

test "iterator zip strict: a later source finishing early throws and closes the first" {
	const log: string[] = [];
	assert messageOf((): void => {
		Iterator.zip<int32>([counter("a", 2, log), counter("b", 1, log)], { mode: "strict" })
			.toArray();
	}) == "zip: iterators have different lengths";
	assert log.join(",") == "a.next,b.next,a.next,b.next,a.return";
}

test "iterator zip: an early exit closes every source in reverse order" {
	const log: string[] = [];
	const r = Iterator.zip<int32>([counter("a", 3, log), counter("b", 3, log), counter("c", 3, log)])
		.take(1)
		.toArray();
	assert rows(r) == "1,1,1";
	assert log.join(",") == "a.next,b.next,c.next,c.return,b.return,a.return";
}

test "iterator zip: a source whose next throws is not closed and the others are, in reverse" {
	const log: string[] = [];
	assert messageOf((): void => {
		Iterator.zip<int32>([counter("a", 3, log), failingNext(log), counter("c", 3, log)])
			.toArray();
	}) == "source failed";
	assert log.join(",") == "a.next,f.next,c.return,a.return";
}

test "iterator zip: no sources is empty" {
	const none: Iterator<int32>[] = [];
	assert Iterator.zip<int32>(none).toArray().length == 0;
}

test "iterator zip: string and struct elements, and zip of zips" {
	const left: string[] = ["a", "b", "c"];
	const right: string[] = ["x"];
	const s = Iterator.zip<string>(
		[left.values(), right.values()],
		{ mode: "longest", padding: ["-", "-"] },
	).toArray();
	assert rows(s) == "a,x|b,-|c,-";
	const ps: Point[] = [{ x: 1, y: 2 }, { x: 3, y: 4 }];
	const qs: Point[] = [{ x: 5, y: 6 }, { x: 7, y: 8 }];
	const pairs = Iterator.zip<Point>([ps.values(), qs.values()]).toArray();
	assert pairs.length == 2 && pairs[1][0].y == 4 && pairs[1][1].x == 7;
	const log: string[] = [];
	const inner = Iterator.zip<int32>([counter("a", 2, log), counter("b", 2, log)]);
	const outer = Iterator.zip<int32[]>([inner, [[7], [8]].values()]).toArray();
	assert outer.length == 2 && outer[1][0].join(",") == "2,2" && outer[1][1].join(",") == "8";
}

function firstOf(it: Iterator<number>, n: number): string {
	return it.take(n).toArray().join(",");
}

test "iterator range: end is exclusive by default and the step follows the direction" {
	assert firstOf(Iterator.range(0, 5), 20) == "0,1,2,3,4";
	assert firstOf(Iterator.range(5, 0), 20) == "5,4,3,2,1";
	assert firstOf(Iterator.range(0, 10, 3), 20) == "0,3,6,9";
	assert firstOf(Iterator.range(10, 0, -4), 20) == "10,6,2";
	assert firstOf(Iterator.range(0, 0), 20) == "";
}

test "iterator range: inclusive yields end only when a step lands on it" {
	assert firstOf(Iterator.range(0, 5, { inclusive: true }), 20) == "0,1,2,3,4,5";
	assert firstOf(Iterator.range(5, 0, { inclusive: true }), 20) == "5,4,3,2,1,0";
	assert firstOf(Iterator.range(0, 10, { step: 3, inclusive: true }), 20) == "0,3,6,9";
	assert firstOf(Iterator.range(0, 9, { step: 3, inclusive: true }), 20) == "0,3,6,9";
	assert firstOf(Iterator.range(10, 0, { step: -5, inclusive: true }), 20) == "10,5,0";
	assert firstOf(Iterator.range(0, 0, { inclusive: true }), 20) == "0";
	assert firstOf(Iterator.range(0, 5, { step: 2 }), 20) == "0,2,4";
}

test "iterator range: a step against the direction is empty and a zero step needs start == end" {
	assert firstOf(Iterator.range(0, 5, -1), 20) == "";
	assert firstOf(Iterator.range(5, 0, 1), 20) == "";
	assert firstOf(Iterator.range(3, 3, 0), 20) == "";
	assert firstOf(Iterator.range(3, 3, { step: 0, inclusive: true }), 20) == "3";
	assert messageOf((): void => {
		Iterator.range(0, 5, 0);
	}) == "step must not be zero";
}

test "iterator range: floating-point steps compute start + step * i, not repeated addition" {
	assert firstOf(Iterator.range(0, 1, 0.1), 20)
		== "0,0.1,0.2,0.30000000000000004,0.4,0.5,0.6000000000000001,0.7000000000000001,0.8,0.9";
	assert firstOf(Iterator.range(0, 1, { step: 0.1, inclusive: true }), 20).endsWith(",0.9,1");
	assert firstOf(Iterator.range(-1, 1, 0.5), 20) == "-1,-0.5,0,0.5";
	assert firstOf(Iterator.range(0, 1, { step: 0.3, inclusive: true }), 20) == "0,0.3,0.6,0.8999999999999999";
}

test "iterator range: the trip count stops where testing each value against end stops" {
	assert firstOf(Iterator.range(1.2, 2.2, 0.1), 20).split(",").length == 10;
	assert firstOf(Iterator.range(1.2, 2.2, { step: 0.1, inclusive: true }), 20).endsWith(",2.1,2.2");
	assert firstOf(Iterator.range(9007199254740992, 9007199254740996, 1), 20)
		== "9007199254740992,9007199254740992,9007199254740994";
	assert firstOf(Iterator.range(1, 0.2, { step: -0.2, inclusive: true }), 20).split(",").length == 4;
}

test "iterator range: an infinite end is lazy and the iterator composes with the helpers" {
	assert firstOf(Iterator.range(0, Infinity), 4) == "0,1,2,3";
	assert firstOf(Iterator.range(0, Infinity, 5), 3) == "0,5,10";
	assert firstOf(Iterator.range(0, -Infinity), 3) == "0,-1,-2";
	assert firstOf(Iterator.range(0, -Infinity, 1), 3) == "";
	assert Iterator.range(0, 6).filter((x: number): boolean => x % 2 == 0).sum() == 6;
}

test "iterator range: bad arguments throw when called, before any element is read" {
	assert messageOf((): void => {
		Iterator.range(NaN, 1);
	}) == "start must not be NaN";
	assert messageOf((): void => {
		Iterator.range(0, NaN);
	}) == "end must not be NaN";
	assert messageOf((): void => {
		Iterator.range(Infinity, 1);
	}) == "start must be finite";
	assert messageOf((): void => {
		Iterator.range(0, 1, NaN);
	}) == "step must not be NaN";
	assert messageOf((): void => {
		Iterator.range(0, 1, { step: Infinity });
	}) == "step must be finite";
}
