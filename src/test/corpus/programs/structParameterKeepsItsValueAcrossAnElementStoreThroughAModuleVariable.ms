// @stdout: direct 2 | call 2 | field 1 | item 1 | shared 9
// A struct parameter keeps the value it had at the call when its routine, or a routine it calls, stores into an
// element of a value array the argument holds through the module variable it came from, even a store that frees
// nothing; a shared array the struct holds is the same array in both, so the parameter sees that store.
struct Item { x: int32; }
struct L { levels: Vec<int32>; items: Vec<Item>; shared: int32[]; }

let gl: L = { levels: [2, 3], items: [{ x: 1 }], shared: [2] };
function bump(): void { gl.levels[0] = 9; }
function direct(this l: L): int32 {
	gl.levels[0] = 7;
	return l.levels[0];
}
function viaCall(this l: L): int32 {
	bump();
	return l.levels[0];
}
function viaField(this l: L): int32 {
	gl.items[0].x = 9;
	return l.items[0].x;
}
function viaItem(this l: L): int32 {
	gl.items[0] = { x: 5 };
	return l.items[0].x;
}
function viaShared(this l: L): int32 {
	gl.shared[0] = 9;
	return l.shared[0];
}

const a = gl.direct();
gl.levels[0] = 2;
const b = gl.viaCall();
const c = gl.viaField();
gl.items[0] = { x: 1 };
const d = gl.viaItem();
console.log(`direct ${a} | call ${b} | field ${c} | item ${d} | shared ${gl.viaShared()}`);
