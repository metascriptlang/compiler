async function f(n: int32): Promise<boolean> { return n > 1; }
export async function fromA(): Promise<string> {
	const r = await Promise.all([f(0), f(2), f(5)]);
	return `${r[0]} ${r[1]} ${r[2]}`;
}
