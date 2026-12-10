@wasm
export async function a(): Promise<void> {
	await Promise.resolve(0);
	console.log("a1");
	await Promise.resolve(0);
	console.log("a2");
}

@wasm
export async function b(): Promise<void> {
	await Promise.resolve(0);
	console.log("b1");
	await Promise.resolve(0);
	console.log("b2");
}
