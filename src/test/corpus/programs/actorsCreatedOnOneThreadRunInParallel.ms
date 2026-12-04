// @stdout: two actors: stolen
// @stdout: two actors made inside a third: stolen
// @stdout: four actors: all ran at once
// @stdout: one actor twice: at most 1 at a time
// @exit: 0
// @serial
// @skip-js: the JS backend runs actors on one thread
// @skip-raiser: design limit: pins the C runtime work stealing; the Raiser runs tasks on one OS thread, as JS does, until a parallel VM is reopened after typed-memory step 9
// note: an actor queued behind another on its owner's run queue wakes an idle worker that steals it, and a thief that leaves work behind wakes the next (old: actors created on one thread ran one after the other and nothing was stolen). Each spinner waits until the steal count reaches its target, at most 5 s, so the output does not depend on how loaded the host is; one actor still runs one message at a time (A2)

@include("runtime/actor/actor.h");
extern function msActorStolenVisits(): int64;
import { lockedRead, lockedUpdate } from "std/core/promise";

struct Visits { inside: int32; most: int32; }

const visits: Locked<Visits> = new Locked({ inside: 0, most: 0 });

actor Spinner {
	spin(target: int64): int32 {
		const start = performance.now();
		while (msActorStolenVisits() < target && performance.now() - start < 5000) {}
		return msActorStolenVisits() >= target ? 1 : 0;
	}
}

actor Spawner {
	pair(): int32 {
		const a = new Spinner();
		const b = new Spinner();
		const target = msActorStolenVisits() + 1;
		const seen = await Promise.all([a.spin(target), b.spin(target)]);
		return seen[0] + seen[1];
	}
}

actor Once {
	hold(): int32 {
		lockedUpdate(visits, (v: Visits): Visits => { return { inside: v.inside + 1, most: v.inside + 1 > v.most ? v.inside + 1 : v.most }; });
		const start = performance.now();
		while (performance.now() - start < 100) {}
		lockedUpdate(visits, (v: Visits): Visits => { return { inside: v.inside - 1, most: v.most }; });
		return 0;
	}
}

const a = new Spinner();
const b = new Spinner();
const two = await Promise.all([a.spin(1), b.spin(1)]);
console.log(`two actors: ${two[0] + two[1] == 2 ? "stolen" : "not stolen"}`);

const outer = new Spawner();
console.log(`two actors made inside a third: ${(await outer.pair()) == 2 ? "stolen" : "not stolen"}`);

const four = [new Spinner(), new Spinner(), new Spinner(), new Spinner()];
const target = msActorStolenVisits() + 3;
const all = await Promise.all([four[0].spin(target), four[1].spin(target), four[2].spin(target), four[3].spin(target)]);
console.log(`four actors: ${all[0] + all[1] + all[2] + all[3] == 4 ? "all ran at once" : "some waited"}`);

const once = new Once();
const idle = [new Spinner(), new Spinner()];
const base = msActorStolenVisits() + 1;
await Promise.all([once.hold(), once.hold(), idle[0].spin(base), idle[1].spin(base)]);
const most = lockedRead(visits, (v: Visits): int32 => { return v.most; });
console.log(`one actor twice: ${most == 1 ? "at most 1 at a time" : "overlapped " + most}`);
