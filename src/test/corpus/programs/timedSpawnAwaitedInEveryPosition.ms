// @skip-raiser
// @stdout: decl 25
// @stdout: assign 25
// @stdout: assign after await 25
// @stdout: return 25
// @stdout: return after await 25
// @stdout: all assigned 9 16
// @exit: 0
// note: an awaited spawn with a timeout waits with its deadline in every position an async function
// can hold it: a declaration, an assignment, either one after another await, a return, and a
// Promise.all of timed spawns assigned to an existing variable.

function square(n: int32): int32 { return n * n; }
async function tick(): Promise<void> { await sleepAsync(1); }

async function decl(): Promise<int32> { const r = await spawn((): int32 => square(5), { timeout: 5000 }); return r; }
async function assign(): Promise<int32> { let r: int32 = 0; r = await spawn((): int32 => square(5), { timeout: 5000 }); return r; }
async function assignAfterAwait(): Promise<int32> { let r: int32 = 0; await tick(); r = await spawn((): int32 => square(5), { timeout: 5000 }); return r; }
async function ret(): Promise<int32> { return await spawn((): int32 => square(5), { timeout: 5000 }); }
async function retAfterAwait(): Promise<int32> { await tick(); return await spawn((): int32 => square(5), { timeout: 5000 }); }
async function allAssigned(): Promise<string> {
	let rs: int32[] = [];
	rs = await Promise.all([spawn((): int32 => square(3), { timeout: 5000 }), spawn((): int32 => square(4), { timeout: 5000 })]);
	return `${rs[0]} ${rs[1]}`;
}

console.log(`decl ${await decl()}`);
console.log(`assign ${await assign()}`);
console.log(`assign after await ${await assignAfterAwait()}`);
console.log(`return ${await ret()}`);
console.log(`return after await ${await retAfterAwait()}`);
console.log(`all assigned ${await allAssigned()}`);
