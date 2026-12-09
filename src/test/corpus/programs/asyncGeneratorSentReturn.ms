// @skip-js: a native JS async generator's return member is not readable through the nullable member read
// @stdout: sent then return true true
// @stdout: return first true true
async function* echo(): AsyncGenerator<int32, void, int32> {
	const a = yield 0;
	yield a;
}

async function main(): Promise<void> {
	const u = echo();
	await u.next(1);
	const closed = await u.return!();
	const after = await u.next(3);
	console.log(`sent then return ${closed.done} ${after.done}`);
	const v = echo();
	const first = await v.return!();
	const next = await v.next(2);
	console.log(`return first ${first.done} ${next.done}`);
}

main();
