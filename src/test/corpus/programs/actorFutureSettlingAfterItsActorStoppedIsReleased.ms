// @stdout: bumps 1
// @serial
// note: a future an actor's visit makes settles as that actor's job (ULTRALOCK M1). When the actor
// stops before another thread settles it (the reply to a CALL it sent and dropped, an isolated
// spawn it started), the actor's shell hands the future and the spawn's env to its own loop, so
// the SAN ledger counts every msFuture and env destroyed.
import { stop, ExitReason } from "std/actor";

actor Slow {
	n: int32 = 0;
	bump(): int32 { await sleepAsync(5); this.n = this.n + 1; return this.n; }
	read(): int32 { return this.n; }
}

actor Sender {
	task: Promise<int32> | null = null;
	send(slow: Slow, k: int32): int32 {
		slow.bump();
		this.task = spawn((): int32 => { await sleepAsync(5); return k; });
		return 1;
	}
}

const slow = new Slow();
const sender = new Sender();
await sender.send(slow, 7);
stop(sender.pid, ExitReason.Normal);
console.log(`bumps ${await slow.read()}`);
stop(slow.pid, ExitReason.Normal);
