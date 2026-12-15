// nim-guard: a field, element or call moved into an actor method must be isolated.
//
// INVARIANT (ULTRALOCK V2, N5): `move got.data` hands over part of got's graph, so got must be the
//   sole owner of that graph, as when got itself moves: bound only from a fresh value and never
//   aliased before the move. Any other moved operand must be a fresh value.
//
// WHAT IT CATCHES: the actor-argument check covering only `move <name>`, where a field of a local
//   that shares its buffer with a module const or a second struct crossed to the actor's thread
//   with no error (measured 2026-11-06 on msc ad50eb00424), and `move Buffer.copy(p)` crossing
//   while `const k = Buffer.copy(p); move k` was refused; and a destructured binding reported as
//   "declared outside the enclosing function"; and an actor handle beside a shared Buffer making the
//   whole value pass as isolated; and a field of an actor's `this` moved to another actor while a
//   second field held the same object (measured 2026-12-14 on msc 669ce7a5fd82: it compiled); and a
//   local moved into a value built for the actor while another local still held it (2026-12-14 on
//   msc 122b98c85300: it compiled); and a field of a local moved while a sibling field of that local
//   still held it, which a walk that let an owner alias its own fields accepted (2026-12-15).
//
// RED MEANS: one of the shapes below compiles again.
//
// GUARD-CHECK-FAIL cannot move 'got.data': it is not the sole owner — the value bound to 'got'
// GUARD-CHECK-FAIL it is stored in an object literal
// GUARD-CHECK-FAIL cannot move this value: it is not the sole owner
// GUARD-CHECK-FAIL the value destructured into 'data'
// GUARD-CHECK-FAIL cannot move 'r.value': it is not the sole owner — a call with side effects may keep an alias of it
// GUARD-CHECK-FAIL cannot move 'this.held': it is reached through 'this'
// GUARD-CHECK-FAIL cannot move 'a': it is not the sole owner — it is bound to 'k'
// GUARD-CHECK-FAIL cannot move 'a.other': it is not the sole owner — the value assigned into 'a.alias'

struct Read { data: Buffer; }

actor Sink {
	frame(data: Buffer): void { console.log(`frame ${data.length}`); }
}

const keep: Buffer = Buffer.alloc(1);

function fieldOfAShared(sink: Readonly<Sink>): void {
	let got: Read = { data: keep };
	sink.frame(move got.data); // GUARD-REFUSED
}

function fieldStoredTwice(sink: Readonly<Sink>): void {
	let got: Read = { data: Buffer.alloc(1) };
	let other: Read = { data: got.data };
	sink.frame(move got.data); // GUARD-REFUSED
	console.log(other.data.length);
}

function callOfAParameter(sink: Readonly<Sink>, secret: Buffer): void {
	sink.frame(move Buffer.copy(secret)); // GUARD-REFUSED
}

function destructuredFromALiveLocal(sink: Readonly<Sink>): void {
	let got: Read = { data: Buffer.alloc(1) };
	const { data } = got;
	sink.frame(move data); // GUARD-REFUSED
	console.log(got.data.length);
}

struct State { items: int32[]; }

actor Keeper {
	state(s: State): void { console.log(`state ${s.items.length}`); }
}

const sharedItems: int32[] = [1];

function wrap(): Result<State, string> {
	return Result.ok({ items: sharedItems });
}

function resultOfAShared(keeper: Readonly<Keeper>): void {
	const r = wrap();
	if (!r.ok) return;
	keeper.state(move r.value); // GUARD-REFUSED
}

struct Linked { peer: Sink; data: Buffer; }

actor Holder {
	frame(l: Linked): void { console.log(`linked ${l.data.length}`); }
}

function relink(this l: Linked): Linked {
	return { peer: l.peer, data: l.data };
}

function callSharingABufferBesideAnActor(h: Readonly<Holder>, l: Linked): void {
	h.frame(move l.relink()); // GUARD-REFUSED
}

actor MaybeSink {
	frame(data: Buffer | null): void { console.log(`maybe ${data == null ? 0 : data.length}`); }
}

actor Forwarder {
	held: Buffer | null = Buffer.alloc(4);
	alias: Buffer | null = null;
	forward(sink: Readonly<MaybeSink>): void {
		this.alias = this.held;
		sink.frame(move this.held); // GUARD-REFUSED
	}
}

class Wrap { data: Buffer; constructor(data: Buffer) { this.data = data; } }

actor WrapSink {
	take(w: Wrap): void { console.log(`wrap ${w.data.length}`); }
}

function nestedMoveOfAnAlias(sink: Readonly<WrapSink>): void {
	let a = Buffer.alloc(2);
	const k = a;
	sink.take(move new Wrap(move a)); // GUARD-REFUSED
	console.log(k.length);
}

class Cell { other: Cell | null = null; alias: Cell | null = null; n: int32 = 1; }

actor CellSink {
	take(c: Cell | null): void { console.log(`cell ${c == null ? 0 : c.n}`); }
}

function fieldAliasedBySibling(sink: Readonly<CellSink>): void {
	const a = new Cell();
	a.other = new Cell();
	a.alias = a.other;
	sink.take(move a.other); // GUARD-REFUSED
	console.log(a.alias!.n);
}

const s = new Sink();
fieldOfAShared(s);
fieldStoredTwice(s);
callOfAParameter(s, Buffer.alloc(2));
destructuredFromALiveLocal(s);
resultOfAShared(new Keeper());
callSharingABufferBesideAnActor(new Holder(), { peer: s, data: Buffer.alloc(3) });
nestedMoveOfAnAlias(new WrapSink());
fieldAliasedBySibling(new CellSink());
