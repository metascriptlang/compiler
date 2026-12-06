// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: 101k1 n2 copies=1
// @stdout: 3k3 copies=1
// @stdout: 130k30 copies=2
// @stdout: n31 copies=2
// @stdout: object copies=3
// @stdout: dropped: k101 k1 k3 k32 k130 k30 k105 k5.

struct K { id: int32; tag: string; }
let copies: int32 = 0;
let dropped = "dropped:";
function onCopy(this ref dest: K, src: K): void { copies += 1; dest.id = src.id + 100; dest.tag = src.tag; }
function onDestroy(this k: K): void { if (k.id != 0) dropped += ` k${k.id}`; }
function mk(id: int32): K { return { id: id, tag: "k" + id.toString() }; }

type KN = K | int32 | null;
type KS = K | int32;
struct Box { v: KN; }

function idOf(n: KN): string {
	if (n == null) return "null";
	if (typeof n == "number") return "n" + n.toString();
	return `${n.id}${n.tag}`;
}

function nullable(): void {
	const ns: KN[] = [mk(1), 2, null];
	const a = ns[0];
	const b = ns[1];
	console.log(`${idOf(a)} ${idOf(b)} copies=${copies}`);
}

function inField(): void {
	const box: Box = { v: mk(3) };
	const c = box.v;
	console.log(`${idOf(c)} copies=${copies}`);
}

function assign(): void {
	const ns: KN[] = [mk(30), 31];
	let m: KN = mk(32);
	m = ns[0];
	console.log(`${idOf(m)} copies=${copies}`);
	m = ns[1];
	console.log(`${idOf(m)} copies=${copies}`);
}

function plain(): void {
	const ss: KS[] = [mk(5), 6];
	const h = ss[0];
	console.log(`${typeof h} copies=${copies}`);
}

nullable();
inField();
assign();
plain();
console.log(`${dropped}.`);
