@wasm
export async function relay(cb: (n: int32) => Promise<int32>, n: int32): Promise<int32> {
	return (await cb(n)) + 1;
}

@wasm
export async function relayText(cb: (s: string) => Promise<string>, s: string): Promise<string> {
	return (await cb(s)) + "!";
}

@wasm
export async function relayMaybe(cb: (n: int32) => Promise<int32 | null>): Promise<string> {
	const some = await cb(4);
	const none = await cb(3);
	return `${some ?? -1} ${none ?? -1}`;
}

@wasm
export async function relayVoid(cb: () => Promise<void>): Promise<int32> {
	await cb();
	return 7;
}

@wasm
export async function relayFail(cb: (label: string) => Promise<int32>): Promise<string> {
	try {
		return `no ${await cb("x")}`;
	} catch (e) {
		return `caught ${(e as Error).message}`;
	}
}

@wasm
export async function relayBoth(cb: (n: int32) => Promise<int32>): Promise<int32> {
	const both = await Promise.all([cb(1), cb(2)]);
	return both[0] + both[1];
}
