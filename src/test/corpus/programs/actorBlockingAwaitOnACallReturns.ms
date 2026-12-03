// @skip-js: a sync function awaits here, which the JS backend refuses (no blocking wait on JS); the program pins the native sync-context await inside an actor
// @stdout: main 1
// @stdout: chained 6
// @stdout: all 3
// @stdout: frozen run-start;run-end;mark;
// @stdout: stolen 2 total 13
// @serial
// @skip-raiser: msActorStolenVisits is the C runtime's steal count
// note: a sync-context await inside an actor method, on an async function or a Promise.all whose inputs CALL
// another actor, returns. The continuations of that wait are the waiting actor's own jobs (ULTRALOCK A4), so the
// visit that blocks runs them; a message sent to the waiting actor still runs after the method (A2). The last two
// handlers wait for a steal first, so one of them blocks on a pool worker and the other on the loop thread (A9).

@include("runtime/actor/actor.h");
extern function msActorStolenVisits(): int64;

actor Owner {
	count: int32 = 0;
	add(n: int32): int32 {
		this.count += n;
		return n;
	}
	total(): int32 { return this.count; }
}

async function viaAsync(owner: Readonly<Owner>, n: int32): Promise<int32> {
	return await owner.add(n);
}

function chained(owner: Readonly<Owner>, n: int32): int32 {
	return await viaAsync(owner, n);
}

function both(owner: Readonly<Owner>): int32 {
	const [a, b] = await Promise.all([owner.add(1), owner.add(2)]);
	return a + b;
}

actor Handler {
	owner: Owner;
	log: string = "";
	constructor(owner: Owner) { this.owner = owner; }
	run(n: int32): int32 {
		this.log += "run-start;";
		const got = chained(this.owner, n);
		this.log += "run-end;";
		return got;
	}
	all(): int32 { return both(this.owner); }
	afterSteal(target: int64, n: int32): int32 {
		const start = performance.now();
		while (msActorStolenVisits() < target && performance.now() - start < 5000) {}
		return msActorStolenVisits() >= target ? chained(this.owner, n) : 0;
	}
	mark(): void { this.log += "mark;"; }
	trace(): string { return this.log; }
}

async function main(): Promise<void> {
	const owner = new Owner();
	console.log("main", chained(owner, 1));
	const handler = new Handler(owner);
	console.log("chained", await handler.run(6));
	console.log("all", await handler.all());

	const frozen = new Handler(owner);
	const running = frozen.run(1);
	frozen.mark();
	await running;
	console.log("frozen", await frozen.trace());

	const a = new Handler(owner);
	const b = new Handler(owner);
	const target = msActorStolenVisits() + 1;
	const got = await Promise.all([a.afterSteal(target, 1), b.afterSteal(target, 1)]);
	console.log("stolen", got[0] + got[1], "total", await owner.total());
}
await main();
