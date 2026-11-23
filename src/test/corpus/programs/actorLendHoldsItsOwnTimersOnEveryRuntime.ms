// @stdout: call lend 0
// @stdout: spawn lend 0
// @stdout: timers stopped true
// @serial
// note: an actor that lends a field to another actor's CALL or to a spawn it awaits holds its own
// interval for the lend, and a stop clears its timers (ULTRALOCK A4, V6).
import { stop, ExitReason } from "std/actor";

class Box { n: int32 = 0; }

actor Reader {
	read(b: Box): int32 { const before = b.n; await sleepAsync(15); return b.n - before; }
}

actor Counter {
	n: int32 = 0;
	bump(): int32 { this.n = this.n + 1; return this.n; }
	read(): int32 { return this.n; }
}

actor Lender {
	box: Box = new Box();
	reader: Reader = new Reader();
	arm(c: Counter): int32 {
		setInterval(() => { this.box.n = this.box.n + 1; c.bump(); }, 1);
		return 1;
	}
	viaCall(): int32 { const box = this.box; return await this.reader.read(box); }
	viaSpawn(): int32 {
		const box = this.box;
		return await spawn((): int32 => { const before = box.n; await sleepAsync(15); return box.n - before; });
	}
}

async function main(): Promise<void> {
	const counter = new Counter();
	const l = new Lender();
	await l.arm(counter);
	await sleepAsync(5);
	console.log(`call lend ${await l.viaCall()}`);
	console.log(`spawn lend ${await l.viaSpawn()}`);
	stop(l.pid, ExitReason.Normal);
	const first = await counter.read();
	await sleepAsync(10);
	console.log(`timers stopped ${first == await counter.read()}`);
}
main();
