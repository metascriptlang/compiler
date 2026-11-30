// @skip-js: user lifecycle hooks run where the DRC runs; JS has no destructors
// @xfail(raiser): with a user onMoved or onCopy on a struct the Raiser reads 0 from the moved or copied value and ends with exit 139 at scope exit, on the installed build too (`let c = mk(2); const d = move c; d.id` prints 0)
// @stdout: bind copy: copy=1 moved=0 dies=0
// @stdout: bind move: copy=0 moved=1 dies=0
// @stdout: sink copy: copy=1 moved=0 dies=1
// @stdout: sink move: copy=0 moved=1 dies=1
// @stdout: field copy: copy=1 moved=0 dies=0
// @stdout: field move: copy=0 moved=1 dies=0
// @stdout: push copy: copy=1 moved=0 dies=0
// @stdout: return copy: copy=1 moved=0 dies=0
// @stdout: held bind copy: copy=1 moved=0 dies=0
// @stdout: held bind move: copy=0 moved=1 dies=0
// @stdout: held sink copy: copy=1 moved=0 dies=1
// @stdout: held field copy: copy=1 moved=0 dies=0
// @stdout: sink throws: copy=1 moved=0 dies=1
// @stdout: hhhhh caught
struct R { id: int32; }
struct Held { r: R; label: string; }
struct Pair { r: R; n: int32; }
struct Outer { held: Held; n: int32; }

let copies: int32 = 0;
let moved: int32 = 0;
let dies: int32 = 0;

function onDestroy(this ref r: R): void { dies += 1; }
function onCopy(this ref dest: R, src: R): void {
	copies += 1;
	dest.id = src.id;
}
function onMoved(this ref r: R): void {
	moved += 1;
	r.id = 0;
}

function stat(label: string): void {
	console.log(`${label}: copy=${copies} moved=${moved} dies=${dies}`);
	copies = 0;
	moved = 0;
	dies = 0;
}

function mk(id: int32): R { return { id: id }; }
function hold(id: int32): Held {
	return { r: mk(id), label: "h".repeat(id) };
}
function eat(sink r: R): int32 { return r.id; }
function eatHeld(sink h: Held): int32 { return h.r.id + h.label.length; }
function same(r: R): R { return r; }
function eatUnder(sink h: Held, limit: int32): int32 {
	if (h.r.id > limit) throw new Error("over the limit");
	return h.r.id;
}

function plain(): void {
	const a = mk(1);
	const b = a;
	console.log(a.id + b.id);
	stat("bind copy");
	let c = mk(2);
	const d = move c;
	console.log(d.id);
	stat("bind move");
	const e = mk(3);
	console.log(eat(e) + e.id);
	stat("sink copy");
	const f = mk(4);
	console.log(eat(f));
	stat("sink move");
	const g = mk(5);
	const p: Pair = { r: g, n: 1 };
	console.log(g.id + p.n);
	stat("field copy");
	const h = mk(6);
	const q: Pair = { r: h, n: 2 };
	console.log(q.r.id);
	stat("field move");
	const i = mk(7);
	const list: R[] = [];
	list.push(i);
	console.log(i.id + list.length);
	stat("push copy");
	const j = same(i);
	console.log(j.id);
	stat("return copy");
}

function held(): void {
	const a = hold(1);
	let c = hold(2);
	const e = hold(3);
	const f = hold(4);
	stat("held built");
	const b = a;
	console.log(a.label + b.label);
	stat("held bind copy");
	const d = move c;
	console.log(d.label);
	stat("held bind move");
	console.log(eatHeld(e) + e.r.id);
	stat("held sink copy");
	const o: Outer = { held: f, n: 1 };
	console.log(f.label + o.held.label);
	stat("held field copy");
}

function sinkThrows(): void {
	const a = hold(5);
	stat("thrower built");
	let outcome = "returned";
	try {
		console.log(eatUnder(a, 1));
	} catch (err) {
		outcome = "caught";
	}
	stat("sink throws");
	console.log(`${a.label} ${outcome}`);
}

plain();
stat("plain left");
held();
stat("held left");
sinkThrows();
stat("thrower left");
