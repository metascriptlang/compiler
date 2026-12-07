// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: plainNullCopy: true d1
// @stdout: plainActiveCopy: c2 false d102 d2
// @stdout: scalarNullCopy: true d3
// @stdout: scalarActiveCopy: c4 false false d104 d4
// @stdout: tagNullCopy: true
// @stdout: tagActiveCopy: c6 lc7 false false ld1007 d106 ld7 d6
// @stdout: nullDrop: true
// @stdout: assignNull: d8 true
// @stdout: assignNullUnion: d9 true
// @stdout: movedFrom: false d10

struct K { id: int32; }
struct L { id: int32; }
let log = "";
function onCopy(this ref dest: K, src: K): void { log += ` c${src.id}`; dest.id = src.id + 100; }
function onDestroy(this k: K): void { if (k.id != 0) log += ` d${k.id}`; }
function onCopy(this ref dest: L, src: L): void { log += ` lc${src.id}`; dest.id = src.id + 1000; }
function onDestroy(this l: L): void { if (l.id != 0) log += ` ld${l.id}`; }
function mk(id: int32): K { return { id: id }; }
function mkL(id: int32): L { return { id: id }; }

type KN = K | int32 | null;
type KL = K | L | null;

function show(name: string, run: () => void): void {
	log = "";
	run();
	console.log(`${name}:${log}`);
}

function plainNullCopy(): void { const ks: (K | null)[] = [null, mk(1)]; const a = ks[0]; log += ` ${a == null}`; }
function plainActiveCopy(): void { const ks: (K | null)[] = [mk(2)]; const a = ks[0]; log += ` ${a == null}`; }
function scalarNullCopy(): void { const ns: KN[] = [null, mk(3)]; const a = ns[0]; log += ` ${a == null}`; }
function scalarActiveCopy(): void { const ns: KN[] = [mk(4), 5]; const a = ns[0]; const b = ns[1]; log += ` ${a == null} ${b == null}`; }
function tagNullCopy(): void { const xs: KL[] = [null]; const p = xs[0]; log += ` ${p == null}`; }
function tagActiveCopy(): void { const xs: KL[] = [mk(6)]; const ys: KL[] = [mkL(7)]; const p = xs[0]; const q = ys[0]; log += ` ${p == null} ${q == null}`; }
function nullDrop(): void { let n: K | null = null; n = null; log += ` ${n == null}`; }
function assignNull(): void { let m: K | null = mk(8); m = null; log += ` ${m == null}`; }
function assignNullUnion(): void { let m: KN = mk(9); m = null; log += ` ${m == null}`; }
function movedFrom(): void { let m: K | null = mk(10); const t = m; log += ` ${t == null}`; }

show("plainNullCopy", plainNullCopy);
show("plainActiveCopy", plainActiveCopy);
show("scalarNullCopy", scalarNullCopy);
show("scalarActiveCopy", scalarActiveCopy);
show("tagNullCopy", tagNullCopy);
show("tagActiveCopy", tagActiveCopy);
show("nullDrop", nullDrop);
show("assignNull", assignNull);
show("assignNullUnion", assignNullUnion);
show("movedFrom", movedFrom);
