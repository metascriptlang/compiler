// @stdout: downs normal,shutdown,killed,abnormal,
// @stdout: linked terminated abnormal
// @stdout: trapper saw [abnormal][normal] survived=true
// @stdout: normal stop keeps linked call resolved
// @stdout: second monitor only: 1 true
// @stdout: stopped target call noproc
// @exit: 0
// note: a monitor gets onDown with the reason the actor was stopped with, a stop cascades that
// reason to a linked actor that does not trap unless the reason is Normal, a trapping actor stays alive
// and gets onExit with it for every reason, and a monitor taken back before the stop gets no onDown.
import { stop, link, trapExits, monitor, demonitor, ExitReason } from "std/actor";

function reasonName(r: ExitReason): string {
	if (r == ExitReason.Normal) return "normal";
	if (r == ExitReason.Shutdown) return "shutdown";
	if (r == ExitReason.Killed) return "killed";
	return "abnormal";
}

actor Node {
	label: string;
	constructor(label: string) { this.label = label; }
	ping(): int32 { return 1; }
	onTerminate(reason: ExitReason): void { console.log(`${this.label} terminated ${reasonName(reason)}`); }
}

actor Silent {
	ping(): int32 { return 1; }
}

actor Trapper {
	exits: string = "";
	ping(): int32 { return 1; }
	seen(): string { return this.exits; }
	onExit(pid: int64, reason: ExitReason): void { this.exits = this.exits + `[${reasonName(reason)}]`; }
}

actor Watcher {
	reasons: string = "";
	refs: number[] = [];
	ping(): int32 { return 1; }
	log(): string { return this.reasons; }
	downs(): int32 { return this.refs.length; }
	lastRef(): number { return this.refs[this.refs.length - 1]; }
	onDown(ref: number, pid: int64, reason: ExitReason): void {
		this.reasons = this.reasons + `${reasonName(reason)},`;
		this.refs.push(ref);
	}
}

const watcher = new Watcher();
const reasons = [ExitReason.Normal, ExitReason.Shutdown, ExitReason.Killed, ExitReason.Abnormal];
for (const reason of reasons) {
	const target = new Silent();
	monitor(watcher.pid, target.pid);
	stop(target.pid, reason);
	await sleepAsync(30);
}
console.log(`downs ${await watcher.log()}`);

const parent = new Silent();
const linked = new Node("linked");
const trapper = new Trapper();
link(parent.pid, linked.pid);
link(parent.pid, trapper.pid);
trapExits(trapper.pid, true);
stop(parent.pid, ExitReason.Abnormal);
await sleepAsync(30);
const normalParent = new Silent();
link(normalParent.pid, trapper.pid);
stop(normalParent.pid, ExitReason.Normal);
await sleepAsync(30);
let survived = "false";
try { survived = `${await trapper.ping() == 1}`; } catch (e) { survived = "false"; }
console.log(`trapper saw ${await trapper.seen()} survived=${survived}`);

const mate = new Silent();
const bystander = new Node("bystander");
link(mate.pid, bystander.pid);
stop(mate.pid, ExitReason.Normal);
await sleepAsync(30);
let kept = "noproc";
try { await bystander.ping(); kept = "resolved"; } catch (e) { kept = "noproc"; }
console.log(`normal stop keeps linked call ${kept}`);
stop(bystander.pid, ExitReason.Killed);

const quiet = new Watcher();
const target = new Silent();
const first = monitor(quiet.pid, target.pid);
const second = monitor(quiet.pid, target.pid);
demonitor(target.pid, first);
stop(target.pid, ExitReason.Normal);
await sleepAsync(30);
console.log(`second monitor only: ${await quiet.downs()} ${await quiet.lastRef() == (second as number)}`);

let call = "resolved";
try { await target.ping(); } catch (e) { call = "noproc"; }
console.log(`stopped target call ${call}`);
