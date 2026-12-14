// @xfail(raiser): the Raiser leaks the Iterator cell a constructor writes into a class field since main 88dc115021c0 (card .inbox/compiler/2026-12-14-raiser-inline-fields-leak-after-first-field-write)
// @stdout: closed
// @stdout: stopped true
// @stdout: closed
// @stdout: field true
// @stdout: fresh true
// @stdout: arrow true
// @stdout: after true
// note: `it.return!()` on a generator calls return with the generator as its receiver on every backend, whether the receiver is a name, a field path, a call result or read inside an arrow body.
function* numbers(): Generator<int32, void, void> {
	try {
		yield 1;
		yield 2;
	} finally {
		console.log("closed");
	}
}

class Holder {
	it: Generator<int32, void, void>;
	constructor() {
		this.it = numbers();
	}
	pick(): Generator<int32, void, void> {
		return this.it;
	}
}

const it = numbers();
it.next();
const stopped = it.return!();
console.log("stopped", stopped.done);

const holder = new Holder();
holder.it.next();
console.log("field", holder.it.return!().done);

console.log("fresh", numbers().return!().done);

const other = numbers();
const close = () => other.return!().done;
console.log("arrow", close());
console.log("after", it.next().done);
