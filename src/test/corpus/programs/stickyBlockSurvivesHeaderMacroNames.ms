// A sticky block reads its elements in a C file where the annotation names <windows.h> defines as empty
// macros (`__in`, `__out`, `__inout`, `__in_opt`) are defined: an array through its guard, a span, and a store loop.
//
// @stdout: 4950 4950 100

when (c) {
	@emit("#define __in\n#define __out\n#define __inout\n#define __in_opt");
}

function shifted(xs: int32[], n: int32): int32 {
	let t: int32 = 0;
	for (let i: int32 = 0; i < n; i++) t += xs[i + 1];
	return t;
}

function viewed(xs: Readonly<Span<int32>>, n: int32): int32 {
	let t: int32 = 0;
	for (let i: int32 = 0; i < n; i++) t += xs[i + 1];
	return t;
}

function stored(out: int32[], xs: int32[], n: int32): void {
	for (let i: int32 = 0; i < n; i++) out[i] = xs[i + 1] + 1;
}

const values: int32[] = [];
for (let i = 0; i < 100; i++) values.push(i);
const out: int32[] = [];
for (let i = 0; i < 100; i++) out.push(0);
stored(out, values, 99);
console.log(shifted(values, 99), viewed(values, 99), out[98]);
