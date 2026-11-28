// @stdout: copy 2 3 | alias 1 1 1 1 | grow 1 3003 | reassign 1 2
// A callee that only writes elements through a `ref` array leaves a view argument of the same type uncopied, so an
// aliased call reads the elements it already wrote; a callee that grows or reassigns the array keeps the view's copy.
class Ctx { words: Vec<uint32> = []; shared: uint32[] = []; }

function copyWords(ref to: Vec<uint32>, at: int32, from: Readonly<Span<uint32>>, start: int32, count: int32): void {
	for (let i: int32 = 0; i < count; i++) { to[at + i] = from[start + i]; }
}
function growWords(ref to: Vec<uint32>, from: Readonly<Span<uint32>>): uint32 {
	for (let i: int32 = 0; i < 2999; i++) to.push(7);
	churn();
	return from[0];
}
function reassignWords(ref to: uint32[], from: Readonly<Span<uint32>>): uint32 {
	to = [9, 9];
	churn();
	return from[0];
}
function churn(): int32 {
	const nums: uint32[][] = [];
	for (let i = 0; i < 64; i++) nums.push([5, 5, 5, 5, 5, 5, 5, 5]);
	return nums.length;
}

let active: Ctx = new Ctx();

function copyRun(old: Ctx, first: int32, count: int32): void {
	active.words.length = count;
	copyWords(active.words, 0, old.words, first, count);
}
function aliased(): string {
	active.words = [1, 2, 3, 4];
	copyWords(active.words, 1, active.words, 0, 3);
	return `${active.words[0]} ${active.words[1]} ${active.words[2]} ${active.words[3]}`;
}
function grown(): string {
	active.words = [1, 2, 3, 4];
	const first = growWords(active.words, active.words);
	return `${first} ${active.words.length}`;
}
function reassigned(): string {
	active.shared = [1, 2, 3, 4];
	const first = reassignWords(active.shared, active.shared);
	return `${first} ${active.shared.length}`;
}

const old = new Ctx();
old.words = [1, 2, 3, 4];
copyRun(old, 1, 2);
const copied = `${active.words[0]} ${active.words[1]}`;
console.log(`copy ${copied} | alias ${aliased()} | grow ${grown()} | reassign ${reassigned()}`);
