// @columns: js, mixed
// @stdout: 3
// @stdout: 7
when (js) {
	extern class Bag {}
	extern function jsBag(): Bag from "({ hits: 7 })";
	extern function jsHits(b: Bag): int32 from "(#).hits";
}

function show(): void {
	console.log(`${jsHits(jsBag())}`);
}

@wasm
export function add(x: int32, y: int32): int32 {
	return x + y;
}

console.log(`${add(1, 2)}`);
show();
