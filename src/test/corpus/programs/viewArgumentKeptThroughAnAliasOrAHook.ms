// @stdout: reassigned slice 2255 whole 32640
// @stdout: aliased slice 2255 whole 32640
// @stdout: hooked slice 2255 whole 32640
let G: int32[] = [];
class Grower { n: int32 = 0; }
function onDestroy(this g: Grower): void {
	for (let k: int32 = 0; k < 5000; k += 1) G.push(k);
}
function reassigned(view: Readonly<Span<int32>>, xs: int32[]): int64 {
	if (view.length > 100000) view = view[1..view.length];
	for (let k: int32 = 0; k < 5000; k += 1) xs.push(k);
	let s: int64 = 0;
	for (let i: int32 = 0; i < view.length; i += 1) s += view[i];
	return s;
}
function aliased(view: Readonly<Span<int32>>, xs: int32[]): int64 {
	const v = view;
	for (let k: int32 = 0; k < 5000; k += 1) xs.push(k);
	let s: int64 = 0;
	for (let i: int32 = 0; i < v.length; i += 1) s += v[i];
	return s;
}
function hooked(view: Readonly<Span<int32>>): int64 {
	let s: int64 = 0;
	{
		const g = new Grower();
		g.n = 1;
	}
	for (let i: int32 = 0; i < view.length; i += 1) s += view[i];
	return s;
}
function fresh(): int32[] {
	const xs: int32[] = [];
	for (let i: int32 = 0; i < 256; i += 1) xs.push(i);
	return xs;
}
let a = fresh();
let b = fresh();
console.log(`reassigned slice ${reassigned(a[200..211], a)} whole ${reassigned(b, b)}`);
a = fresh();
b = fresh();
console.log(`aliased slice ${aliased(a[200..211], a)} whole ${aliased(b, b)}`);
G = fresh();
const hs = hooked(G[200..211]);
G = fresh();
console.log(`hooked slice ${hs} whole ${hooked(G)}`);
