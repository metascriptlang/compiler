// @serial
// @stdout: shown n=3
// @stdout: after show n=4
// @stdout: suspended n=6
// @stdout: caught
// @stdout: top-level n=5
// @stdout: nested n=7
// @stdout: unawaited n=8
// @stdout: stopped call caught noproc
// @stdout: stopped send ignored
// @exit: 0
// note: a void actor method called as the operand of `await` is a CALL: the await waits until the method has run (a suspending one included) and a throw in it reaches the caller's catch; a call to a stopped actor fails with noproc. Not awaited, the same call is a SEND: no reply, ordered, and a stopped actor makes it a silent no-op (ULTRALOCK A5, A6). Old compiler: the C build fails at the first `await c.show()`
import { stop, ExitReason } from "std/actor";

actor Counter {
	n: int32 = 3;
	show(): void {
		console.log(`shown n=${this.n}`);
	}
	bump(): void {
		this.n = this.n + 1;
	}
	lateBump(): void {
		await sleepAsync(10);
		this.n = this.n + 1;
	}
	fail(): void {
		throw new Error("no");
	}
	get(): int32 {
		return this.n;
	}
}

actor Driver {
	run(c: Counter): int32 {
		await c.bump();
		await c.lateBump();
		return await c.get();
	}
}

async function main(): Promise<void> {
	const c = new Counter();
	await c.show();
	await c.bump();
	console.log(`after show n=${await c.get()}`);
	await c.lateBump();
	await c.bump();
	console.log(`suspended n=${await c.get()}`);
	try { await c.fail(); } catch (e) { console.log("caught"); }
}

await main();

const t = new Counter();
await t.bump();
await t.lateBump();
console.log(`top-level n=${await t.get()}`);

const d = new Driver();
const n = new Counter();
console.log(`nested n=${(await d.run(n)) + 2}`);

const u = new Counter();
u.bump();
u.bump();
u.bump();
u.bump();
u.bump();
console.log(`unawaited n=${await u.get()}`);

const s = new Counter();
await s.show();
stop(s.pid, ExitReason.Normal);
try { await s.bump(); } catch (e) { console.log("stopped call caught noproc"); }
s.bump();
console.log("stopped send ignored");
