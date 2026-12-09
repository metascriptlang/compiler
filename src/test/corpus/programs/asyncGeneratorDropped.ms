// @stdout: first 1
// @stdout: dropped
async function* endless(): AsyncGenerator<int32> {
	let i = 1;
	while (true) {
		yield i;
		i += 1;
	}
}

async function main(): Promise<void> {
	const it = endless();
	const first = await it.next();
	console.log(`first ${first.value}`);
	console.log("dropped");
}

main();
