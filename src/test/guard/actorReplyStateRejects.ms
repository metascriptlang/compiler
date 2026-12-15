// An actor's reply never carries a reference the actor still reaches
//
// INVARIANT (ULTRALOCK V0, V2): a reply crosses to the caller's thread, so it is a COPY, a fresh
//   value nothing in the actor keeps, or an Arc<T>; a field path of 'this' is none of them.
//
// WHAT IT CATCHES: a reply of the actor's own state: a class field, a nullable class field, an
//   array field, a local alias of a field, a fallback between two of its fields, a fresh local the
//   actor also stored, replied with or without `move` and whole or by a field, a field of a moved-in
//   parameter the actor stored (measured 2026-12-14 on msc 122b98c85300: the moves compiled), a field
//   moved out while another field still holds the same object, a field of a fresh local moved out
//   while a sibling field of that local still holds it (2026-12-15: it compiled and the caller's
//   free stopped on an M1 owner violation), and a
//   generic method whose replies no per-type check reaches. The caller
//   would then write what the actor reads, from another thread.
//
// RED MEANS: one of the shapes compiled. Accepted neighbours: actorReplyCopiesRun.ms.
//
// GUARD-JS
// GUARD-CHECK-FAIL the reply of 'root' may cross to the caller while the actor still reaches it — it replies with 'this.top', which stays in the actor; reply with a copy
// GUARD-CHECK-FAIL the reply of 'maybe' may cross to the caller while the actor still reaches it — it replies with 'this.last'
// GUARD-CHECK-FAIL the reply of 'all' may cross to the caller while the actor still reaches it — it replies with 'this.hits'
// GUARD-CHECK-FAIL the reply of 'pick' may cross to the caller while the actor still reaches it — it replies with a value
// GUARD-CHECK-FAIL the reply of 'alias' may cross to the caller while the actor still reaches it — 'r' is not the sole owner
// GUARD-CHECK-FAIL the reply of 'kept' may cross to the caller while the actor still reaches it — 'n' is not the sole owner
// GUARD-CHECK-FAIL the reply of 'wrapped' may cross to the caller while the actor still reaches it — it replies with 'this.top'
// GUARD-CHECK-FAIL the reply of 'wrappedAlias' may cross to the caller while the actor still reaches it — 'r' is not the sole owner
// GUARD-CHECK-FAIL the reply of 'refs' may cross to the caller while the actor still reaches it
// GUARD-CHECK-FAIL the reply of 'holder' may cross to the caller while the actor still reaches it
// GUARD-CHECK-FAIL the reply of 'pushedState' may cross to the caller while the actor still reaches it
// GUARD-CHECK-FAIL the reply of 'taken' may cross to the caller while the actor still reaches it — 'this.last' is reached through 'this'
// GUARD-CHECK-FAIL the reply of 'storedMoved' may cross to the caller while the actor still reaches it — 'n' is not the sole owner — it is assigned to 'this.last'
// GUARD-CHECK-FAIL the reply of 'storedPart' may cross to the caller while the actor still reaches it — 'n.next' is not the sole owner — it is assigned to 'this.last'
// GUARD-CHECK-FAIL the reply of 'keptParam' may cross to the caller while the actor still reaches it — 'x.next' is not the sole owner — it is assigned to 'this.last'
// GUARD-CHECK-FAIL the reply of 'keptParamPart' may cross to the caller while the actor still reaches it — 'x.next' is not the sole owner — it is assigned to 'this.last'
// GUARD-CHECK-FAIL the reply of 'siblingKept' may cross to the caller while the actor still reaches it — 'n.next' is not the sole owner — the value assigned into 'n.prev'
// GUARD-CHECK-FAIL actor method 'echo' is generic, so the reply of each instance cannot be checked before it crosses to the caller

import { stop, ExitReason } from "std/actor";

class Node { hits: int32 = 0; next: Node | null = null; prev: Node | null = null; }
struct Holder { n: Node; tag: int32; }
struct Reply { tag: int32; body: Node | null; }

actor Scene {
	top: Node = new Node();
	last: Node | null = null;
	hits: int32[] = [];
	keys: Vec<uint8> = [1, 2];
	root(): Node { return this.top; } // GUARD-REFUSED
	maybe(): Node | null { return this.last; } // GUARD-REFUSED
	all(): int32[] { return this.hits; } // GUARD-REFUSED
	pick(): Node { return this.top.next ?? this.top; } // GUARD-REFUSED
	alias(): Node {
		const r = this.top;
		return r; // GUARD-REFUSED
	}
	wrapped(): Result<Node, string> { return Result.ok(this.top); } // GUARD-REFUSED
	wrappedAlias(): Result<Node, string> {
		const r = this.top;
		return Result.ok(r); // GUARD-REFUSED
	}
	refs(): Vec<Node> {
		let out: Vec<Node> = [];
		out.push(this.top);
		return out; // GUARD-REFUSED
	}
	holder(): Vec<Holder> {
		let out: Vec<Holder> = [];
		out.push({ n: this.top, tag: 1 });
		return out; // GUARD-REFUSED
	}
	pushedState(): Vec<Vec<uint8>> {
		let out: Vec<Vec<uint8>> = [];
		out.push(this.keys);
		return out; // GUARD-REFUSED
	}
	echo<T>(x: T): T { return x; } // GUARD-REFUSED
	kept(): Node {
		const n = new Node();
		this.last = n;
		return n; // GUARD-REFUSED
	}
	storedMoved(): Node {
		const n = new Node();
		this.last = n;
		return move n; // GUARD-REFUSED
	}
	storedPart(): Node | null {
		const n = new Node();
		n.next = new Node();
		this.last = n;
		return move n.next; // GUARD-REFUSED
	}
	keptParam(x: Node): Node | null {
		this.last = x;
		return move x.next; // GUARD-REFUSED
	}
	keptParamPart(x: Node): Reply {
		this.last = x.next;
		return { tag: 1, body: move x.next }; // GUARD-REFUSED
	}
	siblingKept(): Reply {
		const n = new Node();
		n.next = new Node();
		n.prev = n.next;
		return { tag: 1, body: move n.next }; // GUARD-REFUSED
	}
	taken(): Node | null {
		this.top = this.last!;
		return move this.last; // GUARD-REFUSED
	}
}

const s = new Scene();
console.log((await s.root()).hits);
stop(s.pid, ExitReason.Normal);
