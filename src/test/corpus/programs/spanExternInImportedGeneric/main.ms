// @stdout: 1 2 3
// @stdout: 1 2 3
// @stdout: c a b
// A generic sort minted in an importing module still passes its spans to the swap externs as data and length.
import { ranked } from "./rank";

class P { constructor(public v: int32) {} }
struct S { v: int32; }

const ps: P[] = [new P(3), new P(1), new P(2)];
ps.sort((a: P, b: P): number => a.v - b.v);
console.log(ps[0].v, ps[1].v, ps[2].v);

const ss: S[] = [{ v: 2 }, { v: 3 }, { v: 1 }];
ss.sort((a: S, b: S): number => a.v - b.v);
console.log(ss[0].v, ss[1].v, ss[2].v);

const names = ranked<string>(["a", "b", "c"], (s: string): number => s == "c" ? 0 : s == "a" ? 1 : 2);
console.log(names[0], names[1], names[2]);
