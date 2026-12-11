// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: assign n1
// @stdout: drops 2
// @stdout: rvalue n3
// @stdout: drops 4
// @stdout: decl n1
// @stdout: drops 5
// note: a user onMove can only copy the counted fields of its source, so the source is released after it; every Tag is freed once whether the move reassigns a local, takes a call result or binds a declaration
class Tag { id: int32 = 0; }
let drops: int32 = 0;
function onDestroy(this self: Tag): void { drops += 1; }
struct W { id: int32; name: string; t: Tag | null; }
function onMove(this ref dest: W, src: W): void { dest.id = src.id; dest.name = src.name; dest.t = src.t; }
function onMoved(this ref self: W): void { self.name = ""; self.t = null; }
function mk(i: int32): W { const t = new Tag(); t.id = i; return { id: i, name: "n" + i.toString(), t: t }; }
function reassign(): void { let b = mk(2); const a = mk(1); b = a; console.log("assign " + b.name); }
function fromCall(): void { let b = mk(2); b = mk(3); console.log("rvalue " + b.name); }
function declared(): void { const a = mk(1); const b = a; console.log("decl " + b.name); }
reassign();
console.log("drops " + drops.toString());
fromCall();
console.log("drops " + drops.toString());
declared();
console.log("drops " + drops.toString());
