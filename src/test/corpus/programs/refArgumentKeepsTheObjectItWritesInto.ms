// @stdout: owned 1 | shared 1 | module 1 n1 | element 1 64 | named 1 5 | control 5 5 6 2
class C { v: int32 = 1; name: string = "n" + (1).toString(); }
class P { child: Owned<C> = new C(); }
class Q { child: C = new C(); items: Vec<int32> = [1, 2]; }
struct Named { x: int32; name: string; a: int64; b: int64; }

function replaceOwned(ref v: int32, b: P): void { b.child = new C(); v = 5; }
function throughOwned(a: P, b: P): void { replaceOwned(a.child.v, b); }

function replaceShared(ref v: int32, b: Q): void { b.child = new C(); v = 5; }
function throughShared(a: Q, b: Q): void { replaceShared(a.child.v, b); }

let G: C = new C();
function replaceModule(ref v: int32): void { G = new C(); v = 5; }
function replaceModuleText(ref s: string): void { G = new C(); s = s + "x"; }

function clearThenWrite(ref v: int32, xs: C[]): void {
	xs.length = 0;
	for (let i = 0; i < 64; i++) xs.push(new C());
	v = 5;
}
function throughElement(a: C[], b: C[]): void { clearThenWrite(a[0].v, b); }

function setKey(ref v: int32, n: int32): void { v = n; }

function readNamed(ref n: int32, p: Named): int32 { n = 5; return p.x; }

function setAndPush(ref e: int32, other: int32[]): void { other.push(9); e = 6; }

function main(): void {
	const out: string[] = [];
	const p: Owned<P> = new P();
	throughOwned(p, p);
	out.push(`owned ${p.child.v}`);
	const q = new Q();
	throughShared(q, q);
	out.push(`shared ${q.child.v}`);
	replaceModule(G.v);
	const afterInt = G.v;
	replaceModuleText(G.name);
	out.push(`module ${afterInt} ${G.name}`);
	const xs: C[] = [new C()];
	throughElement(xs, xs);
	out.push(`element ${xs[0].v} ${xs.length}`);
	let nm: Named = { x: 1, name: "n" + (1).toString(), a: 0, b: 0 };
	out.push(`named ${readNamed(nm.x, nm)} ${nm.x}`);
	const c = new Q();
	setKey(c.child.v, 5);
	setKey(c.items[0], 5);
	let own: Vec<int32> = [0, 0];
	const mine: int32[] = [0];
	setAndPush(own[1], mine);
	out.push(`control ${c.child.v} ${c.items[0]} ${own[1]} ${mine.length}`);
	console.log(out.join(" | "));
}
main();
