// @stdout: int32 7 live 176 length 101
// @stdout: tail 197 empty 0
// @stdout: regrown 6138 length 298
// @stdout: string cd live Cd!
function writeGrowRead(view: Readonly<Span<int32>>, xs: int32[]): int64 {
	xs[3] = 99;
	xs.push(7);
	xs[4] = 77;
	return view[0] + view[1];
}

function growThenSum(view: Readonly<Span<int32>>, xs: int32[]): int64 {
	for (let i: int32 = 0; i < 2; i += 1) xs.push(-1);
	let s: int64 = 0;
	for (let i: int32 = 0; i < view.length; i += 1) s += view[i];
	return s;
}

function growThenJoin(view: Readonly<Span<string>>, names: string[]): string {
	names[2] = "C";
	names.push("!");
	let s = "";
	for (let i: int32 = 0; i < view.length; i += 1) s += view[i];
	return s;
}

function numbers(n: int32): int32[] {
	const xs: int32[] = [];
	for (let i: int32 = 0; i < n; i += 1) xs.push(i);
	return xs;
}

function plain(): void {
	const xs = numbers(100);
	const r = writeGrowRead(xs[3..13], xs);
	console.log(`int32 ${r} live ${xs[3] + xs[4]} length ${xs.length}`);
}

function edges(): void {
	const xs = numbers(100);
	const tail = growThenSum(xs[98..100], xs);
	const empty = growThenSum(xs[5..5], xs);
	console.log(`tail ${tail} empty ${empty}`);
}

function regrown(): void {
	const xs = numbers(100);
	let total: int64 = 0;
	for (let k: int32 = 0; k < 99; k += 1) total += growThenSum(xs[k..k + 2], xs) - 2 * k + 61;
	console.log(`regrown ${total} length ${xs.length}`);
}

function strings(): void {
	const names: string[] = ["a", "b", "c", "d"];
	const r = growThenJoin(names[2..4], names);
	console.log(`string ${r} live ${names[2]}${names[3]}${names[4]}`);
}

plain();
edges();
regrown();
strings();
