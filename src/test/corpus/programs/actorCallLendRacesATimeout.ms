// @xfail(raiser): the Raiser VM has no lend window, so its reader sees the timer's writes (readerDelta=23)
// @stdout: raced=-1
// @stdout: readerDelta=0
// @serial
// note: an actor method races a lending actor CALL against a timeout. Promise.race keeps its TS result (the timeout wins, -1); the scope still joins the lending call before it leaves (ULTRALOCK T2), so the reader sees the lent box unchanged although a timer on the lender writes it, and the lender answers its next message. A second message after the race would stall if the lend were never released. Run under MSCORPUS_SAN=1 and MSCORPUS_TSAN=1.

import { stop, ExitReason } from "std/actor";
interface Box { n: int32; }
actor Reader {
	last: int32 = -100;
	read(b: Box): int32 {
		const before = b.n;
		await sleepAsync(25);
		this.last = b.n - before;
		return this.last;
	}
	lastDelta(): int32 { return this.last; }
}
async function after(ms: int32): Promise<int32> {
	await sleepAsync(ms);
	return -1;
}
actor Lender {
	reader: Reader = new Reader();
	box: Box = { n: 0 };
	id: number = 0;
	arm(): int32 {
		this.id = setInterval(() => { this.box.n = this.box.n + 1; }, 1);
		return 1;
	}
	run(): int32 {
		return await Promise.race([this.reader.read(this.box), after(5)]);
	}
	readerDelta(): int32 { return await this.reader.lastDelta(); }
	finish(): int32 { clearInterval(this.id); return 1; }
}
const l = new Lender();
await l.arm();
console.log(`raced=${await l.run()}`);
await sleepAsync(60);
console.log(`readerDelta=${await l.readerDelta()}`);
await l.finish();
stop(l.pid, ExitReason.Normal);
