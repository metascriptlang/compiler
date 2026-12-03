// @stdout: first exit reached the hook: exits=1 replaced=true
// @stdout: the unlinked helper stopped without reaching the hook: exits=1
// @stdout: the linked replacement stopped and reached the hook: exits=2
// @exit: 0
// note: onExit is a visit of the actor's own mailbox, so link and unlink called there take effect on the
// next signal: the hook links a replacement and a helper, then unlinks the helper, and only the
// replacement's stop is delivered back to the hook.
import { stop, link, unlink, trapExits, ExitReason } from "std/actor";

actor Worker {
	ping(): int32 { return 1; }
}

actor Keeper {
	exits: int32 = 0;
	current: int64 = 0;
	helper: int64 = 0;
	adopt(): int64 {
		trapExits(this.pid, true);
		const w = new Worker();
		link(this.pid, w.pid);
		return w.pid;
	}
	count(): int32 { return this.exits; }
	replacement(): int64 { return this.current; }
	dropped(): int64 { return this.helper; }
	onExit(pid: int64, reason: ExitReason): void {
		const next = new Worker();
		const extra = new Worker();
		link(this.pid, next.pid);
		link(this.pid, extra.pid);
		unlink(this.pid, extra.pid);
		this.current = next.pid;
		this.helper = extra.pid;
		this.exits = this.exits + 1;
	}
}

const keeper = new Keeper();
const first = await keeper.adopt();
stop(first, ExitReason.Abnormal);
await sleepAsync(30);
console.log(`first exit reached the hook: exits=${await keeper.count()} replaced=${await keeper.replacement() != first}`);
stop(await keeper.dropped(), ExitReason.Abnormal);
await sleepAsync(30);
console.log(`the unlinked helper stopped without reaching the hook: exits=${await keeper.count()}`);
stop(await keeper.replacement(), ExitReason.Abnormal);
await sleepAsync(30);
console.log(`the linked replacement stopped and reached the hook: exits=${await keeper.count()}`);
