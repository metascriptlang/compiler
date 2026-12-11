// @stdout: readonly 3:1 7,8,9 | slice 2:2 7,8,9 | viaRef 3:1 7,8,9
let nums: int32[] = [1, 2, 3];

function churn(): int32 {
	const spare: int32[][] = [];
	for (let i = 0; i < 64; i++) spare.push([0, 0, 0, 0, 0, 0, 0, 0]);
	return spare.length;
}

function replaceNums(): int32 { nums = [7, 8, 9]; churn(); return 0; }
function look(view: Readonly<Span<int32>>, n: int32): string { return `${view.length}:${view[0]}`; }
function lookViaRef(ref a: int32[]): string { return look(a, replaceNums()); }

function readonly(): string { nums = [1, 2, 3]; const got = look(nums, replaceNums()); return `${got} ${nums.join(",")}`; }
function slice(): string { nums = [1, 2, 3]; const got = look(nums[1..3], replaceNums()); return `${got} ${nums.join(",")}`; }
function viaRef(): string { nums = [1, 2, 3]; const got = lookViaRef(nums); return `${got} ${nums.join(",")}`; }

console.log(`readonly ${readonly()} | slice ${slice()} | viaRef ${viaRef()}`);
