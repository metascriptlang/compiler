// @skip-js: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: awaitReassigned: release5 now6 release6
// @stdout: reassignedAcross: release5 now6 release6
// @stdout: awaitDeclared: now7 release7
// @stdout: noAwaitReturn: now8 release8
// @stdout: heldAcross: now4 release4
// @stdout: releasedBeforeReturn: release1 now9 release9
// @stdout: fieldAwaited: release1 field2 release2
// @stdout: named: release5 now6 n6 release6
// note: inside an async function the compiler's own values (the struct returned into the future, the awaited value written into a local or a field, a local released when the function completes) are handed over without a move, so a struct's onMoved never runs; only the value a place held is destroyed, once.
struct Tok { id: int32; }
struct Named { id: int32; name: string; }
class Box { t: Tok; constructor() { this.t = mint(1); } }

let seen: string = "";
function onMoved(this ref t: Tok): void { seen += ` moved-from${t.id}`; t.id = 0; }
function onDestroy(this t: Tok): void { if (t.id != 0) seen += ` release${t.id}`; }
function onMoved(this ref n: Named): void { seen += ` moved-from${n.id}`; n.id = 0; }
function onDestroy(this n: Named): void { if (n.id != 0) seen += ` release${n.id}`; }

function mint(id: int32): Tok { return { id }; }
async function tick(): Promise<void> { await sleepAsync(0); }
async function mintLater(id: int32): Promise<Tok> { await tick(); return mint(id); }
async function mintNow(id: int32): Promise<Tok> { return mint(id); }
async function mintKeeping(id: int32): Promise<Tok> { const kept = mint(1); await tick(); if (kept.id != 1) seen += " lost"; return mint(id); }
async function namedLater(id: int32): Promise<Named> { await tick(); return { id, name: `n${id}` }; }
function report(tag: string): void { console.log(`${tag}:${seen}`); seen = ""; }

async function awaitReassigned(): Promise<void> { let t = mint(5); t = await mintLater(6); seen += ` now${t.id}`; }
async function reassignedAcross(): Promise<void> { let t = mint(5); await tick(); t = mint(6); seen += ` now${t.id}`; }
async function awaitDeclared(): Promise<void> { const t = await mintLater(7); seen += ` now${t.id}`; }
async function noAwaitReturn(): Promise<void> { const t = await mintNow(8); seen += ` now${t.id}`; }
async function heldAcross(): Promise<void> { const t = mint(4); await tick(); seen += ` now${t.id}`; }
async function releasedBeforeReturn(): Promise<void> { const t = await mintKeeping(9); seen += ` now${t.id}`; }
async function fieldAwaited(): Promise<void> { const b = new Box(); b.t = await mintLater(2); seen += ` field${b.t.id}`; }
async function named(): Promise<void> { let n = await namedLater(5); n = await namedLater(6); seen += ` now${n.id} ${n.name}`; }

await awaitReassigned(); report("awaitReassigned");
await reassignedAcross(); report("reassignedAcross");
await awaitDeclared(); report("awaitDeclared");
await noAwaitReturn(); report("noAwaitReturn");
await heldAcross(); report("heldAcross");
await releasedBeforeReturn(); report("releasedBeforeReturn");
await fieldAwaited(); report("fieldAwaited");
await named(); report("named");
