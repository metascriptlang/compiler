// @xfail(raiser): the Raiser VM has no actors: stdout empty, exit 1
// @stdout: callBefore 0 callAfter 0 spawnAfter 0 twice 0 timer 0
// @stdout: then 0 all 0 0
// @stdout: late timer held 0 stopped true
// @stdout: main timer survived true
// @stdout: helper lend 0 timer stopped true
// @stdout: spawn timer survived true
// @stdout: struct lend 0 array lend 0 value timers stopped true
// @serial
// note: an actor's code that runs after an await runs under the actor's right (ULTRALOCK A4).
// It lends a field to another actor's CALL or to a spawn it awaits, before its first await and
// after one (two awaits and a try block; a `.then` handler; a Promise.all over spawns), and a
// re-arming one-shot timer beside it. Its own timers are held for each lend, so the borrower
// sees no change. A timer armed after an await belongs to the actor: it is held by a lend of
// another call and stopped with the actor. A plain async function an actor method calls keeps the
// actor's right after its own awaits, as does an await of a struct or an array, and a spawn thunk runs without it. The right ends with each resumed step: a timer main
// arms while the actor is suspended is not the actor's and survives its stop (V6).
import { stop, ExitReason } from "std/actor";

class Box { n: int32 = 0; }
struct Pair { n: int32; tag: string; }

async function makePair(n: int32): Promise<Pair> { await sleepAsync(1); return { n: n, tag: "p" + n.toString() }; }
async function makeList(n: int32): Promise<int32[]> { await sleepAsync(1); return [n, n + 1]; }

actor Reader {
	read(b: Box): int32 { const before = b.n; await sleepAsync(15); return b.n - before; }
}

actor Lender {
	box: Box = new Box();
	reader: Reader = new Reader();
	id: number = 0;
	arm(): int32 {
		this.id = setInterval(() => { this.box.n = this.box.n + 1; }, 1);
		return 1;
	}
	callBefore(): int32 { const box = this.box; return await this.reader.read(box); }
	callAfter(): int32 { await sleepAsync(1); const box = this.box; return await this.reader.read(box); }
	spawnAfter(): int32 {
		await sleepAsync(1);
		const box = this.box;
		return await spawn((): int32 => { const before = box.n; await sleepAsync(15); return box.n - before; });
	}
	twice(): int32 {
		await sleepAsync(1);
		await sleepAsync(1);
		try {
			const box = this.box;
			return await this.reader.read(box);
		} catch (e) {
			return -1;
		}
	}
	afterThen(): int32 {
		await sleepAsync(1);
		return await Promise.resolve(0).then(async (z: int32): Promise<int32> => {
			const box = this.box;
			return await this.reader.read(box) + z;
		});
	}
	afterAll(): int32 {
		await sleepAsync(1);
		const box = this.box;
		const both = await Promise.all([
			spawn((): int32 => { const before = box.n; await sleepAsync(15); return box.n - before; }),
			spawn((): int32 => { const before = box.n; await sleepAsync(10); return box.n - before; }),
		]);
		return both[0] * 100 + both[1];
	}
	finish(): int32 { clearInterval(this.id); return 1; }
}

actor Chain {
	box: Box = new Box();
	reader: Reader = new Reader();
	rearm: number = 0;
	arm(): int32 {
		const step = (): void => { this.box.n = this.box.n + 1; this.rearm = setTimeout(step, 1); };
		this.rearm = setTimeout(step, 1);
		return 1;
	}
	timer(): int32 { await sleepAsync(1); const box = this.box; return await this.reader.read(box); }
	finish(): int32 { clearTimeout(this.rearm); return 1; }
}

actor Counter {
	n: int32 = 0;
	bump(): int32 { this.n = this.n + 1; return this.n; }
	read(): int32 { return this.n; }
}

actor Late {
	box: Box = new Box();
	reader: Reader = new Reader();
	armAfterAwait(c: Counter): int32 {
		await sleepAsync(1);
		setInterval(() => { this.box.n = this.box.n + 1; c.bump(); }, 1);
		return 1;
	}
	lendOut(): int32 { const box = this.box; return await this.reader.read(box); }
	hop(): int32 { await sleepAsync(5); await sleepAsync(5); return 1; }
}

async function armLate(c: Counter): Promise<void> {
	await sleepAsync(1);
	setInterval(() => { c.bump(); }, 1);
}

async function readVia(r: Reader, box: Box): Promise<int32> {
	await sleepAsync(1);
	return await r.read(box);
}

