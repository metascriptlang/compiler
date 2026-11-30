// Parity program — Iterator<T>.toItems() drains a generator into a T[] on
// every backend, for an int, a string and a union element type.
//
// @stdout: 3:6|3:c|3:2:b
// @exit: 0

function* ints(n: int32): Iterator<int32> {
	for (let i: int32 = 0; i < n; i++) { yield i * 3; }
}

function* strs(): Iterator<string> {
	yield "a";
	yield "b";
	yield "c";
}

function* mixed(): Iterator<int32 | string> {
	yield 1;
	yield 2;
	yield "b";
}

const a = ints(3).toItems();
const b = strs().toItems();
const c = mixed().toItems();
console.log(String(a.length) + ":" + String(a[2]) + "|" + String(b.length) + ":" + b[2] + "|" + String(c.length) + ":" + String(c[1]) + ":" + String(c[2]));
