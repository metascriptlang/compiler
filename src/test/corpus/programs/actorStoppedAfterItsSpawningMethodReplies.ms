// @stdout: one 5
// @stdout: two 15
// @stdout: eight 120
// note: an actor method that spawns a task and awaits it, answered and then stopped by the caller, is
// reaped without a read of freed memory. Before, `stop` right after `await a.par()` freed the actor
// inside the reap and `msSchedRunPop` read it: "heap-use-after-free ... in msSchedRunPop actor.h:433",
// exit 134 under ASan, silent on the plain build. The variants spawn two tasks in one method and stop
// eight such actors in a row.
import { stop, ExitReason } from "std/actor";

actor One {
	n: int32 = 1;
	par(): int32 {
		const h = spawn(() => 5);
		return await h;
	}
}

actor Two {
	n: int32 = 1;
	par(): int32 {
		const a = spawn(() => 5);
		const b = spawn(() => 10);
		return (await a) + (await b);
	}
}

async function main(): Promise<void> {
	const one = new One();
	console.log(`one ${await one.par()}`);
	stop(one.pid, ExitReason.Normal);
	const two = new Two();
	console.log(`two ${await two.par()}`);
	stop(two.pid, ExitReason.Normal);
	let total = 0;
	for (let i = 0; i < 8; i += 1) {
		const t = new Two();
		total += await t.par();
		stop(t.pid, ExitReason.Normal);
	}
	console.log(`eight ${total}`);
}

await main();
