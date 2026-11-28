// @stdout: 3 1 | written 2
// A routine that fills its own local Vec through a `ref` callee keeps its struct parameter uncopied on JS;
// one whose callee pushes into the caller's struct through a module variable still reads its own copy.
struct L { levels: Vec<int32>; }
function fill(n: int32, ref out: Vec<int32>): void { out.push(n); }
function slots(this l: L, n: int32): Vec<int32> {
	let out: Vec<int32> = new Array(0);
	fill(l.levels[n], out);
	return out;
}
function plain(this l: L, n: int32): int32 { return l.levels[n]; }
let gl: L = { levels: [2, 3] };
function written(this l: L): int32 {
	fill(9, gl.levels);
	return l.levels.length as int32;
}
const l: L = { levels: [2, 3] };
console.log(`${l.plain(1)} ${l.slots(1).length} | written ${gl.written()}`);
