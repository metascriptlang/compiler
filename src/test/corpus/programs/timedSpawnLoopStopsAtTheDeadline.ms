// @stdout: free pool number: timed out
// @stdout: free pool int32 while: timed out
// @stdout: free pool group void: timed out
// @stdout: free pool async single: timed out
// @stdout: free pool async group: timed out
// @stdout: waiter runs it number: timed out
// @stdout: waiter runs it in try with finally, finally ran: timed out
// @stdout: waiter runs it class: timed out
// @stdout: waiter runs it slow body: timed out
// @stdout: waiter runs it slow body after a tight loop: timed out
// @stdout: waiter runs it fast child: returned 1500
// @stdout: workers held: true
// @stdout: loops that missed the deadline: 0
// @exit: 0
// @serial
// @skip-js: the JS spawn runs its thunk in one microtask and takes no deadline
// @skip-raiser: a spawn with a deadline has no Raiser host bridge: "no host bridge for 'msSpawn'"
// note: a loop in a timed spawn stops at its next backedge once the deadline passes and the await throws, whatever the thunk returns and wherever the loop sits, whether a worker or the waiter itself runs the child (old compiler: a thunk returning a value did not build, "non-void function should return a value"; a loop inside try, catch or switch got no check; a child its waiter ran never stopped)
import { availableParallelism } from "std/os";
import { lockedUpdate, lockedRead } from "std/core/promise";

class Box { v: number = 0; next: Box | null = null; }
struct Pair { a: number; b: string; }

const long = 2000000000;
let pool = "free pool";
let missed = 0;

function report(shape: string, t0: number, e: Error): void {
	const stopped = e.message == "await timeout" && Date.now() - t0 < 2000;
	if (!stopped) missed++;
	console.log(`${pool} ${shape}: ${stopped ? "timed out" : `${e.message} after ${Date.now() - t0} ms`}`);
}

function returned(shape: string, v: string): void {
	if (shape != "fast child") missed++;
	console.log(`${pool} ${shape}: returned ${v}`);
}

function number(): void {
	const t0 = Date.now();
	try {
		const v = await spawn(() => { let acc = 0; for (let i = 0; i < long; i = i + 1) { acc = (acc + (i % 7)) % 1000003; } return acc; }, { timeout: 50 });
		returned("number", `${v}`);
	} catch (e) { report("number", t0, e); }
}

function int32While(): void {
	const t0 = Date.now();
	try {
		const v = await spawn((): int32 => { let s: int32 = 0; let i: int32 = 0; while (i < long) { s = (s + (i & 3)) % 1000003; i++; } return s; }, { timeout: 50 });
		returned("int32 while", `${v}`);
	} catch (e) { report("int32 while", t0, e); }
}

function nested(): void {
	const t0 = Date.now();
	try {
		const v = await spawn((): int32 => { let s: int32 = 0; for (let i: int32 = 0; i < 100; i++) { for (let j: int32 = 0; j < long; j++) { s = (s + (j & 3)) % 1000003; } } return s; }, { timeout: 50 });
		returned("nested", `${v}`);
	} catch (e) { report("nested", t0, e); }
}

function afterTry(): void {
	const t0 = Date.now();
	try {
		const v = await spawn((): int32 => { let s: int32 = 0; try { s = 1; } catch (e) { s = 2; } for (let i: int32 = 0; i < long; i++) { s = (s + (i & 3)) % 1000003; } return s; }, { timeout: 50 });
		returned("after try", `${v}`);
	} catch (e) { report("after try", t0, e); }
}

function inTryFinally(): void {
	const t0 = Date.now();
	const ran = new Locked<boolean>(false);
	try {
		const v = await spawn((): int32 => { let s: int32 = 0; try { for (let i: int32 = 0; i < long; i++) { s = (s + (i & 3)) % 1000003; } } finally { lockedUpdate(ran, (b: boolean): boolean => true); } return s; }, { timeout: 50 });
		returned("in try with finally", `${v}`);
	} catch (e) {
		const finallyRan = lockedRead(ran, (b: boolean): boolean => b);
		report(finallyRan ? "in try with finally, finally ran" : "in try with finally, finally skipped", t0, e);
	}
}

