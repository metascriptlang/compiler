// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: compound c=11 a=1 copies=1 dies=2
// @stdout: step c=2 a=1 copies=1 dies=2
// @stdout: nested c=6 a=1 copies=1 dies=2
// @stdout: element e=11 xs0=1 copies=1 dies=2
// @stdout: parameter c=11 a=1 copies=1 dies=2
// @stdout: only read c=1 a=1 copies=0 dies=1
struct In { v: int32; }
struct R { id: int32; inner: In; }
let copies: int32 = 0;
let dies: int32 = 0;
function onDestroy(this ref r: R): void { dies += 1; }
function onCopy(this ref dest: R, src: R): void { copies += 1; dest.id = src.id; dest.inner = src.inner; }
function mk(id: int32): R { return { id: id, inner: { v: 1 } }; }

function compound(): string { const a = mk(1); let c = a; c.id += 10; return `compound c=${c.id} a=${a.id}`; }
function step(): string { const a = mk(1); let c = a; c.id++; return `step c=${c.id} a=${a.id}`; }
function nested(): string { const a = mk(1); let c = a; c.inner.v += 5; return `nested c=${c.inner.v} a=${a.inner.v}`; }
function element(): string { const xs: R[] = [mk(1)]; let e = xs[0]; e.id += 10; return `element e=${e.id} xs0=${xs[0].id}`; }
function writesParameter(a: R): string { let c = a; c.id += 10; return `parameter c=${c.id} a=${a.id}`; }
function parameter(): string { const a = mk(1); return writesParameter(a); }
function onlyRead(): string { const a = mk(1); let c = a; return `only read c=${c.id} a=${a.id}`; }

for (const run of [compound, step, nested, element, parameter, onlyRead]) {
	copies = 0;
	dies = 0;
	const line = run();
	console.log(`${line} copies=${copies} dies=${dies}`);
}
