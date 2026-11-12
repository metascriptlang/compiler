// @stdout: c a,b,c|true 2|1 2|9 3
// note: a std mutator whose receiver is `this ref arr: Vec<T>` (pop, shift) called on a T[] a call returns mutates the heap array that call returned, as in TS, because the receiver passes the array's payload. Before, the checker refused it: "'pop' receiver: ref parameter requires a variable, not an expression".
class Cell {
	n: number;
	constructor(n: number) { this.n = n; }
}
const flags: boolean[] = [true, false, true];
const cells: Cell[] = [new Cell(1), new Cell(2), new Cell(3)];
const nums: number[] = [7, 8, 9];
function flagsOf(): boolean[] { return flags; }
function cellsOf(): Cell[] { return cells; }

const csv = "a,b,c";
const last = csv.split(",").pop();
const lastFlag = flagsOf().pop();
const firstCell = cellsOf().shift();
const copyLast = nums.slice(0).pop();
console.log(`${last} ${csv.split(",").join(",")}|${lastFlag} ${flags.length}|${firstCell.n} ${cells.length}|${copyLast} ${nums.length}`);
