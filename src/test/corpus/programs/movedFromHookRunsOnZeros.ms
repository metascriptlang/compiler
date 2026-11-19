// @skip-js: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: base: R9 R0;
// @stdout: withString: S9[xxx] S0[];
// @stdout: sinkArg: keep9 R9 R0;
// @stdout: bindMove: R9 R0;
// @stdout: callResult: R8;
// @stdout: literal: R9;
// @stdout: noCallCanRaise: R9;
// @stdout: quietNew: R9;
// @stdout: quietCtor: R9;
// @stdout: quietDerived: R9;
// @stdout: quietMethod: R9;
// @stdout: quietStatic: R9;
// @stdout: raisingCtor: R9 R0;
// @stdout: raisingField: R9 R0;
// @stdout: raisingMethod: R9 R0;
// @stdout: throwingCtor: R9 caught;
// @stdout: throwingField: R9 caught;
// @stdout: throwingMethod: R9 caught;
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
function checkedId(id: int32): int32 {
	if (id > highestId) throw new Error("id out of range");
	return id;
}

let kept: int32 = 0;
let fieldId: int32 = 9;
class Plain { v: int32 = 1; }
class WithCtor { v: int32; constructor(v: int32) { this.v = v; } }
class Base { b: int32 = 2; }
class Derived extends Base { d: int32 = 3; }
class Checked { v: int32; constructor(v: int32) { this.v = checkedId(v); } }
class FieldChecked { v: int32 = checkedId(fieldId); }
class Box {
	v: int32 = 4;
	get(): int32 { return this.v; }
	under(limit: int32): int32 {
		if (this.v > limit) throw new Error("box over the limit");
		return this.v;
	}
	static make(): int32 { return 5; }
}

function base(): void { const t = mk(9); const h: Holder = { r: t, tag: "t" }; }
function withString(): void { const t = mkS(9); const h: SHolder = { s: t, tag: "t" }; }
function sinkArg(): void { const t = mk(9); keep(t); }
function bindMove(): void { const t = mk(9); const y = move t; }
function callResult(): void { const h: Holder = { r: mk(8), tag: "t" }; }
function literal(): void { const t: R = { id: 9 }; const h: Holder = { r: t, tag: "t" }; }
function noCallCanRaise(): void { const t = plain(9); const h: Holder = { r: t, tag: "t" }; }

function quietNew(): void { const t = plain(9); const h: Holder = { r: t, tag: "t" }; const p = new Plain(); kept = p.v; }
function quietCtor(): void { const t = plain(9); const h: Holder = { r: t, tag: "t" }; const p = new WithCtor(7); kept = p.v; }
function quietDerived(): void { const t = plain(9); const h: Holder = { r: t, tag: "t" }; const p = new Derived(); kept = p.d; }
function quietMethod(box: Box): void { const t = plain(9); const h: Holder = { r: t, tag: "t" }; kept = box.get(); }
function quietStatic(): void { const t = plain(9); const h: Holder = { r: t, tag: "t" }; kept = Box.make(); }
function raisingCtor(): void { const t = plain(9); const h: Holder = { r: t, tag: "t" }; const p = new Checked(7); kept = p.v; }
function raisingField(): void { const t = plain(9); const h: Holder = { r: t, tag: "t" }; const p = new FieldChecked(); kept = p.v; }
function raisingMethod(box: Box): void { const t = plain(9); const h: Holder = { r: t, tag: "t" }; kept = box.under(100); }
function throwingCtor(): void { const t = plain(9); const p = new Checked(1000); kept = p.v; kept = t.id; }
function throwingField(): void { const t = plain(9); const p = new FieldChecked(); kept = p.v; kept = t.id; }
function throwingMethod(box: Box): void { const t = plain(9); kept = box.under(1); kept = t.id; }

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
quietNew(); report("quietNew");
quietCtor(); report("quietCtor");
quietDerived(); report("quietDerived");
quietMethod(new Box()); report("quietMethod");
quietStatic(); report("quietStatic");
raisingCtor(); report("raisingCtor");
raisingField(); report("raisingField");
raisingMethod(new Box()); report("raisingMethod");
try { throwingCtor(); } catch (e) { seen += " caught"; }
report("throwingCtor");
fieldId = 1000;
try { throwingField(); } catch (e) { seen += " caught"; }
report("throwingField");
try { throwingMethod(new Box()); } catch (e) { seen += " caught"; }
report("throwingMethod");
