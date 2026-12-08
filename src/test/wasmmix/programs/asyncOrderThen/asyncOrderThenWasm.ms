@wasm
export function w(): void {
	Promise.resolve(0).then(() => { console.log("w1"); }).then(() => { console.log("w2"); });
}
