// @stdout: attach true
// @stdout: actor true 4
// @stdout: stored true
// @xfail(raiser): Locked cells are not built on the Raiser VM: "no host bridge for 'msLockedHeldHere'"
// @serial
// note: a Sendable closure that captures a Locked and is stored by an actor runs on the actor's thread
// with the same lock cell it was built with. Before, the closure's copied env held a null lock:
// "panic: member access within null pointer of type 'msTicketLock' runtime/promise/locked.h:201
// msLockedHeldHere" in `lockedRead`, where the same closure called on one thread printed true.
// Variants: an actor capture beside the Locked, and the closure kept in a map owned by an object the
// actor holds.
import { lockedRead } from "std/core/promise";

struct Gate { open: boolean; }
actor Counter {
	n: int32 = 0;
	add(k: int32): void { this.n += k; }
	read(): int32 { return this.n; }
}
type Sink = Sendable<(text: string) => boolean>;

class Core {
	sink: Sink | null = null;
	sinks: Map<string, Sink> = new Map();
	fire(): boolean {
		const s = this.sink;
		if (s == null) { return false; }
		return s("x");
	}
	fireNamed(name: string): boolean {
		const s = this.sinks.get(name);
		if (s == null) { return false; }
		return s(name);
	}
}

actor Hub {
	core: Core = new Core();
	attach(sink: Sink): int64 { this.core.sink = sink; return 1; }
	attachNamed(name: string, sink: Sink): int64 { this.core.sinks.set(name, sink); return 1; }
	fire(): boolean { return this.core.fire(); }
	fireNamed(name: string): boolean { return this.core.fireNamed(name); }
}

async function main(): Promise<void> {
	const hub = new Hub();
	const gate = new Locked<Gate>({ open: true });
	const sink: Sink = (text: string): boolean => lockedRead(gate, (g: Gate): boolean => g.open);
	hub.attach(sink);
	console.log(`attach ${await hub.fire()}`);

	const counter = new Counter();
	const counted: Sink = (text: string): boolean => {
		counter.add(1);
		return lockedRead(gate, (g: Gate): boolean => g.open);
	};
	hub.attach(counted);
	await hub.fire();
	await hub.fire();
	await hub.fire();
	const last = await hub.fire();
	console.log(`actor ${last} ${await counter.read()}`);

	const first: Sink = (text: string): boolean => { return lockedRead(gate, (g: Gate): boolean => g.open); };
	const second: Sink = (text: string): boolean => { return !lockedRead(gate, (g: Gate): boolean => !g.open); };
	hub.attachNamed("a", first);
	hub.attachNamed("b", second);
	const a = await hub.fireNamed("a");
	const b = await hub.fireNamed("b");
	console.log(`stored ${a && b}`);
}

await main();
