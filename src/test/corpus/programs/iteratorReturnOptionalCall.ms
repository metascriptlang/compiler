// @stdout: counter 1 true true
// @stdout: generator true true
// @stdout: absent true
// @stdout: text true
// note: `it.return?.()` calls the optional `return` of an `Iterator<T>` and yields `IteratorResult<T> | null`: a hand-written iterator with a `return` closes and answers, a generator answers, and an iterator whose `return` is null answers null. Same output on every backend.

class Counter {
	n: int32 = 0;
	closed = false;
	next(): IteratorResult<int32> { this.n++; return { value: this.n, done: this.n > 3 }; }
	finish(): IteratorResult<int32> { this.closed = true; return { value: 0, done: true }; }
}

const c = new Counter();
const hand: Iterator<int32> = { next: () => c.next(), return: () => c.finish() };
const first = hand.next();
const closed = hand.return?.();
console.log("counter", first.value, closed != null && closed.done, c.closed);

function* two(): Generator<int32> { yield 1; yield 2; }
const g = two();
g.next();
const stopped = g.return?.();
console.log("generator", stopped != null, stopped != null && stopped.done);

const bare: Iterator<int32> = { next: () => ({ value: 1, done: false }), return: null };
console.log("absent", bare.return?.() == null);

function* words(): Generator<string> { yield "a"; yield "b"; }
const w = words();
w.next();
const wr = w.return?.();
console.log("text", wr != null && wr.done);
