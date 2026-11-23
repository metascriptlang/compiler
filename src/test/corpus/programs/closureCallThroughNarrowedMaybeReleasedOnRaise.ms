// @stdout: sync local: caught boom
// @stdout: sync field: caught boom
// @stdout: async local: caught late
// @stdout: actor: caught boom
// @exit: 0
// note: a closure read from a nullable slot and called after a null test is held across the call, and that hold is released when the call raises or its promise rejects, so no closure or Error is left live at program end (Raiser: the callee read through the narrowing was classed as a call that cannot raise, so no try carried the release)
import { stop, ExitReason } from "std/actor";

class Job {
	run: (() => void) | null = null;
	runAsync: (() => Promise<void>) | null = null;
}

function viaLocal(job: Job): string {
	try {
		const sync = job.run;
		if (sync != null) sync();
		return "no throw";
	} catch (e) {
		return `caught ${(e as Error).message}`;
	}
}

function viaField(job: Job): string {
	try {
		if (job.run != null) job.run();
		return "no throw";
	} catch (e) {
		return `caught ${(e as Error).message}`;
	}
}

async function viaAsync(job: Job): Promise<string> {
	try {
		const later = job.runAsync;
		if (later != null) await later();
		return "no reject";
	} catch (e) {
		return `caught ${(e as Error).message}`;
	}
}

actor Runner {
	job: Job = new Job();
	arm(): int32 { this.job.run = (): void => { throw new Error("boom"); }; return 1; }
	go(): string {
		try {
			const sync = this.job.run;
			if (sync != null) sync();
			return "no throw";
		} catch (e) {
			return `caught ${(e as Error).message}`;
		}
	}
}

async function main(): Promise<void> {
	const job = new Job();
	job.run = (): void => { throw new Error("boom"); };
	job.runAsync = async (): Promise<void> => { await sleepAsync(1); throw new Error("late"); };
	console.log(`sync local: ${viaLocal(job)}`);
	console.log(`sync field: ${viaField(job)}`);
	console.log(`async local: ${await viaAsync(job)}`);
	const r = new Runner();
	await r.arm();
	console.log(`actor: ${await r.go()}`);
	stop(r.pid, ExitReason.Normal);
}

await main();
