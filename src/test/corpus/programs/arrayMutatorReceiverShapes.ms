// @stdout: 1,3,5,9 1,3,5,9 1,3,5,9 1,3,5,9
// @stdout: 9,5,3,1 9,5,3,1 9,5,3,1 9,5,3,1
// @stdout: 9 9 9 9
// @stdout: 7,7,7 7,7,7 7,7,7 7,7,7
// @stdout: 7,7 7,7 7,7 7,7
// @stdout: 7 7 7 7
// @stdout: 0 0 0 0
// @stdout: 1,2 1,2 1,2 1,2 2 2 2 2
// @stdout: 1 3 zzz
// @stdout: 40 40
// @stdout: 50 50
// @stdout: 8,9,8 8,9,8,8
// @stdout: 1 3 5 3,2,1
// note: the std array mutators run on a Vec local, a T[] local, a T[] class field and a Vec struct field alike: sort, reverse and fill return their receiver as TS does (on a Vec of numbers or strings through `this ref arr: Vec<T>`, on another Vec through Span<T> with no result, on a T[] the array itself), so a write through the result lands in the receiver, shift, splice, shrink and setLength take `this ref arr: Vec<T>`, push, pop and sort() are native. Same output on every lane.
class Holder { items: int32[] = [5, 3, 9, 1]; }
struct Bag { v: Vec<int32>; }
class P { n: int32; constructor(n: int32) { this.n = n; } }
class PH { ps: P[] = [new P(3), new P(1), new P(2)]; }
function run(tag: string, x: Vec<int32>): void {}

let v: Vec<int32> = [5, 3, 9, 1];
const a: int32[] = [5, 3, 9, 1];
const h = new Holder();
let bag: Bag = { v: [5, 3, 9, 1] };

v.sort((p, q) => p - q); a.sort((p, q) => p - q); h.items.sort((p, q) => p - q); bag.v.sort((p, q) => p - q);
console.log(v.join(","), a.join(","), h.items.join(","), bag.v.join(","));
v.reverse(); a.reverse(); h.items.reverse(); bag.v.reverse();
console.log(v.join(","), a.join(","), h.items.join(","), bag.v.join(","));
console.log(v.shift(), a.shift(), h.items.shift(), bag.v.shift());
v.fill(7); a.fill(7); h.items.fill(7); bag.v.fill(7);
console.log(v.join(","), a.join(","), h.items.join(","), bag.v.join(","));
v.splice(0, 1); a.splice(0, 1); h.items.splice(0, 1); bag.v.splice(0, 1);
console.log(v.join(","), a.join(","), h.items.join(","), bag.v.join(","));
v.shrink(1); a.shrink(1); h.items.shrink(1); bag.v.shrink(1);
console.log(v.join(","), a.join(","), h.items.join(","), bag.v.join(","));
v.setLength(0); a.setLength(0); h.items.setLength(0); bag.v.setLength(0);
console.log(v.length, a.length, h.items.length, bag.v.length);
v.push(2); v.push(1); a.push(2); a.push(1); h.items.push(2); h.items.push(1); bag.v.push(2); bag.v.push(1);
v.sort((p, q) => p - q); a.sort((p, q) => p - q); h.items.sort((p, q) => p - q); bag.v.sort((p, q) => p - q);
console.log(v.join(","), a.join(","), h.items.join(","), bag.v.join(","), v.pop(), a.pop(), h.items.pop(), bag.v.pop());
const ph = new PH();
ph.ps.sort((x, y) => x.n - y.n);
let pv: Vec<string> = ["b", "c", "a"];
pv.sort((x, y) => x < y ? -1 : 1); pv.reverse(); pv.fill("z");
console.log(ph.ps[0].n, ph.ps[2].n, pv.join(""));
const wa: int32[] = [3, 1, 2];
const wh = new Holder();
const s2 = wa.sort((p, q) => p - q); const s3 = wh.items.sort((p, q) => p - q);
s2[0] = 40; s3[0] = 40;
console.log(wa[0], wh.items[0]);
const r2 = wa.reverse(); const r3 = wh.items.reverse();
r2[0] = 50; r3[0] = 50;
console.log(wa[0], wh.items[0]);
const f2 = wa.fill(8); const f3 = wh.items.fill(8);
f2[1] = 9; f3[1] = 9;
console.log(wa.join(","), wh.items.join(","));
const nums: number[] = [3, 1, 2];
const strs: string[] = ["b", "c", "a"];
console.log(nums.sort()[0], strs.sort()[0] == "a" ? 3 : 0, nums.fill(5)[1], nums.reverse().join(",") == "5,5,5" ? "3,2,1" : "x");