function inCatch(): void {
	const t0 = Date.now();
	try {
		const v = await spawn((): int32 => { let s: int32 = 0; try { if (s == 0) throw new Error("enter catch"); } catch (e) { for (let i: int32 = 0; i < long; i++) { s = (s + (i & 3)) % 1000003; } } return s; }, { timeout: 50 });
		returned("in catch", `${v}`);
	} catch (e) { report("in catch", t0, e); }
}

function inSwitch(): void {
	const t0 = Date.now();
	try {
		const v = await spawn((): int32 => { let s: int32 = 0; const k: int32 = 1; switch (k) { case 1: { for (let i: int32 = 0; i < long; i++) { s = (s + (i & 3)) % 1000003; } break; } default: s = 9; } return s; }, { timeout: 50 });
		returned("in switch", `${v}`);
	} catch (e) { report("in switch", t0, e); }
}

function labeled(): void {
	const t0 = Date.now();
	try {
		const v = await spawn((): int32 => { let s: int32 = 0; outer: for (let i: int32 = 0; i < long; i++) { for (let j: int32 = 0; j < 3; j++) { s = (s + (j & 3)) % 1000003; if (j == 1) continue outer; } } return s; }, { timeout: 50 });
		returned("labeled", `${v}`);
	} catch (e) { report("labeled", t0, e); }
}

function doWhile(): void {
	const t0 = Date.now();
	try {
		const v = await spawn((): int32 => { let s: int32 = 0; let i: int32 = 0; do { s = (s + (i & 3)) % 1000003; i++; } while (i < long); return s; }, { timeout: 50 });
		returned("do while", `${v}`);
	} catch (e) { report("do while", t0, e); }
}

function statementBody(): void {
	const t0 = Date.now();
	try {
		const v = await spawn((): int32 => { let i: int32 = 0; while (i < long) i = i + 1 + (i & 0); return i; }, { timeout: 50 });
		returned("statement body", `${v}`);
	} catch (e) { report("statement body", t0, e); }
}

function busy(ms: number): int32 {
	const until = Date.now() + ms;
	let n: int32 = 0;
	while (Date.now() < until) n = (n + 1) % 7;
	return n;
}

function slowBody(): void {
	const t0 = Date.now();
	try {
		const v = await spawn((): int32 => { let s: int32 = 0; for (let i: int32 = 0; i < 1000; i++) { s = s + busy(20); } return s; }, { timeout: 50 });
		returned("slow body", `${v}`);
	} catch (e) { report("slow body", t0, e); }
}

function slowBodyAfterTightLoop(): void {
	const t0 = Date.now();
	try {
		const v = await spawn((): int32 => { let s: int32 = 0; for (let i: int32 = 0; i < 100000; i++) { s = (s + (i & 3)) % 1000003; } for (let i: int32 = 0; i < 1000; i++) { s = s + busy(10); } return s; }, { timeout: 50 });
		returned("slow body after a tight loop", `${v}`);
	} catch (e) { report("slow body after a tight loop", t0, e); }
}

function classResult(): void {
	const t0 = Date.now();
	try {
		const v = await spawn((): Box => { const b = new Box(); b.next = b; for (let i = 0; i < long; i = i + 1) { b.v = (b.v + (i % 7)) % 1000003; } return b; }, { timeout: 50 });
		returned("class", `${v.v}`);
	} catch (e) { report("class", t0, e); }
}

function structResult(): void {
	const t0 = Date.now();
	try {
		const v = await spawn((): Pair => { let a = 0; for (let i = 0; i < long; i = i + 1) { a = (a + (i % 7)) % 1000003; } return { a, b: `s${a}` }; }, { timeout: 50 });
		returned("struct", `${v.a}`);
	} catch (e) { report("struct", t0, e); }
}

function stringResult(): void {
	const t0 = Date.now();
	try {
		const v = await spawn((): string => { let a = 0; for (let i = 0; i < long; i = i + 1) { a = (a + (i % 7)) % 1000003; } return `s${a}`; }, { timeout: 50 });
		returned("string", v);
	} catch (e) { report("string", t0, e); }
}

function voidThunk(): void {
	const t0 = Date.now();
	try {
		await spawn(() => { let a = 0; for (let i = 0; i < long; i = i + 1) { a = (a + (i % 7)) % 1000003; } if (a < 0) console.log("negative"); }, { timeout: 50 });
		returned("void", "");
	} catch (e) { report("void", t0, e); }
}

