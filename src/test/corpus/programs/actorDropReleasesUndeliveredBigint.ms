// @skip-js: the program pins the native ledger of an undelivered bigint copy; JS has no copy to release
// @maxrss: 20
// @stdout: undelivered stopped=400 call=400
// @serial
// note: a bigint sent to an actor that never runs it (a SEND after a stop, or a CALL to a stopped actor) is released with its message (ULTRALOCK V1, M7). Each message carries a ~16 KB bigint copy, so a release left out shows as flat-RSS growth.
import { stop, ExitReason } from "std/actor";
import { sleepAsync } from "std/core/promise";

actor Sink {
	total: bigint = 0n;
	absorb(v: bigint): void { this.total = this.total + v; }
	weigh(v: bigint): bigint { return this.total + v; }
}

const big = 3n ** 40000n;

async function main(): Promise<void> {
	let stopped = 0;
	for (let i = 0; i < 400; i += 1) {
		const s = new Sink();
		stop(s.pid, ExitReason.Normal);
		s.absorb(big + BigInt(i));
		stopped += 1;
	}
	let call = 0;
	for (let i = 0; i < 400; i += 1) {
		const s = new Sink();
		stop(s.pid, ExitReason.Normal);
		const k = try await s.weigh(big + BigInt(i)) catch 0n;
		if (k == 0n) call += 1;
	}
	await sleepAsync(20);
	console.log(`undelivered stopped=${stopped} call=${call}`);
}

await main();
