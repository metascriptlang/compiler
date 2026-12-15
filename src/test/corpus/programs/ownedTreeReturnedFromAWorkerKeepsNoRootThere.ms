// @stdout: nulled 36674 2 x40
// @stdout: replaced 38274 2 x40
// @stdout: actor reply 36674 2 x40
// @stdout: actor reply after await 36674 2 x40
// @exit: 0
// note: a tree moved into a spawn, edited there through a borrow of its kids, and returned is disowned
// only after every release the worker's body makes, so the awaiter frees it with no root entry left
// on the worker; the next field nulled and replaced, and the same tree built and edited in an actor
// and returned as a CALL reply, from a method that runs straight through and from one that awaits first.

import { stop, ExitReason } from "std/actor";

class T {
	id: int32;
	kids: Owned<T>[] = [];
	next: Owned<T> | null = null;
	constructor(id: int32) { this.id = id; }
}
function build(depth: int32, from: int32): T {
	const t = new T(from);
	if (depth > 0) {
		t.kids.push(build(depth - 1, from * 2));
		t.kids.push(build(depth - 1, from * 2 + 1));
		t.next = build(depth - 1, from + 100);
	}
	return t;
}
function sum(t: Readonly<T>): int32 {
	let s = t.id;
	for (const k of t.kids) s += sum(k);
	if (t.next != null) s += sum(t.next);
	return s;
}

actor Grower {
	grow(this: Readonly<Grower>): T {
		const t = build(5, 1);
		t.kids.push(new T(1000));
		t.kids.shift();
		t.next = null;
		return t;
	}
	growAfterWait(this: Readonly<Grower>): T {
		await sleepAsync(1);
		const t = build(5, 1);
		t.kids.push(new T(1000));
		t.kids.shift();
		t.next = null;
		return t;
	}
}

async function roundTrip(replace: boolean): Promise<string> {
	const t = build(5, 1);
	const grown = spawn((): T => {
		t.kids.push(new T(1000));
		t.kids.shift();
		t.next = replace ? new T(1600) : null;
		return t;
	}, { move: [t] });
	const back = await grown;
	return sum(back).toString() + " " + back.kids.length.toString();
}

for (const replace of [false, true]) {
	let last = "";
	let same = 0;
	for (let i = 0; i < 40; i += 1) {
		const got = await roundTrip(replace);
		if (i == 0 || got == last) same += 1;
		last = got;
	}
	console.log(`${replace ? "replaced" : "nulled"} ${last} x${same}`);
}

const g = new Grower();
let reply = "";
let replies = 0;
for (let i = 0; i < 40; i += 1) {
	const back = await g.grow();
	const got = sum(back).toString() + " " + back.kids.length.toString();
	if (i == 0 || got == reply) replies += 1;
	reply = got;
}
console.log(`actor reply ${reply} x${replies}`);
let waited = "";
let waits = 0;
for (let i = 0; i < 40; i += 1) {
	const back = await g.growAfterWait();
	const got = sum(back).toString() + " " + back.kids.length.toString();
	if (i == 0 || got == waited) waits += 1;
	waited = got;
}
console.log(`actor reply after await ${waited} x${waits}`);
stop(g.pid, ExitReason.Normal);
