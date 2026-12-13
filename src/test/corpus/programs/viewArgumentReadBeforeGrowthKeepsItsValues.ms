// @stdout: readThenGrow slice 2255 whole 32640 len 256 1256
// @stdout: growThenRead slice 2255 whole 32640 len 256 1256
// @stdout: growWhileReading slice 2255 whole 32640 len 1256 1256
function readThenGrow(view: Readonly<Span<int32>>, xs: int32[]): int64 {
	let s: int64 = 0;
	for (let i: int32 = 0; i < view.length; i += 1) s += view[i];
	if (view.length > 100) for (let k: int32 = 0; k < 1000; k += 1) xs.push(k);
	return s;
}
function growThenRead(view: Readonly<Span<int32>>, xs: int32[]): int64 {
	if (view.length > 100) for (let k: int32 = 0; k < 1000; k += 1) xs.push(k);
	let s: int64 = 0;
	for (let i: int32 = 0; i < view.length; i += 1) s += view[i];
	return s;
}
function growWhileReading(view: Readonly<Span<int32>>, xs: int32[]): int64 {
	let s: int64 = 0;
	for (let i: int32 = 0; i < view.length; i += 1) {
		s += view[i];
		if (i == 2) for (let k: int32 = 0; k < 1000; k += 1) xs.push(k);
	}
	return s;
}
function fresh(): int32[] {
	const xs: int32[] = [];
	for (let i: int32 = 0; i < 256; i += 1) xs.push(i);
	return xs;
}
let a = fresh();
let b = fresh();
console.log(`readThenGrow slice ${readThenGrow(a[200..211], a)} whole ${readThenGrow(b, b)} len ${a.length} ${b.length}`);
a = fresh();
b = fresh();
console.log(`growThenRead slice ${growThenRead(a[200..211], a)} whole ${growThenRead(b, b)} len ${a.length} ${b.length}`);
a = fresh();
b = fresh();
console.log(`growWhileReading slice ${growWhileReading(a[200..211], a)} whole ${growWhileReading(b, b)} len ${a.length} ${b.length}`);
