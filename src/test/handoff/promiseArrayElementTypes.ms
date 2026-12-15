import { compileToCWithStd } from "../helpers";

const PRELUDE = `
class CA { v: int32; constructor(v: int32) { this.v = v; } }
class CB { v: float64; constructor(v: float64) { this.v = v; } }
async function pa(): Promise<CA> { await sleepAsync(1); return new CA(7); }
async function pb(): Promise<CB> { await sleepAsync(1); return new CB(0.5); }
async function texts(): Promise<string[]> { await sleepAsync(1); return ["a"]; }
async function n32(): Promise<int32> { await sleepAsync(1); return 1; }
async function n64(): Promise<int64> { await sleepAsync(1); return 2; }
async function never(): Promise<never> { await sleepAsync(1); throw new Error("x"); }
function sq(n: int32): int32 { return n * n; }
function mk(n: int32): string { return n.toString(); }
`;
const MIXED = "this array holds promises of";

function outcome(body: string): string {
	const result = compileToCWithStd(PRELUDE + "async function f(): Promise<void> {\n" + body + "\n}\n");
	return result.ok ? "compiled" : result.error;
}

test "promiseArrayElementTypes: an array of promises of different types is refused, because the join would read each as the first" {
	const cases = [
		{ name: "two class layouts", body: "const r = await Promise.all([pa(), pb(), pa()]);" },
		{ name: "array beside scalar", body: "const r = await Promise.all([texts(), n32()]);" },
		{ name: "two spawn result types", body: "const r = await Promise.all([spawn((): string => mk(1)), spawn((): int32 => sq(2))]);" },
		{ name: "int32 beside int64", body: "const r = await Promise.all([n32(), n64()]);" },
		{ name: "a bare array literal", body: "const ps = [pa(), pb()];" },
	];
	for (const c of cases) {
		const got = outcome(c.body);
		assert got.includes(MIXED), c.name + ": " + got;
	}
}

test "promiseArrayElementTypes: promises of one type, a spawn beside an async call, and a never promise still join" {
	const cases = [
		{ name: "one type", body: "const r = await Promise.all([pa(), pa()]);" },
		{ name: "spawn beside async call", body: "const r = await Promise.all([spawn((): int32 => sq(3)), n32()]);" },
		{ name: "never after", body: "const r = await Promise.all([n32(), never()]);" },
		{ name: "never first", body: "const r = await Promise.all([never(), n32()]);" },
	];
	for (const c of cases) {
		const got = outcome(c.body);
		assert got == "compiled", c.name + ": " + got;
	}
}
