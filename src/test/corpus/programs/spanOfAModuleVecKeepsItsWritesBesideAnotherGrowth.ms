// @stdout: global 6 field 6 struct 6 | kept 1 1
// A Span of a module Vec, or of a field of a module object, keeps the callee's writes when the callee grows
// another array of the same element type; a view whose own array the callee grows stays kept.
let boxSlots: Vec<int32> = new Array(6);
let log: int32[] = [];
class Face {
	box: Vec<int32> = new Array(6);
	slots: Vec<int32> = [];
}
struct Grid { cells: Vec<int32>; }
const face = new Face();
let grid: Grid = { cells: new Array(6) };

function fill(box: Span<int32>): void {
	log.push(1);
	face.slots.push(2);
	for (let k = 0; k < 6; k++) box[k] = k + 1;
}

function churn(): int32 {
	const nums: int32[][] = [];
	for (let i = 0; i < 64; i++) nums.push([9, 9, 9, 9, 9, 9, 9, 9]);
	return nums.length;
}
let grown: Vec<int32> = [1, 2, 3];
function growThenRead(v: Readonly<Span<int32>>): int32 {
	for (let i: int32 = 0; i < 3000; i += 1) grown.push(i);
	churn();
	return v[0];
}
function growFieldThenRead(v: Readonly<Span<int32>>): int32 {
	for (let i: int32 = 0; i < 3000; i += 1) face.slots.push(i);
	churn();
	return v[0];
}

fill(boxSlots);
fill(face.box);
fill(grid.cells);
const r1 = growThenRead(grown);
face.slots = [1];
const r2 = growFieldThenRead(face.slots);
console.log(`global ${boxSlots[5]} field ${face.box[5]} struct ${grid.cells[5]} | kept ${r1} ${r2}`);
