// @stdout: void call caught late [sync fin]|void call no await caught late [sync fin]|awaited void caught late [task fin]|plain done [sync fin]
async function tick(): Promise<void> { await sleepAsync(1); }
let log = "";
function voidSync(): void { log += "sync "; }
async function voidTask(): Promise<void> { await tick(); log += "task "; }
function late(): void { throw new Error("late"); }

async function afterAwait(): Promise<void> { await tick(); try { return voidSync(); } finally { log += "fin"; late(); } }
async function noAwait(): Promise<void> { try { return voidSync(); } finally { log += "fin"; late(); } }
async function awaited(): Promise<void> { try { return await voidTask(); } finally { log += "fin"; late(); } }
async function plain(): Promise<void> { await tick(); try { return voidSync(); } finally { log += "fin"; } }

async function show(label: string, p: Promise<void>): Promise<string> {
	let out = "";
	try { await p; out = `${label} done [${log}]`; } catch (e) { out = `${label} caught ${(e as Error).message} [${log}]`; }
	log = "";
	return out;
}

const a = await show("void call", afterAwait());
const b = await show("void call no await", noAwait());
const c = await show("awaited void", awaited());
const d = await show("plain", plain());
console.log([a, b, c, d].join("|"));
