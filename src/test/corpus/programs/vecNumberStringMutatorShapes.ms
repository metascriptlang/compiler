// @xfail(raiser): sort and string fill through a ref Vec parameter do not reach the caller on the Raiser, on main too; card 2026-11-12-sort-and-fill-through-a-ref-vec-parameter-do-not-reach-the-caller
// @stdout: 1,2,3 a,b,c 1,2,3 a,b,c 1,2,3 a,b,c
// @stdout: 3,2,1 c,b,a 3,2,1 c,b,a 3,2,1 c,b,a
// @stdout: 7,7,7 z,z,z 7,7,7 z,z,z 7,7,7 z,z,z
// note: sort, reverse and fill on a Vec of numbers or strings are `this ref arr: Vec<T>` externs, so they reach the container itself on a Vec local, a Vec struct field and a `ref` parameter alike, and run the same native on every lane.
struct Bag { n: Vec<number>; s: Vec<string>; }
function sortBoth(ref n: Vec<number>, ref s: Vec<string>): void { n.sort(); s.sort(); }
function flipBoth(ref n: Vec<number>, ref s: Vec<string>): void { n.reverse(); s.reverse(); }
function fillBoth(ref n: Vec<number>, ref s: Vec<string>): void { n.fill(7); s.fill("z"); }

let n: Vec<number> = [3, 1, 2];
let s: Vec<string> = ["b", "c", "a"];
let bag: Bag = { n: [3, 1, 2], s: ["b", "c", "a"] };
let pn: Vec<number> = [3, 1, 2];
let ps: Vec<string> = ["b", "c", "a"];

function show(): void {
	console.log(n.join(","), s.join(","), bag.n.join(","), bag.s.join(","), pn.join(","), ps.join(","));
}

n.sort(); s.sort(); bag.n.sort(); bag.s.sort(); sortBoth(pn, ps);
show();
n.reverse(); s.reverse(); bag.n.reverse(); bag.s.reverse(); flipBoth(pn, ps);
show();
n.fill(7); s.fill("z"); bag.n.fill(7); bag.s.fill("z"); fillBoth(pn, ps);
show();
