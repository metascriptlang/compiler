// @stdout: 1,2,3|1,1,1|4,5,6|1,2,3|1,2,3|7,8,9|a,b,c|3,2,1|4,5,6|1|3,4,5|7,8,9
// @skip-js: the extern names C runtime functions, which JS has no counterpart for
// @skip-raiser: the extern names C runtime functions, which the Raiser VM does not link
// note: an extern whose first parameter is `this ref arr: Vec<T>` and whose `from "&name"` clause also takes the address of that receiver passes the address once, whichever shape holds the container: a Vec local, a T[] local, a T[] class field, a Vec struct field, a `ref` parameter, a T[] a call returns. Before, the implicit address of the ref receiver and the `&` clause both applied, and the C call took the address of a temporary pointer.
extern function sortR(this ref arr: Vec<number>): void from "&msNumberArraySort";
extern function fillR(this ref arr: Vec<number>, value: number): void from "&msNumberArrayFill";
extern function reverseR(this ref arr: Vec<number>): void from "&msNumberArrayReverse";
extern function sortP(this arr: Vec<number>): void from "&msNumberArraySort";
extern function sortS(this ref arr: Vec<string>): void from "&msStringArraySort";
class Holder { items: number[] = [3, 1, 2]; }
struct Bag { v: Vec<number>; }
function mk(): Vec<number> { return [3, 1, 2]; }
const q: number[] = [9, 7, 8];
function heldQ(): number[] { return q; }
let calls: int32 = 0;
function which(b: Bag[]): int32 { calls++; return 1; }
function sortThrough(ref v: Vec<number>): void { v.sortR(); }

let v: Vec<number> = [3, 1, 2];
let w: Vec<number> = [9, 8, 7];
const a: number[] = [6, 5, 4];
const h = new Holder();
let bag: Bag = { v: [3, 2, 1] };
let z: Vec<number> = [9, 7, 8];
let s: Vec<string> = ["b", "c", "a"];
v.sortR();
w.fillR(1);
a.sortR();
h.items.sortR();
bag.v.sortR();
sortThrough(z);
s.sortS();
const sorted = `${v.join(",")}|${w.join(",")}|${a.join(",")}|${h.items.join(",")}|${bag.v.join(",")}|${z.join(",")}|${s.join(",")}`;
v.reverseR();
const bags: Bag[] = [{ v: [9, 8] }, { v: [6, 5, 4] }];
bags[which(bags)].v.sortR();
heldQ().sortR();
mk().sortP();
let p: Vec<number> = [5, 4, 3];
p.sortP();
console.log(`${sorted}|${v.join(",")}|${bags[1].v.join(",")}|${calls}|${p.join(",")}|${q.join(",")}`);
