// @stdout: 5 | 9 | 9 3 0 | 67 | 9,2
function append(out: int32[], n: int32): void {
	for (let i = 0; i < n; i++) out.push(i);
}

function made(n: int32): int32[] {
	const out: int32[] = [];
	append(out, n);
	return out;
}

function filled(xs: int32[]): int32 {
	append(xs, 64);
	return 9;
}

function count(view: Readonly<Span<int32>>, more: Readonly<Span<int32>>): int32 { return (view.length + more.length) as int32; }
function look(view: Readonly<Span<int32>>, n: int32): string { return `${view[0]} ${view.length} ${n}`; }
function put(view: Span<int32>, n: int32): void { view[0] = n; }
function lookBeside(view: Readonly<Span<int32>>, later: () => int32): string { return look(view, later()); }

function main(): void {
	const nums: int32[] = [1, 2, 3];
	const both = count(nums, made(2));
	put(nums, filled([7]));
	const beside = lookBeside(nums, (): int32 => { filled(nums); return 0; });
	console.log(`${both} | ${nums[0]} | ${beside} | ${nums.length} | ${nums[0]},${nums[1]}`);
}
main();
