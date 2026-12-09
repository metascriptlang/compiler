// @stdout: 1
// @stdout: loose true
// @stdout: strict true
// @stdout: print null
// @stdout: 2
// @stdout: y strict true
// @stdout: 1
// @stdout: loose true
// @stdout: strict true
// @stdout: print null
// @stdout: 2
// @stdout: y strict true
// @stdout: inner got 0
// @stdout: 1
// @stdout: inner got 20
// @stdout: 2
// @stdout: inner got 30
// @stdout: true
// @stdout: inner got null true
// @stdout: 1
// @stdout: inner got null true
// @stdout: 2
// @stdout: inner got 30 false
// @stdout: true
function* plain(): Generator<int32, void, null> {
	const x = yield 1;
	console.log("loose " + (x == null));
	console.log("strict " + (x === null));
	console.log("print " + x);
	const y: null = yield 2;
	console.log("y strict " + (y === null));
}

function* delegating(): Generator<int32, void, null> {
	yield* plain();
}

function handMade(): Generator<int32, void, int32> {
	let n = 0;
	return {
		next: (v: int32): IteratorResult<int32> => {
			console.log("inner got " + v);
			n += 1;
			return { value: n, done: n > 2 };
		},
		return: null,
	};
}

function* delegatesToHandMade(): Generator<int32, void, int32> {
	yield* handMade();
}

function handMadeOptional(): Generator<int32, void, int32 | null> {
	let n = 0;
	return {
		next: (v: int32 | null): IteratorResult<int32> => {
			console.log("inner got " + (v == null ? "null" : "" + v) + " " + (v === null));
			n += 1;
			return { value: n, done: n > 2 };
		},
		return: null,
	};
}

function* delegatesToOptional(): Generator<int32, void, int32 | null> {
	yield* handMadeOptional();
}

for (const v of plain()) console.log(v);
for (const v of delegating()) console.log(v);

const a = delegatesToHandMade();
console.log(a.next(10).value);
console.log(a.next(20).value);
console.log(a.next(30).done);

const b = delegatesToOptional();
console.log(b.next(10).value);
console.log(b.next(null).value);
console.log(b.next(30).done);
