// @stdout: shift a2 bc | thisRef a2 bc | user c2 ab | splice 1 c | insert 3 axc | reverse 3 cba | fill 3 zzz | field a2 bc | inner a2 bc | rich 2 2 | pop c2 ab | box a2 bc | module bc | local bc
struct Note { text: string; }
struct Rich { cell: int32 | null; note: Note | null; }
struct Holder { items: Vec<Note>; }
class Box { items: Vec<Note> = [{ text: "a" }, { text: "b" }, { text: "c" }]; }
let moduleNotes: Vec<Note> = [{ text: "a" }, { text: "b" }, { text: "c" }];
function three(): Vec<Note> { return [{ text: "a" }, { text: "b" }, { text: "c" }]; }
function show(v: Vec<Note>): string { return v.map((n: Note): string => n.text).join(""); }
function takeLast<T>(this ref arr: Vec<T>): T { return arr.pop(); }
function viaRef(ref v: Vec<Note>): string { const first = v.shift(); return first.text + v.length.toString(); }
function viaThisRef(this ref v: Vec<Note>): string { const first = v.shift(); return first.text + v.length.toString(); }
function viaUser(ref v: Vec<Note>): string { const last = v.takeLast(); return last.text + v.length.toString(); }
function viaSplice(ref v: Vec<Note>): int32 { v.splice(0, 2); return v.length as int32; }
function viaInsert(ref v: Vec<Note>): int32 { v.splice(1, 1, { text: "x" }); return v.length as int32; }
function viaReverse(ref v: Vec<Note>): int32 { v.reverse(); return v.length as int32; }
function viaFill(ref v: Vec<Note>): int32 { v.fill({ text: "z" }); return v.length as int32; }
function viaField(ref h: Holder): string { const first = h.items.shift(); return first.text + h.items.length.toString(); }
function viaInner(ref v: Vec<Note>): string { return viaRef(v); }
function viaRich(ref v: Vec<Rich>): int32 { const _first = v.shift(); return v.length as int32; }
function viaPop(ref v: Vec<Note>): string { const last = v.pop(); return last.text + v.length.toString(); }
function viaBox(b: Box): string { const first = b.items.shift(); return first.text + b.items.length.toString(); }
function main(): void {
	const out: string[] = [];
	let a = three();
	out.push(`shift ${viaRef(a)} ${show(a)}`);
	let b = three();
	out.push(`thisRef ${b.viaThisRef()} ${show(b)}`);
	let c = three();
	out.push(`user ${viaUser(c)} ${show(c)}`);
	let d = three();
	out.push(`splice ${viaSplice(d)} ${show(d)}`);
	let e = three();
	out.push(`insert ${viaInsert(e)} ${show(e)}`);
	let f = three();
	out.push(`reverse ${viaReverse(f)} ${show(f)}`);
	let g = three();
	out.push(`fill ${viaFill(g)} ${show(g)}`);
	let h: Holder = { items: three() };
	out.push(`field ${viaField(h)} ${show(h.items)}`);
	let i = three();
	out.push(`inner ${viaInner(i)} ${show(i)}`);
	let r: Vec<Rich> = [{ cell: 0, note: null }, { cell: 1, note: { text: "a" } }, { cell: null, note: null }];
	out.push(`rich ${viaRich(r)} ${r.length}`);
	let p = three();
	out.push(`pop ${viaPop(p)} ${show(p)}`);
	const box = new Box();
	out.push(`box ${viaBox(box)} ${show(box.items)}`);
	const _m = moduleNotes.shift();
	out.push(`module ${show(moduleNotes)}`);
	let l = three();
	const _l = l.shift();
	out.push(`local ${show(l)}`);
	console.log(out.join(" | "));
}
main();