function movedCapture(): void {
	const t0 = Date.now();
	const b = new Box();
	try {
		const v = await spawn((): number => { for (let i = 0; i < long; i = i + 1) { b.v = (b.v + (i % 7)) % 1000003; } return b.v; }, { timeout: 50, move: [b] });
		returned("moved capture", `${v}`);
	} catch (e) { report("moved capture", t0, e); }
}

function groupTimeoutOnLaterSlot(): void {
	const t0 = Date.now();
	try {
		const g = await Promise.all([
			spawn((): int32 => { let s: int32 = 0; for (let i: int32 = 0; i < long; i++) { s = (s + (i & 3)) % 1000003; } return s; }),
			spawn((): int32 => { let s: int32 = 0; for (let i: int32 = 0; i < long; i++) { s = (s + (i & 3)) % 1000003; } return s; }, { timeout: 50 }),
		]);
		returned("group timeout on later slot", `${g[0] + g[1]}`);
	} catch (e) { report("group timeout on later slot", t0, e); }
}

function groupVoid(): void {
	const t0 = Date.now();
	try {
		await Promise.all([
			spawn(() => { let s: int32 = 0; for (let i: int32 = 0; i < long; i++) { s = (s + (i & 3)) % 1000003; } if (s < 0) console.log("negative"); }, { timeout: 50 }),
			spawn(() => { let s: int32 = 0; for (let i: int32 = 0; i < long; i++) { s = (s + (i & 3)) % 1000003; } if (s < 0) console.log("negative"); }),
		]);
		returned("group void", "");
	} catch (e) { report("group void", t0, e); }
}

function fastChild(): void {
	const v = await spawn((): int32 => { let s: int32 = 0; for (let i: int32 = 0; i < 1000; i++) { s = s + (i & 3); } return s; }, { timeout: 60000 });
	returned("fast child", `${v}`);
}

function everyShape(): void {
	number(); int32While(); nested(); afterTry(); inTryFinally(); inCatch(); inSwitch(); labeled(); doWhile(); statementBody(); slowBody(); slowBodyAfterTightLoop();
	classResult(); structResult(); stringResult(); voidThunk(); movedCapture(); groupTimeoutOnLaterSlot(); groupVoid(); fastChild();
}

async function asyncSingle(): Promise<void> {
	const t0 = Date.now();
	try {
		const v = await spawn((): int32 => { let s: int32 = 0; for (let i: int32 = 0; i < long; i++) { s = (s + (i & 3)) % 1000003; } return s; }, { timeout: 50 });
		returned("async single", `${v}`);
	} catch (e) { report("async single", t0, e); }
}

async function asyncGroup(): Promise<void> {
	const t0 = Date.now();
	try {
		const g = await Promise.all([
			spawn((): int32 => { let s: int32 = 0; for (let i: int32 = 0; i < long; i++) { s = (s + (i & 3)) % 1000003; } return s; }, { timeout: 50 }),
			spawn((): int32 => { let s: int32 = 0; for (let i: int32 = 0; i < long; i++) { s = (s + (i & 3)) % 1000003; } return s; }),
		]);
		returned("async group", `${g[0] + g[1]}`);
	} catch (e) { report("async group", t0, e); }
}

everyShape();
await asyncSingle();
await asyncGroup();

struct Hold { release: boolean; started: int32; }
const hold = new Locked<Hold>({ release: false, started: 0 });
function holdWorker(): int32 {
	lockedUpdate(hold, (h: Hold): Hold => ({ release: h.release, started: h.started + 1 }));
	while (!lockedRead(hold, (h: Hold): boolean => h.release)) {}
	return 1;
}
const workers = availableParallelism();
const holders: Promise<int32>[] = [];
for (let i = 0; i < workers; i++) holders.push(spawn(() => holdWorker()));
while (lockedRead(hold, (h: Hold): int32 => h.started) < workers) {}
pool = "waiter runs it";
everyShape();
lockedUpdate(hold, (h: Hold): Hold => ({ release: true, started: h.started }));
let held = 0;
for (const h of holders) held += await h;
console.log(`workers held: ${held == workers}`);
console.log(`loops that missed the deadline: ${missed}`);
