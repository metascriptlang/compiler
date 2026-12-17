// @stdout: return 2
// @stdout: returnAfterAwait 2
// @stdout: returnInCatch 2
// @stdout: break 2
// @stdout: continue 3 f0 c f1
// @stdout: labeled 2
// @stdout: quiet 1 f
// @stdout: nested 5 in out
// @stdout: generator 1 2
// @exit: 0
// note: a return, break or continue leaving through a finally that holds no await runs that finally
// inside the try around it, so what the finally throws reaches that try's catch.

let log = "";
function late(): void { throw new Error("late"); }
async function tick(): Promise<void> {}

async function returned(): Promise<int32> {
	try { await tick(); try { return 1; } finally { late(); } } catch (e) { return 2; }
}

async function returnedAfterAwait(): Promise<int32> {
	await tick();
	try { try { return 1; } finally { late(); } } catch (e) { await tick(); return 2; }
}

async function returnedInCatch(): Promise<int32> {
	try { await tick(); try { late(); } catch (e) { return 1; } finally { late(); } } catch (e) { return 2; }
	return 3;
}

async function broken(): Promise<int32> {
	while (true) { try { await tick(); try { break; } finally { late(); } } catch (e) { return 2; } }
	return 3;
}

async function continued(): Promise<int32> {
	for (let i: int32 = 0; i < 2; i += 1) {
		try { await tick(); try { continue; } finally { log += ` f${i}`; if (i == 0) late(); } } catch (e) { log += " c"; }
	}
	return 3;
}

async function labeled(): Promise<int32> {
	outer: while (true) {
		while (true) { try { await tick(); try { break outer; } finally { late(); } } catch (e) { return 2; } }
	}
	return 3;
}

async function quiet(): Promise<int32> {
	try { await tick(); try { return 1; } finally { log += " f"; } } catch (e) { return 2; }
}

async function nested(): Promise<int32> {
	while (true) {
		try { await tick(); try { try { break; } finally { log += " in"; } } finally { log += " out"; late(); } } catch (e) { return 5; }
	}
	return 3;
}

function* stepped(): Generator<int32> {
	while (true) { try { yield 1; try { break; } finally { late(); } } catch (e) { yield 2; return; } }
	yield 3;
}

function taken(): string { const s = log; log = ""; return s; }

console.log(`return ${await returned()}`);
console.log(`returnAfterAwait ${await returnedAfterAwait()}`);
console.log(`returnInCatch ${await returnedInCatch()}`);
console.log(`break ${await broken()}`);
const c = await continued();
console.log(`continue ${c}${taken()}`);
console.log(`labeled ${await labeled()}`);
const q = await quiet();
console.log(`quiet ${q}${taken()}`);
const n = await nested();
console.log(`nested ${n}${taken()}`);
let seen = "";
for (const x of stepped()) seen += ` ${x}`;
console.log(`generator${seen}`);
