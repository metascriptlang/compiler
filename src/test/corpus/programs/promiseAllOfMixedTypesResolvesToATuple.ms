class Small { v: int32; constructor(v: int32) { this.v = v; } }
class Large { v: float64; w: string; constructor(v: float64) { this.v = v; this.w = `w${v}`; } }
class Tree { kids: Tree[] = []; up: Tree | null = null; n: int32 = 0; }

async function small(): Promise<Small> { await sleepAsync(2); return new Small(7); }
async function large(): Promise<Large> { await sleepAsync(1); return new Large(0.5); }
async function texts(): Promise<string[]> { await sleepAsync(1); return ["a", "b"]; }
async function word(): Promise<string> { await sleepAsync(1); return "word" + "s"; }
async function narrow(): Promise<int32> { await sleepAsync(1); return 11; }
async function wide(): Promise<int64> { await sleepAsync(2); return 12; }
async function maybe(n: int32): Promise<Small | null> { await sleepAsync(1); return n > 0 ? new Small(n) : null; }
async function nothing(): Promise<void> { await sleepAsync(1); }
async function fails(): Promise<int32> { await sleepAsync(1); throw new Error("first"); }
async function failsLate(): Promise<string> { await sleepAsync(5); throw new Error("second"); }
async function grow(n: int32): Promise<Tree> {
	await sleepAsync(1);
	const root = new Tree();
	const kid = new Tree();
	kid.up = root;
	kid.n = n;
	root.kids.push(kid);
	return root;
}

const r = await Promise.all([small(), large(), small()]);
console.log(`${r[0].v},${r[1].v},${r[2].v},${r.length},${r[1].w}`);
const [list, count] = await Promise.all([texts(), narrow()]);
console.log(`${list.join("")},${count}`);
const [a, b, c, d] = await Promise.all([narrow(), wide(), maybe(0), word()]);
console.log(`${a},${b},${c == null},${d}`);
const [value, text] = await Promise.all([9, word()]);
console.log(`${value},${text}`);
const values = await Promise.all([1, 2]);
console.log(`${values[0] + values[1]},${values.length}`);
const [none, some] = await Promise.all([Promise.resolve(null), small()]);
console.log(`${none == null},${some.v}`);
const waited = await Promise.all([nothing(), narrow()]);
console.log(`${waited[1]},${waited.length}`);
const [done, after] = await Promise.all([sleepAsync(1), word()]);
console.log(after);

async function held(): Promise<int32> {
	let sum = 0;
	for (let i = 0; i < 4; i += 1) {
		const join = Promise.all([grow(i), texts(), maybe(i)]);
		const [tree, names, found] = await join;
		const again = await join;
		sum += tree.kids[0].n + names.length + (found != null ? found.v : 0) + again[0].kids[0].n;
	}
	return sum;
}
console.log(await held());

async function heldTuples(): Promise<void> {
	const plain: [int32, int32] = [3, 4];
	const a = await Promise.all(plain);
	const b = await Promise.all(plain);
	console.log(`${a[0]} ${b[1]}`);
	const held: [Promise<string>, int32] = [word(), 5];
	const c = await Promise.all(held);
	const d = await Promise.all(held);
	console.log(`${c[0]} ${c[1]} ${d[0]}`);
	const text: [string, int32] = ["x" + plain[0].toString(), 5];
	const e = await Promise.all(text);
	console.log(`${e[0]} ${text[0]}`);
}
await heldTuples();

async function returned(): Promise<[Small, string]> { return Promise.all([small(), word()]); }
const back = await returned();
console.log(`${back[0].v},${back[1]}`);

try {
	await Promise.all([failsLate(), fails(), texts()]);
} catch (e) {
	console.log(e.message);
}
await sleepAsync(10);
Promise.all([small(), word()]);
console.log("end");
