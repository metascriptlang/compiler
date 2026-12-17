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

test "promiseArrayElementTypes: an array that holds promises of different types as its elements is refused" {
	const cases = [
		{ name: "a bare array literal", body: "const ps = [pa(), pb()];", says: MIXED },
		{ name: "a spread beside another type", body: "const ps = [pa()]; const r = await Promise.all([...ps, pb()]);", says: "needs elements of one promise type" },
		{ name: "a race with a void promise", body: "const r = await Promise.race([n32(), sleepAsync(1)]);", says: MIXED },
		{ name: "an array of values", body: "const ns: int32[] = [1, 2]; const r = await Promise.all(ns);", says: "needs elements of one promise type" },
		{ name: "a handle read after its join", body: "const h = spawn((): int32 => sq(3)); const r = await Promise.all([h, texts()]); const again = await h;", says: "already" },
	];
	for (const c of cases) {
		const got = outcome(c.body);
		assert got.includes(c.says), c.name + ": " + got;
	}
}

test "promiseArrayElementTypes: a list whose elements share no type resolves to a tuple, and a list of one type to an array" {
	const cases = [
		{ name: "one type", body: "const r = await Promise.all([pa(), pa()]);" },
		{ name: "spawn beside async call", body: "const r = await Promise.all([spawn((): int32 => sq(3)), n32()]);" },
		{ name: "never after", body: "const r = await Promise.all([n32(), never()]);" },
		{ name: "two class layouts", body: "const r: [CA, CB, CA] = await Promise.all([pa(), pb(), pa()]);" },
		{ name: "array beside scalar", body: "const [a, b] = await Promise.all([texts(), n32()]); const c: string[] = a;" },
		{ name: "two spawn result types", body: "const r: [string, int32] = await Promise.all([spawn((): string => mk(1)), spawn((): int32 => sq(2))]);" },
		{ name: "race of two types", body: "const r: string[] | int32 = await Promise.race([texts(), n32()]);" },
		{ name: "never first", body: "const r = await Promise.all([never(), n32()]);" },
	];
	for (const c of cases) {
		const got = outcome(c.body);
		assert got == "compiled", c.name + ": " + got;
	}
}
