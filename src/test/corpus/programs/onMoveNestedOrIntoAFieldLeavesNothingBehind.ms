// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @xfail(raiser): the cell of a struct with a user onMove leaks when it moves inside another struct or into a field (inbox 2026-12-09-raiser-leaks-the-cell-of-a-hooked-struct-moved-inside-another-or-into-a-field)
// @stdout: nested assign n1
// @stdout: drops 2
// @stdout: nested decl n1
// @stdout: drops 3
// @stdout: field n2
// @stdout: drops 5
// note: a struct with a user onMove that copies its counted fields frees every Tag once when it moves inside an enclosing struct, by reassignment or by declaration, and when it is written into a class field
class Tag { id: int32 = 0; }
let drops: int32 = 0;
function onDestroy(this self: Tag): void { drops += 1; }
struct W { id: int32; name: string; t: Tag | null; }
function onMove(this ref dest: W, src: W): void { dest.id = src.id; dest.name = src.name; dest.t = src.t; }
function onMoved(this ref self: W): void { self.name = ""; self.t = null; }
struct O { k: int32; w: W; }
class H { w: W = { id: 0, name: "h", t: null }; }
function mk(i: int32): W { const t = new Tag(); t.id = i; return { id: i, name: "n" + i.toString(), t: t }; }
function nestedReassign(): void { let p: O = { k: 1, w: mk(2) }; const q: O = { k: 2, w: mk(1) }; p = q; console.log("nested assign " + p.w.name); }
function nestedDeclared(): void { const q: O = { k: 2, w: mk(1) }; const p = q; console.log("nested decl " + p.w.name); }
function field(): void { const h = new H(); const a = mk(1); h.w = a; h.w = mk(2); console.log("field " + h.w.name); }
nestedReassign();
console.log("drops " + drops.toString());
nestedDeclared();
console.log("drops " + drops.toString());
field();
console.log("drops " + drops.toString());
