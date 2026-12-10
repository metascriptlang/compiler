// @stdout: whole 3:90 7,8,9 | readonly 3:1 7,8,9 | slice 2:2 7,8,9 | words 3:W x,y,z | viaRef 3:90 7,8,9 | elem 90 7,8,9 | elemWord W x,y,z | elemViaRef 90 7,8,9 | byValue 3:1 7,8,9 | byValueWords 3:a x,y,z | refString old new | unrelated 3:90 90,2,3 x,y,z
let nums: int32[] = [1, 2, 3];
let words: string[] = ["a", "b", "c"];
let text = "old";

function churn(): int32 {
	const spare: int32[][] = [];
	for (let i = 0; i < 64; i++) spare.push([0, 0, 0, 0, 0, 0, 0, 0]);
	return spare.length;
}

function replaceNums(): int32 { nums = [7, 8, 9]; churn(); return 0; }
function replaceWords(): int32 { words = ["x", "y", "z"]; churn(); return 0; }
function replaceText(): int32 { text = "new"; churn(); return 0; }

function put(view: Span<int32>, n: int32): string { view[0] = 90; return `${view.length}:${view[0]}`; }
function look(view: Readonly<Span<int32>>, n: int32): string { return `${view.length}:${view[0]}`; }
function putWord(view: Span<string>, n: int32): string { view[0] = "W"; return `${view.length}:${view[0]}`; }
function setNum(ref slot: int32, n: int32): string { slot = 90; return `${slot}`; }
function setWord(ref slot: string, n: int32): string { slot = "W"; return slot; }
function valueOf(array: int32[], n: int32): string { return `${array.length}:${array[0]}`; }
function valueOfWords(array: string[], n: int32): string { return `${array.length}:${array[0]}`; }
function textOf(value: string, n: int32): string { return value; }

function reset(): void {
	nums = [1, 2, 3];
	words = ["a", "b", "c"];
	text = "old";
}

function whole(): string { reset(); const got = put(nums, replaceNums()); return `${got} ${nums.join(",")}`; }
function readonly(): string { reset(); const got = look(nums, replaceNums()); return `${got} ${nums.join(",")}`; }
function slice(): string { reset(); const got = look(nums[1..3], replaceNums()); return `${got} ${nums.join(",")}`; }
function wordsView(): string { reset(); const got = putWord(words, replaceWords()); return `${got} ${words.join(",")}`; }
function viaRefView(ref a: int32[]): string { return put(a, replaceNums()); }
function viaRef(): string { reset(); const got = viaRefView(nums); return `${got} ${nums.join(",")}`; }
function elem(): string { reset(); const got = setNum(nums[0], replaceNums()); return `${got} ${nums.join(",")}`; }
function elemWord(): string { reset(); const got = setWord(words[0], replaceWords()); return `${got} ${words.join(",")}`; }
function elemViaRefOf(ref a: int32[]): string { return setNum(a[0], replaceNums()); }
function elemViaRef(): string { reset(); const got = elemViaRefOf(nums); return `${got} ${nums.join(",")}`; }
function byValueOf(ref a: int32[]): string { return valueOf(a, replaceNums()); }
function byValue(): string { reset(); const got = byValueOf(nums); return `${got} ${nums.join(",")}`; }
function byValueWordsOf(ref a: string[]): string { return valueOfWords(a, replaceWords()); }
function byValueWords(): string { reset(); const got = byValueWordsOf(words); return `${got} ${words.join(",")}`; }
function refStringOf(ref s: string): string { return textOf(s, replaceText()); }
function refString(): string { reset(); const got = refStringOf(text); return `${got} ${text}`; }
function unrelated(): string { reset(); const got = put(nums, replaceWords()); return `${got} ${nums.join(",")} ${words.join(",")}`; }

console.log(`whole ${whole()} | readonly ${readonly()} | slice ${slice()} | words ${wordsView()} | viaRef ${viaRef()} | elem ${elem()} | elemWord ${elemWord()} | elemViaRef ${elemViaRef()} | byValue ${byValue()} | byValueWords ${byValueWords()} | refString ${refString()} | unrelated ${unrelated()}`);
