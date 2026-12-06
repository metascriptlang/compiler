// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: 107k7 107k7 copies=2
// @stdout: false false copies=13
// @stdout: dropped: k40 k107 k107 k7 l1022 k121 l22 k21.

struct K { id: int32; tag: string; }
struct L { id: int32; }
let copies: int32 = 0;
let dropped = "dropped:";
function onCopy(this ref dest: K, src: K): void { copies += 1; dest.id = src.id + 100; dest.tag = src.tag; }
function onDestroy(this k: K): void { if (k.id != 0) dropped += ` k${k.id}`; }
function onCopy(this ref dest: L, src: L): void { copies += 10; dest.id = src.id + 1000; }
function onDestroy(this l: L): void { if (l.id != 0) dropped += ` l${l.id}`; }
function mk(id: int32): K { return { id: id, tag: "k" + id.toString() }; }
function mkL(id: int32): L { return { id: id }; }

type KL = K | L | null;

function show(k: K | null): string { return k == null ? "null" : `${k.id}${k.tag}`; }

function single(): void {
	const ks: (K | null)[] = [mk(7), null];
	const g = ks[0];
	let m: K | null = mk(40);
	m = ks[0];
	console.log(`${show(g)} ${show(m)} copies=${copies}`);
}

function pair(): void {
	const xs: KL[] = [mk(21)];
	const ys: KL[] = [mkL(22)];
	const p = xs[0];
	const q = ys[0];
	console.log(`${p == null} ${q == null} copies=${copies}`);
}

single();
pair();
console.log(`${dropped}.`);
