when (js) {
	extern function jsGate(): Promise<int32> from "(globalThis.jpGate = new Promise((r) => { globalThis.jpOpen = r; }))";
}

@wasm
export async function w(): Promise<void> {
	const v = await jsGate();
	console.log(`w${v}`);
	await Promise.resolve(0);
	console.log("w-after");
}