actor Helped {
	box: Box = new Box();
	reader: Reader = new Reader();
	id: number = 0;
	arm(): int32 {
		this.id = setInterval(() => { this.box.n = this.box.n + 1; }, 1);
		return 1;
	}
	armViaHelper(c: Counter): int32 { await armLate(c); return 1; }
	lendViaHelper(): int32 { const box = this.box; return await readVia(this.reader, box); }
}

actor Spawner {
	armInThunk(c: Counter): int32 {
		return await spawn((): int32 => {
			await sleepAsync(1);
			setTimeout(() => { c.bump(); }, 30);
			return 1;
		});
	}
}

actor Valued {
	box: Box = new Box();
	reader: Reader = new Reader();
	id: number = 0;
	arm(): int32 {
		this.id = setInterval(() => { this.box.n = this.box.n + 1; }, 1);
		return 1;
	}
	structLend(): int32 {
		const p = await makePair(3);
		const box = this.box;
		return await this.reader.read(box) + p.n - 3;
	}
	arrayLend(): int32 {
		const xs = await makeList(4);
		const box = this.box;
		return await this.reader.read(box) + xs[0] - 4;
	}
	structTimer(c: Counter): int32 {
		const p = await makePair(5);
		setInterval(() => { c.bump(); }, 1);
		return p.n;
	}
	arrayTimer(c: Counter): int32 {
		const xs = await makeList(6);
		setInterval(() => { c.bump(); }, 1);
		return xs[0];
	}
}

let mainTicks = 0;

async function main(): Promise<void> {
	const l = new Lender();
	await l.arm();
	await sleepAsync(5);
	const b = await l.callBefore();
	const a = await l.callAfter();
	const s = await l.spawnAfter();
	const t = await l.twice();
	const c = new Chain();
	await c.arm();
	await sleepAsync(5);
	const ch = await c.timer();
	await c.finish();
	console.log(`callBefore ${b} callAfter ${a} spawnAfter ${s} twice ${t} timer ${ch}`);
	const th = await l.afterThen();
	const al = await l.afterAll();
	console.log(`then ${th} all ${Math.floor(al / 100)} ${al % 100}`);
	await l.finish();

	const counter = new Counter();
	const late = new Late();
	await late.armAfterAwait(counter);
	await sleepAsync(5);
	const held = await late.lendOut();
	stop(late.pid, ExitReason.Normal);
	const r1 = await counter.read();
	await sleepAsync(10);
	const r2 = await counter.read();
	console.log(`late timer held ${held} stopped ${r1 == r2}`);

	const hopper = new Late();
	const hopping = hopper.hop();
	await sleepAsync(7);
	const mainTimer = setInterval(() => { mainTicks = mainTicks + 1; }, 1);
	await hopping;
	stop(hopper.pid, ExitReason.Normal);
	const seen = mainTicks;
	await sleepAsync(10);
	console.log(`main timer survived ${mainTicks > seen}`);
	clearInterval(mainTimer);

	const helperCounter = new Counter();
	const helped = new Helped();
	await helped.arm();
	await helped.armViaHelper(helperCounter);
	await sleepAsync(5);
	const helperLend = await helped.lendViaHelper();
	stop(helped.pid, ExitReason.Normal);
	const h1 = await helperCounter.read();
	await sleepAsync(10);
	const h2 = await helperCounter.read();
	console.log(`helper lend ${helperLend} timer stopped ${h1 == h2}`);

	const valueCounter = new Counter();
	const valued = new Valued();
	await valued.arm();
	await sleepAsync(5);
	const structLend = await valued.structLend();
	const arrayLend = await valued.arrayLend();
	await valued.structTimer(valueCounter);
	await valued.arrayTimer(valueCounter);
	stop(valued.pid, ExitReason.Normal);
	const v1 = await valueCounter.read();
	await sleepAsync(10);
	const v2 = await valueCounter.read();
	console.log(`struct lend ${structLend} array lend ${arrayLend} value timers stopped ${v1 == v2}`);

	const spawnCounter = new Counter();
	const spawner = new Spawner();
	await spawner.armInThunk(spawnCounter);
	stop(spawner.pid, ExitReason.Normal);
	const s1 = await spawnCounter.read();
	await sleepAsync(60);
	const s2 = await spawnCounter.read();
	console.log(`spawn timer survived ${s2 > s1}`);
	stop(l.pid, ExitReason.Normal);
	stop(c.pid, ExitReason.Normal);
}
main();
