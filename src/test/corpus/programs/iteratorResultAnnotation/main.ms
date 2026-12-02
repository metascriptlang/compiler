// @xfail(raiser): an IteratorResult stored in a class field leaks at exit on the Raiser, on main too; card 2026-11-12-raiser-iteratorresult-in-a-field-leaks-at-exit
// @stdout: 1 false
// @stdout: a false
// @stdout: 5 bc
// @stdout: 9 false
// @stdout: 1
// note: IteratorResult<T> written as an annotation is the type next() returns, on a local, a return type, a parameter, a field and across a module. Same output on C and JS.
import { firstWord, words } from "./mod";

function* ones(): Iterator<int32> { yield 1; }

function take(r: IteratorResult<int32>): string {
	return r.value.toString() + " " + r.done.toString();
}

class Holder {
	last: IteratorResult<int32>;
	constructor(it: Iterator<int32>) { this.last = it.next(); }
}

const local: IteratorResult<int32> = ones().next();
console.log(local.value, local.done);

const w: IteratorResult<string> = firstWord();
console.log(w.value, w.done);

const it = words();
it.next();
const second: IteratorResult<string> = it.next();
console.log(second.value.length + 3, second.value);

function* nine(): Iterator<int32> { yield 9; }
console.log(take(nine().next()));
console.log(new Holder(ones()).last.value);
