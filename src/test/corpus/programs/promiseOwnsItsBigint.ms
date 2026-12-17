// @stdout: twice 70000000000000000000 70000000000000000000
// @stdout: unread
async function big(n: int32): Promise<bigint> { await sleepAsync(1); return n > 0 ? 70000000000000000000n : 5n; }
async function maybe(n: int32): Promise<bigint | null> { await sleepAsync(1); return n > 0 ? 80000000000000000000n : null; }

async function twice(): Promise<void> {
	const held = big(1);
	const first = await held;
	const second = await held;
	console.log(`twice ${first} ${second}`);
	const open = maybe(1);
	await open;
	console.log(`${await open} ${await maybe(0) == null}`);
}

async function unread(): Promise<void> {
	const a = big(1);
	const b = maybe(1);
	await sleepAsync(5);
	console.log("unread");
}

async function joined(): Promise<void> {
	const held = big(1);
	const all = await Promise.all([held, big(0)]);
	console.log(`${all[0]} ${all[1]} ${await held}`);
	console.log(`${await Promise.race([held, sleepAsync(20).then((): bigint => 1n)])}`);
}

await twice();
await unread();
await joined();
