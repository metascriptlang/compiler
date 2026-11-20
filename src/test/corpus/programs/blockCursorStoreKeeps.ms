// A checked loop that stores its kept elements at a cursor (filter, a for-of that pushes under a test, a hand-written
// compaction into an array with exactly enough room) gives the checked loop's result for sources shorter than,
// equal to and longer than one block (NIM-REF TR-41). The stdout is Node's.
//
// @stdout: 0 0 0 0 0 0|0 0 0 0 0 0|1 10 1 10 1 20|681 333895 681 333895 681 667790|682 334059 682 334059 682 668118|682 334059 682 334059 682 668118|1364 670806 1364 670806 1364 1341612|3330 1663335 3330 1663335 3330 3326670

function filled(n: int32): int32[] { const out: int32[] = []; for (let i: int32 = 0; i < n; i++) out.push((i * 7 + 3) % 1000); return out; }
function sum(xs: int32[]): int32 { let t: int32 = 0; for (const x of xs) t += x; return t; }
function viaFilter(a: int32[]): int32[] { return a.filter((x) => x % 3 != 0); }
function viaForOf(a: int32[]): int32[] { const out: int32[] = []; for (const x of a) { if (x % 3 != 0) out.push(x); } return out; }
function compactInto(a: int32[], out: int32[]): int32 {
	let n: int32 = 0;
	for (let i = 0; i < a.length; i++) { const x = a[i]; if (x % 3 != 0) { out[n] = x * 2; n += 1; } }
	return n;
}
function zeros(n: int32): int32[] { const out: int32[] = []; for (let i: int32 = 0; i < n; i++) out.push(0); return out; }

const parts: string[] = [];
for (const size of [0, 1, 2, 1023, 1024, 1025, 2049, 5000]) {
	const a = filled(size as int32);
	const f = viaFilter(a);
	const g = viaForOf(a);
	const exact = zeros(f.length as int32);
	const n = compactInto(a, exact);
	parts.push([f.length, sum(f), g.length, sum(g), n, sum(exact)].join(" "));
}
console.log(parts.join("|"));
