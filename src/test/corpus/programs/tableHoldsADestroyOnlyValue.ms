// @xfail(raiser): Map.clear replaces its entry Vec, and the Raiser never runs the old elements' onDestroy: card .inbox/compiler/2026-12-02-raiser-overwriting-a-vec-of-hooked-structs-never-runs-the-old-elements-ondestroy
// @skip-js: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: map size 3 has true closed 0
// @stdout: map delete closed 1 sum 2
// @stdout: map overwrite closed 2 sum 3
// @stdout: map grown size 52 closed 2
// @stdout: map clear size 0 closed 54 sum 1735
// @stdout: map end closed 55 sum 1835
// @stdout: hash size 3 has true closed 0
// @stdout: hash delete closed 1 sum 2
// @stdout: hash overwrite closed 2 sum 3
// @stdout: hash grown size 52 closed 2
// @stdout: hash clear size 0 closed 54 sum 1735
// @stdout: hash end closed 55 sum 1835
// @stdout: bag 2 closed 0
// @stdout: bag end closed 2 sum 15

struct R {
	id: int32;
}
let closed: int32 = 0;
let sum: int32 = 0;
function onDestroy(this r: R): void {
	if (r.id == 0) return;
	closed += 1;
	sum += r.id;
}
function mk(id: int32): R {
	return { id: id };
}

class Bag<V> {
	items: Vec<V>;
	constructor() {}
	constructor(source: Array<V>) {
		for (const v of source) this.items.push(v);
	}
	put(sink v: V): void {
		this.items.push(v);
	}
}

function ordered(): void {
	const m = new Map<string, R>();
	m.set("a", mk(1));
	m.set("b", mk(2));
	m.set("c", mk(3));
	console.log(`map size ${m.size} has ${m.has("b")} closed ${closed}`);
	m.delete("b");
	console.log(`map delete closed ${closed} sum ${sum}`);
	m.set("a", mk(4));
	console.log(`map overwrite closed ${closed} sum ${sum}`);
	for (let i: int32 = 10; i < 60; i += 1) m.set(`k${i}`, mk(i));
	console.log(`map grown size ${m.size} closed ${closed}`);
	m.clear();
	console.log(`map clear size ${m.size} closed ${closed} sum ${sum}`);
	m.set("z", mk(100));
}

function hashed(): void {
	const m = new HashMap<string, R>();
	m.set("a", mk(1));
	m.set("b", mk(2));
	m.set("c", mk(3));
	console.log(`hash size ${m.size} has ${m.has("b")} closed ${closed}`);
	m.delete("b");
	console.log(`hash delete closed ${closed} sum ${sum}`);
	m.set("a", mk(4));
	console.log(`hash overwrite closed ${closed} sum ${sum}`);
	for (let i: int32 = 10; i < 60; i += 1) m.set(`k${i}`, mk(i));
	console.log(`hash grown size ${m.size} closed ${closed}`);
	m.clear();
	console.log(`hash clear size ${m.size} closed ${closed} sum ${sum}`);
	m.set("z", mk(100));
}

function bagged(): void {
	const bag = new Bag<R>();
	bag.put(mk(7));
	bag.put(mk(8));
	console.log(`bag ${bag.items.length} closed ${closed}`);
}

ordered();
console.log(`map end closed ${closed} sum ${sum}`);
closed = 0;
sum = 0;
hashed();
console.log(`hash end closed ${closed} sum ${sum}`);
closed = 0;
sum = 0;
bagged();
console.log(`bag end closed ${closed} sum ${sum}`);
