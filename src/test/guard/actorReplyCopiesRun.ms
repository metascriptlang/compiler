// An actor replies with a copy or a fresh value, and the caller's writes stay its own
//
// INVARIANT (ULTRALOCK V0, V1, V2): a reply that is a number, a string, a plain struct, a Result
//   of those, or a value built for the reply (`new`, a literal, a spread of numbers, a local nothing else
//   keeps) crosses, moved whole or by a field; so does a field of a parameter every caller moved in,
//   which the method owns, after the method rebinds it within its own graph. An Arc<T> reply: actorReplyArcRuns.ms. The actor's own state is refused:
//   actorReplyStateRejects.ms.
//
// RED MEANS: the reply rule refuses a copy, or a caller's write reaches the actor's state.
//
// GUARD-JS

import { stop, ExitReason } from "std/actor";

class Node { hits: int32 = 0; name: string = "n"; }
struct Pair { a: int32; b: string; }
class Link { next: Link | null = null; hits: int32 = 0; }

actor Scene {
	top: Node = new Node();
	hits: int32[] = [1, 2];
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
	stop(s.pid, ExitReason.Normal);
	if (ml.hits != 3 || mp!.hits != 4 || mq!.hits != 5 || rb!.hits != 6) throw new Error(`moved reply: ${ml.hits} ${mp!.hits} ${mq!.hits} ${rb!.hits}`);
	if (n != 1 || c.hits != 100 || xs.length != 2 || p.a != 1 || !r.ok || p.b != "n" || nm != "n") throw new Error(`reply: n=${n} p=${p.a}`);
	console.log("GUARD-OK");
}

await main();
