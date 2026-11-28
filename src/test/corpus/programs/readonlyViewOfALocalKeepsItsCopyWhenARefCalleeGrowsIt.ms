// @stdout: grow 1 3003 | resize 1 5000 | nested 1 5000 | alias 1 1 1 1
// A read-only view of a local array that the same call passes by `ref` to a callee that grows or resizes it reads
// the array as it was at the call; a callee that only writes elements leaves the view on the array itself.
function growWords(ref to: Vec<uint32>, from: Readonly<Span<uint32>>): uint32 {
	for (let i: int32 = 0; i < 2999; i++) to.push(7);
	churn();
	return from[0];
}
function resizeWords(ref to: Vec<uint32>, from: Readonly<Span<uint32>>): uint32 {
	to.length = 5000;
	churn();
	return from[0];
}
function resizeThrough(ref to: Vec<uint32>, from: Readonly<Span<uint32>>): uint32 {
	return resizeWords(to, from);
}
function copyWords(ref to: Vec<uint32>, at: int32, from: Readonly<Span<uint32>>, start: int32, count: int32): void {
	for (let i: int32 = 0; i < count; i++) { to[at + i] = from[start + i]; }
}
function churn(): int32 {
	const nums: uint32[][] = [];
	for (let i = 0; i < 64; i++) nums.push([5, 5, 5, 5, 5, 5, 5, 5]);
	return nums.length;
}

function grown(): string {
	let words: Vec<uint32> = [1, 2, 3, 4];
	const first = growWords(words, words);
	return `${first} ${words.length}`;
}
function resized(): string {
	let words: Vec<uint32> = [1, 2, 3, 4];
	const first = resizeWords(words, words);
	return `${first} ${words.length}`;
}
function nested(): string {
	let words: Vec<uint32> = [1, 2, 3, 4];
	const first = resizeThrough(words, words);
	return `${first} ${words.length}`;
}
function aliased(): string {
	let words: Vec<uint32> = [1, 2, 3, 4];
	copyWords(words, 1, words, 0, 3);
	return `${words[0]} ${words[1]} ${words[2]} ${words[3]}`;
}

console.log(`grow ${grown()} | resize ${resized()} | nested ${nested()} | alias ${aliased()}`);
