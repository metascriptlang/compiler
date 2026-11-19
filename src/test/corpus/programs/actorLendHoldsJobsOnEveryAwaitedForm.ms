// @xfail(raiser): the Raiser VM has no actors: stdout empty, exit 1
// @xfail(js): the JS pump has no job hold, so the interval ticks during a lend (inbox 2026-11-19-js-an-actor-lend-does-not-hold-its-timers)
// @xfail(esm): the same JS gap as @xfail(js)
// @stdout: inline 0 into 0 all 0 call 0 held 0
// @stdout: free: isolated true moved true
// @stdout: ticked: true
// @serial
// note: an actor lends a field to a spawn it awaits where it is written (a number result, a
// string result, an all over two), and to another actor's CALL it awaits where it is written or through a held promise. Its own interval is held for each lend and ticks again once the lends are over.
// A spawn that captures no reference and a CALL whose reference is moved hold nothing, so the
// interval ticks during them (ULTRALOCK A4, V6).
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
	inline(): int32 {
		const box = this.box;
		return await spawn((): int32 => { const before = box.n; await sleepAsync(15); return box.n - before; });
	}
	into(): int32 {
		const box = this.box;
		const text = await spawn((): string => { const before = box.n; await sleepAsync(15); return `${box.n - before}`; });
		return text == "0" ? 0 : 1;
	}
	all(): int32 {
		const box = this.box;
		const both = await Promise.all([
			spawn((): int32 => { const before = box.n; await sleepAsync(15); return box.n - before; }),
			spawn((): int32 => { const before = box.n; await sleepAsync(10); return box.n - before; }),
		]);
		return both[0] + both[1];
	}
	call(): int32 {
		const box = this.box;
		return await this.reader.read(box);
	}
	callHeld(): int32 {
		const box = this.box;
		const pending = this.reader.read(box);
		return await pending;
	}
	isolated(): boolean {
		const before = this.ticks;
		await spawn((): int32 => { await sleepAsync(15); return 1; });
		return this.ticks > before;
	}
	moved(): boolean {
		const before = this.ticks;
		const fresh = new Box();
		await this.reader.read(move fresh);
		return this.ticks > before;
	}
	finish(): boolean {
		const before = this.ticks;
		clearInterval(this.id);
		return before > 0;
	}
}

async function main(): Promise<void> {
	const l = new Lender();
	await l.arm();
	await sleepAsync(5);
	console.log(`inline ${await l.inline()} into ${await l.into()} all ${await l.all()} call ${await l.call()} held ${await l.callHeld()}`);
	console.log(`free: isolated ${await l.isolated()} moved ${await l.moved()}`);
	await sleepAsync(5);
	console.log(`ticked: ${await l.finish()}`);
	stop(l.pid, ExitReason.Normal);
}
main();
