// @stdout: local cba 3 | ref azz 3 | int 7,7 | array pq true | value qq
// note: fill, reverse and sort on a Vec of any element take `this ref arr: Vec<T>` and return the receiver as TS does, and write the caller's Vec through a `ref` parameter on every backend; on a T[] they return the array itself
struct Note { text: string; }
function show(v: Vec<Note>): string { return v.map((n: Note): string => n.text).join(""); }
function viaRef(ref v: Vec<Note>): number {
	v.fill({ text: "z" });
	v[0] = { text: "a" };
	v.reverse();
	return v.sort((a: Note, b: Note): number => a.text < b.text ? -1 : 1).length;
}
function viaRefInt(ref v: Vec<int32>): void { v.fill(7); }
let a: Vec<Note> = [{ text: "a" }, { text: "b" }, { text: "c" }];
const r = a.reverse();
let b: Vec<Note> = [{ text: "x" }, { text: "y" }, { text: "w" }];
const m = viaRef(b);
let c: Vec<int32> = [1, 2];
viaRefInt(c);
const xs: Note[] = [{ text: "q" }, { text: "p" }];
const ys = xs.sort((p: Note, q: Note): number => p.text < q.text ? -1 : 1);
let d: Vec<Note> = [{ text: "a" }, { text: "b" }];
d.fill({ text: "q" });
console.log(`local ${show(a)} ${r.length} | ref ${show(b)} ${m} | int ${c.join(",")} | array ${ys.map((x: Note): string => x.text).join("")} ${ys === xs} | value ${show(d)}`);
