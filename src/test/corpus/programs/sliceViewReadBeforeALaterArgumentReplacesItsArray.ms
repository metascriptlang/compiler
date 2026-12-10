// @stdout: slice 2:90 7,8,9 | varSlice 2:90 7,8,9 | viaRefVarSlice 2:90 7,8,9 | words 2:W x,y,z | readonlySlice 2:2 7,8,9 | readonlyVarSlice 2:2 7,8,9 | readonlyViaRefVarSlice 2:2 7,8,9
let nums: int32[] = [1, 2, 3];
let words: string[] = ["a", "b", "c"];

function churn(): int32 {
	const spare: int32[][] = [];
	for (let i = 0; i < 64; i++) spare.push([0, 0, 0, 0, 0, 0, 0, 0]);
	return spare.length;
}

function replaceNums(): int32 { nums = [7, 8, 9]; churn(); return 0; }
function replaceWords(): int32 { words = ["x", "y", "z"]; churn(); return 0; }

function put(view: Span<int32>, n: int32): string { view[0] = 90; return `${view.length}:${view[0]}`; }
function putWord(view: Span<string>, n: int32): string { view[0] = "W"; return `${view.length}:${view[0]}`; }
function look(view: Readonly<Span<int32>>, n: int32): string { return `${view.length}:${view[0]}`; }

function reset(): void {
	nums = [1, 2, 3];
	words = ["a", "b", "c"];
}

function slice(): string { reset(); const got = put(nums[1..3], replaceNums()); return `${got} ${nums.join(",")}`; }
function varSlice(): string { reset(); const from = 1; const got = put(nums[from..3], replaceNums()); return `${got} ${nums.join(",")}`; }
function viaRefVarSliceOf(ref a: int32[], from: int32): string { return put(a[from..3], replaceNums()); }
function viaRefVarSlice(): string { reset(); const got = viaRefVarSliceOf(nums, 1); return `${got} ${nums.join(",")}`; }
function wordsSlice(): string { reset(); const got = putWord(words[1..3], replaceWords()); return `${got} ${words.join(",")}`; }
function readonlySlice(): string { reset(); const got = look(nums[1..3], replaceNums()); return `${got} ${nums.join(",")}`; }
function readonlyVarSlice(): string { reset(); const from = 1; const got = look(nums[from..3], replaceNums()); return `${got} ${nums.join(",")}`; }
function readonlyViaRefVarSliceOf(ref a: int32[], from: int32): string { return look(a[from..3], replaceNums()); }
function readonlyViaRefVarSlice(): string { reset(); const got = readonlyViaRefVarSliceOf(nums, 1); return `${got} ${nums.join(",")}`; }

console.log(`slice ${slice()} | varSlice ${varSlice()} | viaRefVarSlice ${viaRefVarSlice()} | words ${wordsSlice()} | readonlySlice ${readonlySlice()} | readonlyVarSlice ${readonlyVarSlice()} | readonlyViaRefVarSlice ${readonlyViaRefVarSlice()}`);
