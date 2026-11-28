// @stdout: one 2 one
// @stdout: 7 three
// @exit: 0
struct Cell { v: int32 | string; n: int32; }

function text(c: Cell): string {
	const v = c.v;
	return typeof v === "string" ? v : v.toString();
}

function run(): void {
	const cells: Cell[] = [];
	cells.push({ v: ["o", "ne"].join(""), n: 1 });
	cells.push({ v: 2, n: 2 });
	let kept = cells[0];
	const copy = kept;
	kept = cells[1];
	console.log(text(copy), text(kept), text(cells[0]));
	let moved: Cell = { v: 7, n: 3 };
	const taken = move moved;
	const last: Cell = { v: ["th", "ree"].join(""), n: 4 };
	console.log(text(taken), text(last));
}
run();
