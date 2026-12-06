// @columns: js, mixed
// @stdout: 3
// @stdout: 14
when (js) {
	extern function jsTwice(x: int32): int32 from "((#) * 2)";
	extern function jsTwice(x: string): string from "((#) + '!')";
}

function show(): void {
	console.log(`${jsTwice(7)}`);
}

@wasm
export function add(x: int32, y: int32): int32 {
	return x + y;
}

console.log(`${add(1, 2)}`);
show();
