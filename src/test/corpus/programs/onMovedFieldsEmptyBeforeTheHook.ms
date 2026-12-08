// @xfail(raiser): the Raiser empties a counted field of a moved-from frame value without releasing its string, so the run ends with "1 string items live after program end", and never runs the hook on a hooked struct held as a field (`nested` reads moved=0)
// @skip-js: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: counted: sunk=3 moved=1 dies=2
// @stdout: fd: moved5 take5:aa close5
// @stdout: nested: sunk=3 moved=1
// @stdout: assign: sunk=3 moved=1 dies=2 kept=xxx
// @stdout: plain: moved5 take5 close5
struct S { id: int32; s: string; }
struct Fd { fd: int32; name: string; }
struct A { id: int32; s: string; }
struct P { fd: int32; }
struct W { inner: S; tag: string; }

let dies: int32 = 0;
let moved: int32 = 0;
let sunk: int32 = 0;
let log: string = "";
let kept: string = "";
let limit: int32 = 100;

function onDestroy(this ref x: S): void { dies += 1; }
function onCopy(this ref d: S, s: S): void { d.id = s.id; d.s = s.s; }
function onMoved(this ref x: S): void { moved += 1; x.id = 0; }

function onDestroy(this ref x: Fd): void { if (x.fd >= 0) log += ` close${x.fd}`; }
function onMoved(this ref x: Fd): void { log += ` moved${x.fd}`; x.fd = -1; }

function onDestroy(this ref x: A): void { dies += 1; }
function onCopy(this ref d: A, s: A): void { d.id = s.id; d.s = s.s; }
function onMoved(this ref x: A): void { moved += 1; x.id = 0; x.s = ""; }

function onDestroy(this ref x: P): void { if (x.fd >= 0) log += ` close${x.fd}`; }
function onMoved(this ref x: P): void { log += ` moved${x.fd}`; x.fd = -1; }

function mayRaise(id: int32): void { if (id > limit) throw new Error("too big"); }
function sinkS(sink x: S): void { sunk += x.s.length; }
function sinkW(sink w: W): void { sunk += w.inner.s.length; }
function sinkA(sink x: A): void { sunk += x.s.length; kept = x.s; }
function takeFd(sink f: Fd): void { log += ` take${f.fd}:${f.name}`; }
function takeP(sink f: P): void { log += ` take${f.fd}`; }

function counted(id: int32): void {
	const x: S = { id: id, s: "x".repeat(3) };
	sinkS(x);
	mayRaise(id);
}
function assign(id: int32): void {
	const x: A = { id: id, s: "x".repeat(3) };
	sinkA(x);
	mayRaise(id);
}
function fd(n: int32): void {
	const f: Fd = { fd: 5, name: "a".repeat(2) };
	takeFd(f);
	mayRaise(n);
}
function nested(id: int32): void {
	const w: W = { inner: { id: id, s: "x".repeat(3) }, tag: "t".repeat(2) };
	sinkW(w);
	mayRaise(id);
}
function plain(n: int32): void {
	const f: P = { fd: 5 };
	takeP(f);
	mayRaise(n);
}

counted(7);
console.log(`counted: sunk=${sunk} moved=${moved} dies=${dies}`);
dies = 0; moved = 0; sunk = 0;
assign(7);
console.log(`assign: sunk=${sunk} moved=${moved} dies=${dies} kept=${kept}`);
dies = 0; moved = 0; sunk = 0;
fd(1);
console.log(`fd:${log}`);
log = "";
nested(7);
console.log(`nested: sunk=${sunk} moved=${moved}`);
plain(1);
console.log(`plain:${log}`);
