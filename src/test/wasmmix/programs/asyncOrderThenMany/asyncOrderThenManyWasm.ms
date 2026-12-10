@wasm
export function a(): void {
	Promise.resolve(0).then(() => { console.log("a1"); }).then(() => { console.log("a2"); }).then(() => { console.log("a3"); });
}

@wasm
export function b(): void {
	Promise.resolve(0).then(() => { console.log("b1"); }).then(() => { console.log("b2"); }).then(() => { console.log("b3"); });
}

@wasm
export function c(): void {
	Promise.resolve(0).then(() => { console.log("c1"); }).then(() => { console.log("c2"); }).then(() => { console.log("c3"); });
}
