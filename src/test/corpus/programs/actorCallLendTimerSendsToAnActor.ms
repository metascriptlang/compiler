// @stdout: opened value=7
// @serial
// note: an actor method arms a timer that only sends to another actor (it captures the gate, not the lent box) and then lends the box through an awaited CALL. A message send crosses a copy, a move or a checked lend, never an alias of the sender's partition (ULTRALOCK V1, V6), so the timer is no write to the lent box and the reader, polling the gate, sees it open.

import { stop, ExitReason } from "std/actor";
interface Box { n: int32; }
actor Gate {
	open: boolean = false;
	openIt(): void { this.open = true; }
	isOpen(): boolean { return this.open; }
}
actor Reader {
	read(b: Box, gate: Gate): int32 {
		let polls = 0;
		while (!(await gate.isOpen())) {
			polls = polls + 1;
			if (polls > 400) return -1;
			await sleepAsync(1);
		}
		return b.n;
	}
}
actor Lender {
	reader: Reader = new Reader();
	gate: Gate = new Gate();
	box: Box = { n: 7 };
	run(): int32 {
		const g = this.gate;
		setTimeout(() => { g.openIt(); }, 5);
		return await this.reader.read(this.box, this.gate);
	}
}
const l = new Lender();
const r = await l.run();
console.log(r == -1 ? "gaveUp" : `opened value=${r}`);
stop(l.pid, ExitReason.Normal);
