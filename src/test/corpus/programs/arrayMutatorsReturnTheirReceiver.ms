// @stdout: true true true true true true 5,4,3 0,0,0,0,1 true 7,8,9 0,0,0
// note: sort, reverse and fill on a T[] return the receiver itself, as the TypeScript methods do: the result is the same array in every lane, chains and writes through the result reach it, a local bound to it is an alias, and the result of a temporary receiver stays valid after the statement.
class P { n: int32; constructor(n: int32) { this.n = n; } }

const a: number[] = [3, 1, 2];
const s: string[] = ["b", "a"];
const ps: P[] = [new P(2), new P(1)];
const r1 = a.sort() === a;
const r2 = a.reverse() === a;
const r3 = a.fill(7) === a;
const r4 = s.sort() === s;
const r5 = ps.sort((x, y) => x.n - y.n) === ps;
const r6 = ps.reverse() === ps;
const t: number[] = [5, 3, 4];
const chain = t.sort().reverse().join(",");
a.sort().push(100);
const b = a.fill(0);
b.push(1);
const xs: number[] = [9, 7, 8];
const c = xs.slice().sort();
xs.fill(0);
console.log(`${r1} ${r2} ${r3} ${r4} ${r5} ${r6} ${chain} ${a.join(",")} ${b === a} ${c.join(",")} ${xs.join(",")}`);
