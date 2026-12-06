// @stdout: nullable class 5 5 5
// @stdout: passed on 5,5
// @stdout: field 5 5
// @stdout: nullable string sn sn
// @stdout: nullable class in a struct 5 5
// @stdout: rejected boom boom
// note: A promise of a class or null keeps its value for every await, as a promise of a class does: the first await no longer empties the future's slot. Covers three awaits in one function, the promise passed on, a promise held in a class field, a promise of string or null, and a nullable class held in a struct of the awaiting frame.

class Box { v: int32 = 5; }
struct Slot { box: Box | null; n: int32; }
class Holder { p: Promise<Box | null> | null = null; }

async function nullableBox(): Promise<Box | null> { return new Box(); }
async function nullableText(): Promise<string | null> { return "sn"; }
async function failing(): Promise<Box | null> { throw new Error("boom"); }

function show(b: Box | null): string { return b == null ? "null" : b.v.toString(); }

async function passedOn(p: Promise<Box | null>): Promise<string> {
	const a = await p;
	const b = await p;
	return show(a) + "," + show(b);
}

async function main(): Promise<void> {
	const p = nullableBox();
	const a = await p;
	const b = await p;
	const c = await p;
	console.log(`nullable class ${show(a)} ${show(b)} ${show(c)}`);

	console.log(`passed on ${await passedOn(nullableBox())}`);

	const h = new Holder();
	h.p = nullableBox();
	const f1 = await h.p!;
	const f2 = await h.p!;
	console.log(`field ${show(f1)} ${show(f2)}`);

	const t = nullableText();
	const t1 = await t;
	const t2 = await t;
	console.log(`nullable string ${t1} ${t2}`);

	const q = nullableBox();
	const s: Slot = { box: await q, n: 1 };
	const again = await q;
	console.log(`nullable class in a struct ${show(s.box)} ${show(again)}`);

	const bad = failing();
	let first = "";
	let second = "";
	try { await bad; } catch (e) { first = (e as Error).message; }
	try { await bad; } catch (e) { second = (e as Error).message; }
	console.log(`rejected ${first} ${second}`);
}

await main();
