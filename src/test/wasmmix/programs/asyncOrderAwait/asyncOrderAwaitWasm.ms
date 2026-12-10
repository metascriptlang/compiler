@wasm
export async function w(): Promise<int32> {
	await Promise.resolve(0);
	console.log("w1");
	await Promise.resolve(0);
	console.log("w2");
	return 1;
}
