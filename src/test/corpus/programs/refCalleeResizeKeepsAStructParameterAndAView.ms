// @stdout: grow 5 | put 9 | resize 1 5000 | nested 1 5000
// A callee that grows or writes an array through its `ref` parameter, handed a field of a module variable, leaves the
// caller's struct parameter the value it had at the call; one that resizes that array through its `ref` parameter
// keeps the copy of a view of the array read beside it.
struct L { levels: Vec<int32>; }

function fill(n: int32, ref out: Vec<int32>): void { for (let i = 0; i < 1000; i++) out.push(n); }
function put(n: int32, ref out: Vec<int32>): void { out[0] = n; }
function resizeWords(ref to: Vec<uint32>, from: Readonly<Span<uint32>>): uint32 {
	to.length = 5000;
	churn();
	return from[0];
}
function churn(): int32 {
	const nums: uint32[][] = [];
	for (let i = 0; i < 64; i++) nums.push([5, 5, 5, 5, 5, 5, 5, 5]);
	return nums.length;
}

let gl: L = { levels: [2, 3] };
function grown(this l: L): int32 {
	fill(9, gl.levels);
	return l.levels[1] + (l.levels.length as int32);
}
let gp: L = { levels: [9, 3] };
function putted(this l: L): int32 {
	put(7, gp.levels);
	return l.levels[0];
}
class Ctx { words: Vec<uint32> = []; }
let active: Ctx = new Ctx();
function resized(): string {
	active.words = [1, 2, 3, 4];
	const first = resizeWords(active.words, active.words);
	return `${first} ${active.words.length}`;
}
function resizeThrough(ref to: Vec<uint32>, from: Readonly<Span<uint32>>): uint32 {
	return resizeWords(to, from);
}
function nested(): string {
	active.words = [1, 2, 3, 4];
	const first = resizeThrough(active.words, active.words);
	return `${first} ${active.words.length}`;
}

console.log(`grow ${gl.grown()} | put ${gp.putted()} | resize ${resized()} | nested ${nested()}`);
