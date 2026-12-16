// @stdout: expression 1 x20|field 2 x20|do loop 1 x20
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

class Holder { inner: T; constructor(t: T) { this.inner = t; } }
function hold(depth: int32): Holder { return new Holder(build(depth, 1)); }

actor Grower {
	grow(k: int32): T {
		await sleepAsync(1);
		do {
			const t = build(5, 1);
			t.kids.push(new T(1000));
			t.kids.shift();
			t.next = null;
			return t;
		} while (k > 100);
	}
}

async function fromExpression(): Promise<int32> { const t = await spawn((): T => hold(5).inner); return t.id; }
async function fromField(): Promise<int32> { const t = await spawn((): T => build(5, 1).kids[0]); return t.id; }

const g = new Grower();
let expression: int32 = 0;
let field: int32 = 0;
let loop: int32 = 0;
for (let i: int32 = 0; i < 20; i++) {
	if (await fromExpression() == 1) expression += 1;
	if (await fromField() == 2) field += 1;
	const t = await g.grow(i);
	if (t.id == 1) loop += 1;
}
stop(g.pid, ExitReason.Normal);
console.log(`expression 1 x${expression}|field 2 x${field}|do loop 1 x${loop}`);
