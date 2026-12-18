// An actor replies with a copy or a fresh value, and the caller's writes stay its own
//
// INVARIANT (ULTRALOCK V0, V1, V2): a reply that is a number, a string, a plain struct, a Result
//   of those, or a value built for the reply (`new`, a literal, a spread of numbers, a local nothing else
//   keeps) crosses, moved whole or by a field; so does a field of a parameter every caller moved in,
//   which the method owns, after the method rebinds it within its own graph. A plain value (a Vec of scalars,
//   a struct or a Result of those) crosses in every spelling, the actor's own field included, because every
//   store of it copies the buffer, as the reference isolates any expression whose type holds no ref. An Arc<T>
//   reply: actorReplyArcRuns.ms. The actor's own state is refused: actorReplyStateRejects.ms.
//
// RED MEANS: the reply rule refuses a copy, or a caller's write reaches the actor's state.
//
// GUARD-JS

import { stop, ExitReason } from "std/actor";

class Node { hits: int32 = 0; name: string = "n"; }
struct Pair { a: int32; b: string; }
class Link { next: Link | null = null; hits: int32 = 0; }
struct Snap { bytes: Vec<uint8>; seq: int64; }
struct Mixed { body: Node; bytes: Vec<uint8>; }
class Io { n: int32 = 0; }
function snapR(this io: Io): Result<Vec<uint8>, string> { let b: Vec<uint8> = []; b.push(io.n as uint8); io.n += 1; return Result.ok(b); }

actor Scene {
	top: Node = new Node();
	hits: int32[] = [1, 2];
	keys: Vec<uint8> = [1, 2];
	io: Io = new Io();
	count(): int32 { return this.top.hits; }
	name(): string { return this.top.name; }
	pair(): Pair { return { a: this.top.hits, b: this.top.name }; }
	result(): Result<int32, string> { return Result.ok(this.top.hits); }
	fresh(): Node { return new Node(); }
	copyOf(): Node {
		const n = new Node();
		n.hits = this.top.hits;
		n.name = this.top.name;
		return n;
	}
	list(): int32[] { return [...this.hits]; }
	bump(): int32 { this.top.hits = this.top.hits + 1; return this.top.hits; }
	keyList(): Vec<uint8> { return this.keys; }
	keysIn(): Snap { return { bytes: this.keys, seq: 1 }; }
	keyRead(): int32 { return this.keys[0] as int32; }
	pushedState(): Vec<Vec<uint8>> {
		let out: Vec<Vec<uint8>> = [];
		out.push(this.keys);
		return out;
	}
	snapPart(): Snap | null {
		let got = this.io.snapR();
		if (!got.ok) { return null; }
		return { bytes: move got.value, seq: 1 };
	}
	snapTyped(): Snap | null {
		let got = this.io.snapR();
		if (!got.ok) { return null; }
		const s: Snap = { bytes: move got.value, seq: 2 };
		return s;
	}
	snapCopy(): Snap {
		let got = this.io.snapR();
		return { bytes: got.ok ? got.value : [], seq: 3 };
	}
	resultWhole(): Result<Vec<uint8>, string> {
		let got = this.io.snapR();
		return move got;
	}
	resultState(): Result<Vec<uint8>, string> { return this.io.snapR(); }
	mixed(): Mixed | null {
		let got = this.io.snapR();
		if (!got.ok) { return null; }
		const m: Mixed = { body: new Node(), bytes: move got.value };
		return m;
	}
	movedLocal(): Link {
		const a = new Link();
		a.hits = 3;
		return move a;
	}
	movedPart(): Link | null {
		const a = new Link();
		a.next = new Link();
		a.next!.hits = 4;
		return move a.next;
	}
	movedParam(x: Link): Link | null { return move x.next; }
	rebound(x: Link): Link | null {
		x = x.next!;
		return move x.next;
	}
}

async function main(): Promise<void> {
	const s = new Scene();
	await s.bump();
	const c = await s.copyOf();
	c.hits = 100;
	const xs = await s.list();
	xs[0] = 100;
	const f = await s.fresh();
	f.hits = 7;
	const p = await s.pair();
	const r = await s.result();
	const n = await s.count();
	const nm = await s.name();
	const ml = await s.movedLocal();
	const mp = await s.movedPart();
	const p1 = new Link();
	p1.next = new Link();
	p1.next!.hits = 5;
	const mq = await s.movedParam(move p1);
	const p2 = new Link();
	p2.next = new Link();
	p2.next!.next = p2;
	p2.hits = 6;
	const rb = await s.rebound(move p2);
	let kl = await s.keyList();
	kl[0] = 50;
	let ki = await s.keysIn();
	ki.bytes[0] = 51;
	let ps = await s.pushedState();
	ps[0][0] = 52;
	const k0 = await s.keyRead();
	const sp = await s.snapPart();
	const st = await s.snapTyped();
	const sc = await s.snapCopy();
	const rw = await s.resultWhole();
	const rs = await s.resultState();
	const mx = await s.mixed();
	stop(s.pid, ExitReason.Normal);
	if (k0 != 1 || kl[1] != 2 || ki.bytes[1] != 2 || ps[0][1] != 2) throw new Error(`state copy: ${k0}`);
	if (sp!.bytes[0] != 0 || st!.bytes[0] != 1 || sc.bytes[0] != 2 || !rw.ok || rw.value[0] != 3 || !rs.ok || rs.value[0] != 4 || mx!.bytes[0] != 5) throw new Error(`value part: ${sp!.bytes[0]} ${st!.bytes[0]} ${sc.bytes[0]} ${mx!.bytes[0]}`);
	if (ml.hits != 3 || mp!.hits != 4 || mq!.hits != 5 || rb!.hits != 6) throw new Error(`moved reply: ${ml.hits} ${mp!.hits} ${mq!.hits} ${rb!.hits}`);
	if (n != 1 || c.hits != 100 || xs.length != 2 || p.a != 1 || !r.ok || p.b != "n" || nm != "n") throw new Error(`reply: n=${n} p=${p.a}`);
	console.log("GUARD-OK");
}

await main();
