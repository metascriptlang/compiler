// @stdout: parent terminated normal=true
// @stdout: after a normal stop the linked child call resolved
// @stdout: unlinked child call resolved
// @stdout: trapper got exit from parent: true
// @stdout: trapper call resolved
// @stdout: watcher downs=1 ref=true pid=true killed=false
// @stdout: demonitored watcher downs=0
// @stdout: killed boss linked minion call noproc
// @stdout: trapper got exit from boss: true
// @stdout: watcher downs=2 ref=true pid=true killed=true
// @stdout: main end
// @exit: 0
// note: a stop with a reason other than Normal cascades to linked actors with the same reason (a Normal stop
// leaves a linked actor that does not trap exits running, as Erlang does), a linked actor that traps exits
// gets onExit for every reason instead and stays alive, unlink and demonitor take a link or monitor back, each
// remaining monitor gets onDown with its ref, and ExitReason.Killed skips onTerminate on the
// stopped actor and on the linked actors it takes down. JS gives the C result, also when the
// first stop comes before any message was sent.
import { stop, link, unlink, trapExits, monitor, demonitor, ExitReason } from "std/actor";

actor Node {
	name: string;
	constructor(name: string) { this.name = name; }
	ping(): int32 { return 1; }
	onTerminate(reason: ExitReason): void { console.log(`${this.name} terminated normal=${reason == ExitReason.Normal}`); }
}

actor Trapper {
	exits: string = "";
	ping(): int32 { return 1; }
	seen(): string { return this.exits; }
	onExit(pid: int64, reason: ExitReason): void { this.exits = this.exits + `[${pid} killed=${reason == ExitReason.Killed}]`; }
}

actor Watcher {
	downs: int32 = 0;
	lastRef: number = 0;
	lastPid: int64 = 0;
	killed: boolean = false;
	ping(): int32 { return 1; }
	count(): int32 { return this.downs; }
	report(ref: int64, pid: int64): string {
		return `downs=${this.downs} ref=${this.lastRef == (ref as number)} pid=${this.lastPid == pid} killed=${this.killed}`;
	}
	onDown(ref: number, pid: int64, reason: ExitReason): void {
		this.downs = this.downs + 1;
		this.lastRef = ref;
		this.lastPid = pid;
		this.killed = reason == ExitReason.Killed;
	}
}

async function callResult(n: Node): Promise<string> {
	try { await n.ping(); return "resolved"; } catch (e) { return "noproc"; }
}

const parent = new Node("parent");
const child = new Node("linked child");
const loose = new Node("unlinked child");
const trapper = new Trapper();
const watcher = new Watcher();
const quiet = new Watcher();
link(parent.pid, child.pid);
link(parent.pid, loose.pid);
unlink(loose.pid, parent.pid);
link(parent.pid, trapper.pid);
trapExits(trapper.pid, true);
const parentRef = monitor(watcher.pid, parent.pid);
demonitor(parent.pid, monitor(quiet.pid, parent.pid));
stop(parent.pid, ExitReason.Normal);
await sleepAsync(50);

console.log(`after a normal stop the linked child call ${await callResult(child)}`);
stop(child.pid, ExitReason.Killed);
console.log(`unlinked child call ${await callResult(loose)}`);
console.log(`trapper got exit from parent: ${await trapper.seen() == `[${parent.pid} killed=false]`}`);
let trapperCall = "resolved";
try { await trapper.ping(); } catch (e) { trapperCall = "noproc"; }
console.log(`trapper call ${trapperCall}`);
console.log(`watcher ${await watcher.report(parentRef, parent.pid)}`);
console.log(`demonitored watcher downs=${await quiet.count()}`);

const boss = new Node("boss");
const minion = new Node("minion");
link(boss.pid, minion.pid);
link(boss.pid, trapper.pid);
const bossRef = monitor(watcher.pid, boss.pid);
stop(boss.pid, ExitReason.Killed);
await sleepAsync(50);

console.log(`killed boss linked minion call ${await callResult(minion)}`);
console.log(`trapper got exit from boss: ${await trapper.seen() == `[${parent.pid} killed=false][${boss.pid} killed=true]`}`);
console.log(`watcher ${await watcher.report(bossRef, boss.pid)}`);
stop(loose.pid, ExitReason.Killed);
console.log("main end");
