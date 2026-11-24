// @xfail(raiser): the checker refuses link/stop in an actor method on the Raiser, because the Raiser msActorLink and msActorStop reach module state (actorCellsTable): inbox 2026-11-23-raiser-stop-inside-an-actor-method-is-refused-for-module-state
// @stdout: exit hook awaited and restarted: restarts=1 replaced=true
// @stdout: a call queued behind the exit saw the restart: true
// @stdout: down hook called a function value: last=killed downs=1
// @stdout: idle hook awaited: ticks=1
// @stdout: idle while messages kept coming: 0
// @stdout: idle after they stopped: 1
// @exit: 0
// note: onExit, onDown and onIdle are visits of the actor's own mailbox, as a method is: they may
// await (the actor stays frozen, a call sent after the exit is answered after the hook ends),
// spawn actors and call a function value. The idle time is counted from the last message the actor
// received, so onIdle stays silent while messages keep arriving. onTerminate stays a destroy-time
// hook (guard actorHookSuspendRejects).
import { stop, link, trapExits, monitor, setIdleTimeout, ExitReason } from "std/actor";

actor Worker {
	ping(): int32 { return 1; }
}

actor Keeper {
	kids: Worker[] = [];
	restarts: int32 = 0;
	adopt(): int64 {
		const w = new Worker();
		this.kids.push(w);
		link(this.pid, w.pid);
		trapExits(this.pid, true);
		return w.pid;
	}
	current(): int64 { return this.kids[this.kids.length - 1].pid; }
	count(): int32 { return this.restarts; }
	onExit(pid: int64, reason: ExitReason): void {
		await sleepAsync(20);
		const w = new Worker();
		this.kids.push(w);
		link(this.pid, w.pid);
		this.restarts = this.restarts + 1;
	}
}

actor Watcher {
	last: string = "";
	downs: int32 = 0;
	ping(): int32 { return 1; }
	report(): string { return `last=${this.last} downs=${this.downs}`; }
	onDown(ref: number, pid: int64, reason: ExitReason): void {
		const label = (r: ExitReason): string => r == ExitReason.Killed ? "killed" : "other";
		this.last = label(reason);
		this.downs = this.downs + 1;
	}
}

actor Ticker {
	ticks: int32 = 0;
	arm(): void { setIdleTimeout(this.pid, 10); }
	count(): int32 { return this.ticks; }
	onIdle(): void {
		setIdleTimeout(this.pid, 0);
		await sleepAsync(1);
		this.ticks = this.ticks + 1;
	}
}

actor Busy {
	beats: int32 = 0;
	idles: int32 = 0;
	arm(): void { setIdleTimeout(this.pid, 100); }
	beat(): void { this.beats = this.beats + 1; }
	count(): int32 { return this.idles; }
	onIdle(): void {
		setIdleTimeout(this.pid, 0);
		this.idles = this.idles + 1;
	}
}

const keeper = new Keeper();
const first = await keeper.adopt();
stop(first, ExitReason.Abnormal);
const seen = await keeper.count();
console.log(`exit hook awaited and restarted: restarts=${seen} replaced=${await keeper.current() != first}`);
console.log(`a call queued behind the exit saw the restart: ${seen == 1}`);

const watcher = new Watcher();
const target = new Worker();
monitor(watcher.pid, target.pid);
stop(target.pid, ExitReason.Killed);
await sleepAsync(30);
console.log(`down hook called a function value: ${await watcher.report()}`);

const ticker = new Ticker();
await ticker.arm();
await sleepAsync(100);
console.log(`idle hook awaited: ticks=${await ticker.count()}`);

const busy = new Busy();
await busy.arm();
for (let i = 0; i < 15; i = i + 1) {
	await busy.beat();
	await sleepAsync(10);
}
console.log(`idle while messages kept coming: ${await busy.count()}`);
await sleepAsync(300);
console.log(`idle after they stopped: ${await busy.count()}`);
