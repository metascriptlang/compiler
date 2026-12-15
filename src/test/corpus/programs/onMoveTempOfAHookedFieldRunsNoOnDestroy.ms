// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: plain after 0 id 7
// @stdout: plain end 1
// @stdout: nested after 1 id 8
// @stdout: nested end 2
// @stdout: array after 2 id 9
// @stdout: array end 3
// @stdout: class after 3 id 10
// @stdout: class end 4
// @stdout: tuple after 4 id 5
// @stdout: tuple end 5
// @stdout: sized after 5 id 4
// @stdout: sized end 7
// @stdout: mixed after 7 s=a/e xs=1,2 words=x,y box=5 id 23
// @stdout: mixed end 9
// note: the move temp of `n = move m` is never destroyed, and the source is emptied as wasMoved does, so a hooked field counts one destroy per live value: at the end of the scope that holds it, not at the move
struct K { id: int32; }
let destroys: int32 = 0;
function onMove(this ref dest: K, src: K): void { dest.id = src.id; }
function onDestroy(this self: K): void { if (self.id != 0) destroys += 1; }
struct T1 { k: K; }
struct T2 { t1: T1; tag: int32; }
class Holder { t: T1 = { k: { id: 0 } }; }
function plain(): void {
	let m: T1 = { k: { id: 7 } };
	const n = move m;
	console.log("plain after " + destroys.toString() + " id " + n.k.id.toString());
}
function nested(): void {
	let m: T2 = { t1: { k: { id: 8 } }, tag: 1 };
	const n = move m;
	console.log("nested after " + destroys.toString() + " id " + n.t1.k.id.toString());
}
function intoArray(): void {
	let m: T1 = { k: { id: 9 } };
	const a: T1[] = [{ k: { id: 0 } }];
	a[0] = move m;
	console.log("array after " + destroys.toString() + " id " + a[0].k.id.toString());
}
function intoClass(): void {
	let m: T1 = { k: { id: 10 } };
	const h = new Holder();
	h.t = move m;
	console.log("class after " + destroys.toString() + " id " + h.t.k.id.toString());
}
struct TP { pair: [K, int32]; }
struct SA { ks: K[2]; }
function tupleField(): void {
	let m: TP = { pair: [{ id: 5 }, 1] };
	const n = move m;
	console.log("tuple after " + destroys.toString() + " id " + n.pair[0].id.toString());
}
function sizedField(): void {
	let m: SA = { ks: [{ id: 3 }, { id: 4 }] };
	const n = move m;
	console.log("sized after " + destroys.toString() + " id " + n.ks[1].id.toString());
}
class Box { v: int32 = 0; }
struct MI { k: K; label: string; }
struct MX { k: K; nums: [int32, int32]; name: string; words: string[]; box: Box; inner: MI; }
class MHolder { x: MX = { k: { id: 0 }, nums: [0, 0], name: "", words: [], box: new Box(), inner: { k: { id: 0 }, label: "" } }; }
function mixed(): void {
	const box = new Box();
	box.v = 5;
	let m: MX = { k: { id: 2 }, nums: [1, 2], name: "a", words: ["x", "y"], box: box, inner: { k: { id: 3 }, label: "e" } };
	const h = new MHolder();
	h.x = move m;
	console.log("mixed after " + destroys.toString() + " s=" + h.x.name + "/" + h.x.inner.label + " xs=" + h.x.nums[0].toString() + "," + h.x.nums[1].toString() + " words=" + h.x.words.join(",") + " box=" + h.x.box.v.toString() + " id " + h.x.k.id.toString() + h.x.inner.k.id.toString());
}
plain();
console.log("plain end " + destroys.toString());
nested();
console.log("nested end " + destroys.toString());
intoArray();
console.log("array end " + destroys.toString());
intoClass();
console.log("class end " + destroys.toString());
tupleField();
console.log("tuple end " + destroys.toString());
sizedField();
console.log("sized end " + destroys.toString());
mixed();
console.log("mixed end " + destroys.toString());
