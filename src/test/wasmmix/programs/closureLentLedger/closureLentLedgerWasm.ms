when (js) {
	extern function jsRepeat(n: int32, f: (i: int32) => int32): int32
		from "((n, f) => { let t = 0; for (let i = 0; i < n; i++) t += f(i); return t; })(#, #)";
}

class Cell { base: int32 = 0; }

@wasm
export function lent(n: int32): int32 {
	let total = 0;
	for (let r = 0; r < 3; r += 1) {
		const cell = new Cell();
		cell.base = r;
		total += jsRepeat(n, (i: int32): int32 => cell.base + i);
	}
	return total;
}
