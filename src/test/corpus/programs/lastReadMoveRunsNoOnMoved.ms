// @skip-js: user lifecycle hooks run where the DRC runs; JS has no destructors
// @xfail(raiser): with a user onMoved on a struct the Raiser reads 0 from the moved value and ends with exit 139 (card 2026-11-03-raiser-onmoved-type-crashes-on-nil-address), on the installed build too
// @stdout: lastRead: sunk=7 moved=0 dies=1
// @stdout: forward: sunk=7 moved=0 dies=1
// @stdout: inLoop: sunk=6 moved=0 dies=3
// @stdout: reassignedInLoop: sunk=6 moved=3 dies=7
// @stdout: raisingAfter: sunk=7 moved=1 dies=2
// @stdout: caught
// @stdout: raisingAfterThrows: sunk=700 moved=1 dies=2
// @stdout: oneArmTaken: sunk=7 moved=1 dies=2
// @stdout: oneArmSkipped: sunk=0 moved=0 dies=1
// @stdout: bothArmsThen: sunk=7 moved=0 dies=1
// @stdout: bothArmsElse: sunk=7 moved=0 dies=1
// @stdout: earlyReturnTaken: sunk=0 moved=0 dies=1
// @stdout: earlyReturnSkipped: sunk=7 moved=1 dies=2
// @stdout: countedField: sunk=3 moved=0 dies=1
struct R { id: int32; }
struct S { id: int32; s: string; }
let moved: int32 = 0;
let dies: int32 = 0;
let sunk: int32 = 0;
let limit: int32 = 100;
function onDestroy(this ref r: R): void { dies += 1; }
function onCopy(this ref d: R, s: R): void { d.id = s.id; }
function onMoved(this ref r: R): void { moved += 1; r.id = 0; }
function onDestroy(this ref x: S): void { dies += 1; }
function onCopy(this ref d: S, s: S): void { d.id = s.id; d.s = s.s; }
function onMoved(this ref x: S): void { moved += 1; x.id = 0; x.s = ""; }
function sinkIt(sink r: R): void { sunk += r.id; }
function sinkS(sink x: S): void { sunk += x.s.length; }
function mayRaise(id: int32): void { if (id > limit) throw new Error("too big"); }
function report(name: string): void {
	console.log(`${name}: sunk=${sunk} moved=${moved} dies=${dies}`);
	sunk = 0; moved = 0; dies = 0;
}
function lastRead(): void {
	const x: R = { id: 7 };
	sinkIt(x);
}
function forward(sink r: R): void {
	sinkIt(r);
}
function inLoop(): void {
	for (let i: int32 = 1; i <= 3; i += 1) {
		const x: R = { id: i };
		sinkIt(x);
	}
}
function reassignedInLoop(): void {
	let x: R = { id: 0 };
	for (let i: int32 = 1; i <= 3; i += 1) {
		x = { id: i };
		sinkIt(x);
	}
}
function raisingAfter(id: int32): void {
	const x: R = { id: id };
	sinkIt(x);
	mayRaise(id);
}
function oneArm(c: boolean): void {
	const x: R = { id: 7 };
	if (c) sinkIt(x);
}
function bothArms(c: boolean): void {
	const x: R = { id: 7 };
	if (c) { sinkIt(x); } else { forward(x); }
}
function earlyReturn(c: boolean): void {
	const x: R = { id: 7 };
	if (c) return;
	sinkIt(x);
}
function countedField(): void {
	const x: S = { id: 7, s: "x".repeat(3) };
	sinkS(x);
}
lastRead(); report("lastRead");
const f: R = { id: 7 };
forward(f); report("forward");
inLoop(); report("inLoop");
reassignedInLoop(); report("reassignedInLoop");
raisingAfter(7); report("raisingAfter");
try { raisingAfter(700); } catch (e) { console.log("caught"); }
report("raisingAfterThrows");
oneArm(true); report("oneArmTaken");
oneArm(false); report("oneArmSkipped");
bothArms(true); report("bothArmsThen");
bothArms(false); report("bothArmsElse");
earlyReturn(true); report("earlyReturnTaken");
earlyReturn(false); report("earlyReturnSkipped");
countedField(); report("countedField");
