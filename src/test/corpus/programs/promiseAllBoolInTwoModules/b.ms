async function g(n: int32): Promise<boolean> { return n < 1; }
export async function fromB(): Promise<string> {
	const r = await Promise.all([g(0), g(2)]);
	return `${r[0]} ${r[1]} ${r.length}`;
}
