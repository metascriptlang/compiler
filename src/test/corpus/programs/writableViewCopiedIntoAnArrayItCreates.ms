// @stdout: 2 | 3 0 1 2 | 2 9 | 1 a
struct Tag { n: int32; name: string; }

function copied(xs: Span<int32>): int32 {
	const c: int32[] = [...xs];
	return c.length;
}

function prefixed(xs: Span<int32>): string {
	const c: int32[] = [0, ...xs];
	return `${c.length} ${c.join(" ")}`;
}

function pushed(xs: Span<int32>): string {
	let c: int32[] = [];
	for (const x of xs) c.push(x);
	xs[0] = 9;
	return `${c.length} ${xs[0]}`;
}

function tags(xs: Span<Tag>): string {
	const c: Tag[] = [...xs];
	return `${c.length} ${c[0].name}`;
}

function main(): void {
	let xs: int32[] = [1, 2];
	let ts: Tag[] = [{ n: 1, name: "a" }];
	console.log(`${copied(xs)} | ${prefixed(xs)} | ${pushed(xs)} | ${tags(ts)}`);
}
main();
