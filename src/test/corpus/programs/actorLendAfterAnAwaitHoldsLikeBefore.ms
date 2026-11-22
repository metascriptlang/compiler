// @xfail(raiser): the Raiser VM has no actors: stdout empty, exit 1
// @stdout: callBefore 0 callAfter 0 spawnAfter 0 twice 0 timer 0
// @stdout: ticked: true
// @serial
// note: an actor lends a field to another actor's CALL or to a spawn it awaits, before its first
// await and after one (two awaits, a try block) and beside a re-arming one-shot timer.
// Its own timers are held for each lend, so the borrower sees no change, and tick again once
// the lends are over (ULTRALOCK A4, V6).
import { stop, ExitReason } from "std/actor";

class Box { n: int32 = 0; }

actor Reader {
	read(b: Box): int32 { const before = b.n; await sleepAsync(15); return b.n - before; }
}

actor Lender {
	box: Box = new Box();
	reader: Reader = new Reader();
	ticks: int32 = 0;
	id: number = 0;
	arm(): int32 {
		this.id = setInterval(() => { this.box.n = this.box.n + 1; this.ticks = this.ticks + 1; }, 1);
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
	finish(): int32 { clearInterval(this.id); return this.ticks; }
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
	const ticks = await l.finish();
	console.log(`callBefore ${b} callAfter ${a} spawnAfter ${s} twice ${t} timer ${ch}`);
	console.log(`ticked: ${ticks > 0}`);
	stop(l.pid, ExitReason.Normal);
	stop(c.pid, ExitReason.Normal);
}
main();
