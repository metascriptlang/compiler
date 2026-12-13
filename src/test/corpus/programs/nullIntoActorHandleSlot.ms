// @stdout: argument absent=true
// @stdout: method absent=true
// @stdout: extension absent=true
// @stdout: closure absent=true
// @stdout: optional absent=true
// @stdout: generic absent=true
// @stdout: actor absent=true
// @stdout: return absent=true
// @stdout: local absent=true
// @stdout: field absent=true
// @stdout: element absent=true
// @stdout: default absent=true
// @stdout: ternary absent=true
// @stdout: present absent=false
// @exit: 0
// @serial
// note: a null stored in an actor-typed slot is the absent handle wherever the slot is: an argument of a function, method, extension, closure or actor method, an optional or generic parameter, a return, a local, a field, an element, a default and a ternary arm. Old compiler: a null argument kept its own type, so the C call passed MS_NIL into the int64 handle and the build failed.

actor Counter {
	peer: Counter | null = null;
	link(p: Counter | null): boolean {
		this.peer = p;
		return this.peer == null;
	}
}

class Box {
	c: Counter | null;
	constructor(c: Counter | null) { this.c = c; }
	put(c: Counter | null): boolean {
		this.c = c;
		return this.c == null;
	}
}

function isAbsent(c: Counter | null): boolean { return c == null; }
function isAbsentOptional(c?: Counter): boolean { return c == null; }
function isAbsentGeneric<T>(x: T | null): boolean { return x == null; }
function isAbsentDefault(c: Counter | null = null): boolean { return c == null; }
function holds(this b: Box, c: Counter | null): boolean { return c == null; }
function none(): Counter | null { return null; }

const isAbsentClosure = (c: Counter | null): boolean => c == null;
const one = new Counter();

async function main(): Promise<void> {
	const box = new Box(one);
	console.log(`argument absent=${isAbsent(null)}`);
	console.log(`method absent=${box.put(null)}`);
	console.log(`extension absent=${box.holds(null)}`);
	console.log(`closure absent=${isAbsentClosure(null)}`);
	console.log(`optional absent=${isAbsentOptional(undefined)}`);
	console.log(`generic absent=${isAbsentGeneric<Counter>(null)}`);
	console.log(`actor absent=${await one.link(null)}`);
	console.log(`return absent=${isAbsent(none())}`);
	let local: Counter | null = one;
	local = null;
	console.log(`local absent=${isAbsent(local)}`);
	const cleared = new Box(null);
	console.log(`field absent=${isAbsent(cleared.c)}`);
	const cells: (Counter | null)[] = [null, one];
	console.log(`element absent=${isAbsent(cells[0])}`);
	console.log(`default absent=${isAbsentDefault()}`);
	console.log(`ternary absent=${isAbsent(cells.length > 5 ? one : null)}`);
	console.log(`present absent=${isAbsent(cells[1])}`);
}

main();
