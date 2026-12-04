// @columns: js, mixed
// @stdout: 42
// @stdout: shown 7
// @stdout: typed 14
// @stdout: inferred 16
// @stdout: imported 18
// @stdout: by file 20
import { jsNine } from "./jsOnlyNamedJsSideApi";
import { jsTen } from "./jsOnlyNamedJsSideDom";

when (js) {
	extern function jsSeven(): int32 from "(7)";
	extern function jsAdd(a: int32, b: int32): int32 from "(# + #)";
}

function show(): void {
	console.log(`shown ${jsSeven()}`);
}

const typed: int32 = jsSeven();
const inferred = jsAdd(7, 1);

@wasm
export function twice(x: int32): int32 {
	return x * 2;
}

console.log(`${twice(21)}`);
show();
console.log(`typed ${twice(typed)}`);
console.log(`inferred ${twice(inferred)}`);
console.log(`imported ${twice(jsNine())}`);
console.log(`by file ${twice(jsTen())}`);
