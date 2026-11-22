// @stdout: build
// @stdout: destroyed 1
// @stdout: awaiter resumed
// @stdout: build
// @stdout: destroyed 2
// @stdout: thrown
// @stdout: awaiter resumed
// @skip-js
// @exit: 0
// note: a local of an async function that lives across an await is destroyed when the function completes, before its awaiter resumes, as a synchronous callee's local is destroyed before its caller continues; the same holds when the function throws (ULTRALOCK V3, V6)
let destroyed = 0;
class Res {
	n: int32 = 1;
	onDestroy(): void { destroyed += 1; console.log(`destroyed ${destroyed}`); }
}
async function work(fail: boolean): Promise<int32> {
	const r = new Res();
	console.log("build");
	await Promise.resolve(0);
	if (fail) throw new Error("boom");
	return r.n;
}
async function main(): Promise<void> {
	await work(false);
	console.log("awaiter resumed");
	try { await work(true); } catch (e) { console.log("thrown"); }
	console.log("awaiter resumed");
}
await main();
