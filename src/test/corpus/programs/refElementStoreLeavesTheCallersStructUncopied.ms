// @stdout: 7 2 | row 2 | written 2
// An element store a routine makes through its `ref` parameter writes the caller's argument only: a reader that
// fills its own local through such a callee leaves the struct it reads uncopied, and a struct parameter still
// keeps its value when the store lands in the module variable it came from.
struct B { levels: Vec<int32>; }
struct L { bidi: B; }

function fill(levels: Readonly<Span<int32>>, ref out: Vec<int32>): void {
	for (let k = 0; k < (levels.length as int32); k++) { out.push(levels[k]); }
	if ((levels.length as int32) > 0) { out[0] = 7; }
}
function slots(this l: L, first: int32, end: int32): Vec<int32> {
	let out: Vec<int32> = new Array(0);
	fill(l.bidi.levels[first..end], out);
	return out;
}
function rowEnd(this l: L, row: int32): int32 {
	return slots(l, 0, row).length as int32;
}
class Shaped { layout: L = { bidi: { levels: [2, 3, 5] } }; }
const shaped = new Shaped();
function rows(): int32 {
	let total: int32 = 0;
	for (let li: int32 = 0; li < 2; li++) { total += shaped.layout.rowEnd(li + 1) - li; }
	return total;
}

let gl: L = { bidi: { levels: [2, 3] } };
function written(this l: L): int32 {
	fill(gl.bidi.levels[0..1], gl.bidi.levels);
	return l.bidi.levels[0];
}

const l: L = { bidi: { levels: [2, 3, 5] } };
console.log(`${l.slots(0, 2)[0]} ${l.bidi.levels[0]} | row ${rows()} | written ${gl.written()}`);
