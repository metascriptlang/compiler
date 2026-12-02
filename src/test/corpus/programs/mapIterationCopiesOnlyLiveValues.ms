// @skip-js: C-only by design: onCopy counts the copies the DRC makes; JS has no copy hook
// @stdout: Map keys stepped by hand: 3, 0 copies
// @stdout: Map pairs stepped by hand: 6, 3 copies
// @stdout: Map built from a Map: 3, 3 copies
// @stdout: Map keys stepped through a view: 3, 0 copies
// @stdout: HashMap keys stepped by hand: 3, 0 copies
// @stdout: HashMap pairs stepped by hand: 6, 3 copies
// @stdout: HashMap built from a HashMap: 3, 3 copies
// note: a table's iterators read each slot in place: stepping the keys copies no value, stepping the pairs or building a table from another copies each stored value once, and an empty slot of a HashMap is never copied.
let copies: int32 = 0;

struct Tag {
	id: int32;
}

function onDestroy(this tag: Tag): void {}

function onCopy(this ref dest: Tag, source: Tag): void {
	dest.id = source.id;
	copies += 1;
}

function report(what: string, result: int32): void {
	console.log(`${what}: ${result}, ${copies} copies`);
	copies = 0;
}

function count(keys: Iterator<string>): int32 {
	let seen: int32 = 0;
	let step = keys.next();
	while (!step.done) {
		seen += 1;
		step = keys.next();
	}
	return seen;
}

function idSum(pairs: Iterator<[string, Tag]>): int32 {
	let sum: int32 = 0;
	let step = pairs.next();
	while (!step.done) {
		sum += step.value[1].id;
		step = pairs.next();
	}
	return sum;
}

function countThroughView(m: Readonly<Map<string, Tag>>): int32 {
	let seen: int32 = 0;
	const keys = m.toItems();
	let step = keys.next();
	while (!step.done) {
		seen += 1;
		step = keys.next();
	}
	return seen;
}

function orderedMap(): void {
	const m = new Map<string, Tag>();
	m.set("a", { id: 1 });
	m.set("b", { id: 2 });
	m.set("c", { id: 3 });
	copies = 0;
	report("Map keys stepped by hand", count(m.toItems()));
	report("Map pairs stepped by hand", idSum(m.toPairs()));
	report("Map built from a Map", new Map<string, Tag>(m).size);
	report("Map keys stepped through a view", countThroughView(m));
}

function hashMap(): void {
	const m = new HashMap<string, Tag>();
	m.set("a", { id: 1 });
	m.set("b", { id: 2 });
	m.set("c", { id: 3 });
	copies = 0;
	report("HashMap keys stepped by hand", count(m.toItems()));
	report("HashMap pairs stepped by hand", idSum(m.toPairs()));
	report("HashMap built from a HashMap", new HashMap<string, Tag>(m).size);
}

orderedMap();
hashMap();
