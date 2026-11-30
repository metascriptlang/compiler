// An actor reads an argument an awaited CALL lends it, by every route that neither writes nor keeps it
//
// INVARIANT (ULTRALOCK V6, V5, V1): the lent parameter is a read-only view for the call. Reading
//   it is free: directly, through a helper that writes only what the actor owns, in a callback
//   the call runs before it returns, into a container that dies with the call, across an await
//   the method itself makes, through a helper whose result is a fresh value, and by lending it on
//   to another actor in a CALL the method awaits (the lend covers the receiver's nested work). A
//   scalar read out of it is a COPY the actor keeps, also inside a function it stores.
//
// RED MEANS: the lent-parameter refusal (actorLentParamRejects.ms) also catches a reader, so an
//   actor that only reads what it is lent no longer compiles.
//
// GUARD-JS

import { stop, ExitReason } from "std/actor";

class Box { n: int32 = 0; }
class Bag { items: Box[] = []; }
class Holder { inner: Box | null = null; count: int32 = 0; }
class Tally { total: int32 = 0; add(b: Box): void { this.total = this.total + b.n; } }

function addInto(t: Tally, b: Box): void { t.total = t.total + b.n; }
function copyOf(b: Box): Box { const c = new Box(); c.n = b.n; return c; }
async function later(b: Box): Promise<int32> { await sleepAsync(1); return b.n; }

actor Leaf {
	read(b: Box): int32 { return b.n; }
}

actor Reader {
	leaf: Leaf = new Leaf();
	tally: Tally = new Tally();
	copy: Box | null = null;
	get: (() => int32) | null = null;
	read(b: Box): int32 { return b.n; }
	viaHelper(b: Box): int32 { addInto(this.tally, b); return this.tally.total; }
	viaMethod(b: Box): int32 { this.tally.add(b); return this.tally.total; }
	inCallback(bag: Bag): int32 { return bag.items.some((x: Box): boolean => x.n == 3) ? 3 : 0; }
	scratch(b: Box): int32 { const h = new Holder(); h.inner = b; h.count = 1; const xs: Box[] = []; xs.push(b); return h.count + xs.length; }
	keepsCopy(b: Box): int32 { this.copy = copyOf(b); const n = b.n; this.get = (): int32 => n; return this.copy!.n; }
	awaits(b: Box): int32 { await sleepAsync(1); const v = await later(copyOf(b)); return v + b.n; }
	forwards(b: Box): int32 { return await this.leaf.read(b); }
	kept(): int32 { return this.copy!.n + this.get!(); }
}

async function main(): Promise<void> {
	const r = new Reader();
	const b = new Box();
	b.n = 3;
	const bag = new Bag();
	bag.items.push(b);
	const t = await r.read(b) + await r.viaHelper(b) + await r.viaMethod(b) + await r.inCallback(bag) + await r.scratch(b) + await r.keepsCopy(b) + await r.awaits(b) + await r.forwards(b);
	b.n = 9;
	const kept = await r.kept();
	stop(r.pid, ExitReason.Normal);
	if (t != 3 + 3 + 6 + 3 + 2 + 3 + 6 + 3 || kept != 6) throw new Error(`lent reads: t=${t} kept=${kept}`);
	console.log("GUARD-OK");
}

await main();
