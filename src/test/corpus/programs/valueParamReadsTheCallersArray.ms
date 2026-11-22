// @stdout: vec 2 · receiver 1 · filter 1,2 · every 1,2,30 · result 1 · struct 1
// note: a value parameter is a read-only view; an array is passed by address on C, so a write the callee causes through another path is what it reads next, as a TS array does, on every backend. A small struct and a Result keep the value the call passed.

struct P { x: int32; y: int32; }

let gv: Vec<int32> = [1, 2, 3];
function vecLength(v: Vec<int32>, f: () => void): number { f(); return v.length; }

function receiverLength(this a: Vec<int32>, f: () => void): number { f(); return a.length; }
const xs: int32[] = [1, 2, 3];

const ys: int32[] = [1, 2, 3, 4, 5, 6];
const kept = ys.filter((x: int32, i: number): boolean => { while (ys.length > 2) ys.pop(); return true; });

const zs: int32[] = [1, 2, 3];
const seen: number[] = [];
zs.every((x: int32, i: number): boolean => { seen.push(x); if (i == 0) zs[2] = 30; return true; });

let gr: Result<int32, string> = Result.ok(1);
function resultValue(r: Result<int32, string>, f: () => void): int32 { f(); return r.ok ? r.value : -1; }

let gp: P = { x: 1, y: 1 };
function structX(p: P, f: () => void): int32 { f(); return p.x; }

const vec = vecLength(gv, () => { gv.pop(); });
const receiver = xs.receiverLength(() => { xs.pop(); xs.pop(); });
const result = resultValue(gr, () => { gr = Result.ok(9); });
const struct = structX(gp, () => { gp.x = 9; });
console.log(`vec ${vec} · receiver ${receiver} · filter ${kept.join(",")} · every ${seen.join(",")} · result ${result} · struct ${struct}`);
