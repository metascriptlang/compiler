// @stdout: pure 2 2 | capture 1 | rebinds 5 1 | local 7 1 | update 1 | whole 1 | nested 1 | element 6 | callback 1 | method 1 | stored 1 | async 1 | generator 1
struct Vec2 { x: int32; y: int32; }
struct Bag { v: Vec2; items: int32[]; }
class Box { v: Vec2 = { x: 1, y: 1 }; bump(p: Vec2): int32 { this.v.x = 9; return p.x; } }
let gv: Vec2 = { x: 1, y: 1 };
let gb: Bag = { v: { x: 1, y: 1 }, items: [1] };
const box = new Box();
const kept: Vec2[] = [];
function pure(p: Vec2): int32 { return p.x + p.y; }
function sum(a: int32, b: int32): int32 { return a + b; }
function callsPure(p: Vec2): int32 { return sum(p.x, p.y); }
function capture(p: Vec2): () => int32 { return () => p.x; }
function rebinds(p: Vec2): int32 { p = { x: 5, y: 5 }; return p.x; }
function writesLocalCopy(p: Vec2): int32 { let q = p; q.x = 7; return q.x; }
function incr(): void { gv.x++; }
function viaUpdate(p: Vec2): int32 { incr(); return p.x; }
function viaWhole(p: Vec2): int32 { gv = { x: 3, y: 3 }; return p.x; }
function viaNested(p: Vec2): int32 { gb.v.x = 4; return p.x; }
function viaElementOfField(b: Bag): int32 { gb.items[0] = 6; return b.items[0]; }
function viaCallback(p: Vec2, f: () => void): int32 { f(); return p.x; }
function store(p: Vec2): void { kept.push(p); }
async function suspends(p: Vec2): Promise<int32> { await Promise.resolve(0); return p.x; }
function* yields(p: Vec2): Iterator<int32> { yield p.x; }
function handsToGenerator(p: Vec2): Iterator<int32> { return yields(p); }
const f = capture(gv); gv.x = 2;
const r1 = f();
gv.x = 1;
const r0 = `${pure(gv)} ${callsPure(gv)}`;
const r2 = `${rebinds(gv)} ${gv.x}`;
const r3 = `${writesLocalCopy(gv)} ${gv.x}`;
const r4 = viaUpdate(gv);
gv = { x: 1, y: 1 };
const r5 = viaWhole(gv);
gv = { x: 1, y: 1 };
const r6 = viaNested(gb.v);
const r7 = viaElementOfField(gb);
const r8 = viaCallback(gv, () => { gv.x = 8; });
gv = { x: 1, y: 1 };
const r9 = box.bump(box.v);
store(gv); gv.x = 3;
const r10 = kept[0].x;
gv.x = 1;
const pending = suspends(gv); gv.x = 4;
const r11 = await pending;
gv.x = 1;
const it = handsToGenerator(gv); gv.x = 6;
const step = it.next();
const r12 = step.done ? 0 : step.value;
console.log(`pure ${r0} | capture ${r1} | rebinds ${r2} | local ${r3} | update ${r4} | whole ${r5} | nested ${r6} | element ${r7} | callback ${r8} | method ${r9} | stored ${r10} | async ${r11} | generator ${r12}`);
