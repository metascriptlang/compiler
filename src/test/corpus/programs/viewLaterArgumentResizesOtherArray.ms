// @stdout: look 10 | put 9 | 9,2 | 127
let nums: int32[] = [1, 2];
let words: string[] = ["a"];

function growWords(xs: string[]): int32 {
	for (let i = 0; i < 63; i++) xs.push("w");
	return 9;
}

function look(view: Readonly<Span<int32>>, n: int32): string { return `look ${view[0] + n}`; }
function put(view: Span<int32>, n: int32): string { view[0] = n; return `put ${view[0]}`; }

const first = look(nums, growWords(words));
const second = put(nums, growWords(words));
console.log(`${first} | ${second} | ${nums.join(",")} | ${words.length}`);
