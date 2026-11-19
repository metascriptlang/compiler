// @skip-js: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: base: R9 R0;
// @stdout: withString: S9[xxx] S0[];
// @stdout: sinkArg: keep9 R9 R0;
// @stdout: bindMove: R9 R0;
// @stdout: callResult: R8;
// @stdout: literal: R9;
// @stdout: noCallCanRaise: R9;
struct R { id: int32; }
struct S { id: int32; s: string; }
struct Holder { r: R; tag: string; }
struct SHolder { s: S; tag: string; }

let seen: string = "";
let highestId: int32 = 100;

function onDestroy(this r: R): void { seen += ` R${r.id}`; }
function onDestroy(this x: S): void { seen += ` S${x.id}[${x.s}]`; }

function mk(id: int32): R {
	if (id > highestId) throw new Error("id out of range");
	return { id: id };
}
function mkS(id: int32): S {
	if (id > highestId) throw new Error("id out of range");
	return { id: id, s: "x".repeat(3) };
}
function plain(id: int32): R { return { id: id }; }
function keep(sink r: R): void { seen += ` keep${r.id}`; }

function base(): void { const t = mk(9); const h: Holder = { r: t, tag: "t" }; }
function withString(): void { const t = mkS(9); const h: SHolder = { s: t, tag: "t" }; }
function sinkArg(): void { const t = mk(9); keep(t); }
function bindMove(): void { const t = mk(9); const y = move t; }
function callResult(): void { const h: Holder = { r: mk(8), tag: "t" }; }
function literal(): void { const t: R = { id: 9 }; const h: Holder = { r: t, tag: "t" }; }
function noCallCanRaise(): void { const t = plain(9); const h: Holder = { r: t, tag: "t" }; }

function report(name: string): void {
	console.log(`${name}:${seen};`);
	seen = "";
}

base(); report("base");
withString(); report("withString");
sinkArg(); report("sinkArg");
bindMove(); report("bindMove");
callResult(); report("callResult");
literal(); report("literal");
noCallCanRaise(); report("noCallCanRaise");
