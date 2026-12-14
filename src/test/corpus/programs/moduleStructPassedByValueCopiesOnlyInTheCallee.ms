// @skip-js: C-only by design: user lifecycle hooks run where the DRC runs; JS has no destructors
// @stdout: const c=12 p=2 copies=1 dies=1
// @stdout: let c=12 p=2 copies=1 dies=1
// @stdout: nested c=6 p=1 copies=1 dies=1
// @stdout: local c=12 p=2 copies=1 dies=2
struct In { v: int32; }
struct R { id: int32; inner: In; }
let copies: int32 = 0;
let dies: int32 = 0;
function onDestroy(this ref r: R): void { dies += 1; }
function onCopy(this ref dest: R, src: R): void { copies += 1; dest.id = src.id; dest.inner = src.inner; }

function writesCopy(label: string, p: R): string { let c = p; c.id += 10; return `${label} c=${c.id} p=${p.id}`; }
function writesNested(p: R): string { let c = p; c.inner.v += 5; return `nested c=${c.inner.v} p=${p.inner.v}`; }

function report(line: string): void {
	console.log(`${line} copies=${copies} dies=${dies}`);
	copies = 0;
	dies = 0;
}

const q: R = { id: 2, inner: { v: 1 } };
let m: R = { id: 2, inner: { v: 1 } };

function local(): string {
	const l: R = { id: 2, inner: { v: 1 } };
	return writesCopy("local", l);
}

report(writesCopy("const", q));
report(writesCopy("let", m));
report(writesNested(q));
report(local());
