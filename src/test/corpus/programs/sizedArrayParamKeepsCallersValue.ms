// @stdout: 5 3 5 7 5 4 7 5 1 4 3 1 13 8 8 1 5
// note: a sized array parameter goes by pointer like a struct of its size, so a callee that writes the caller's array through a module variable must still read the value it was passed (the caller copies first). Readonly and plain, generic, a call result, a literal, an element of an array of arrays, a closure capture, a function value and a small array.
type Row = uint64[4];
let g: uint64[4] = [1, 2, 3, 4];

function readAfterWrite(x: Readonly<uint64[4]>): uint64 {
	g[0] = 100;
	g[3] = 400;
	return x[0] + x[3];
}
function readAfterWritePlain(x: uint64[4]): uint64 {
	g[1] = 200;
	return x[1] + x[0];
}
function sum<T>(x: T[4]): T { return x[0] + x[3]; }
function mk(): uint64[4] { return [7, 8, 9, 10]; }
function first(x: uint64[4]): uint64 { return x[0]; }
function small(x: uint8[2]): uint8 { return x[1]; }
function nested(x: Readonly<Row[2]>): uint64 { return x[1][2]; }
function apply(f: (x: uint64[4]) => uint64, a: uint64[4]): uint64 { return f(a); }
struct Holder { arr: uint64[4]; }
function holder(h: Holder): uint64 { return h.arr[2]; }
function viaClosure(x: uint64[4], k: uint64): uint64 {
	const f = (): uint64 => x[2] + k;
	return f();
}
let sg: uint64[2] = [1, 2];
function bigSmall(x: uint64[2]): uint64 { sg[1] = 50; return x[1] + 6; }

let gh: Holder = { arr: [1, 2, 3, 4] };
function viaField(x: uint64[4]): uint64 { gh.arr[0] = 100; return x[0]; }
let gn: Row[2] = [[1, 2, 3, 4], [5, 6, 7, 8]];
function viaElement(x: Row): uint64 { gn[1][0] = 50; return x[0]; }

const out: string[] = [];
out.push(readAfterWrite(g).toString());
g = [1, 2, 3, 4];
out.push(readAfterWritePlain(g).toString());
out.push(sum<uint64>(g).toString());
out.push(first(mk()).toString());
out.push(first([5, 6, 7, 8]).toString());
const sm: uint8[2] = [3, 4];
out.push(small(sm).toString());
const n: Row[2] = [[1, 2, 3, 4], [5, 6, 7, 8]];
out.push(nested(n).toString());
out.push(first(n[1]).toString());
out.push(apply(first, g).toString());
out.push(apply((x: uint64[4]): uint64 => x[3], g).toString());
const h: Holder = { arr: g };
out.push(holder(h).toString());
out.push(first(h.arr).toString());
out.push(viaClosure(g, 10).toString());
out.push(bigSmall(sg).toString());
sg = [1, 2];
out.push(bigSmall(sg).toString());
out.push(viaField(gh.arr).toString());
out.push(viaElement(gn[1]).toString());
console.log(out.join(" "));
