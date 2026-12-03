// @columns: js, mixed
// @stdout: helper 3
// @stdout: start
// @stdout: 42
// @stdout: js 7
// @stdout: block 14
// @stdout: loop 0
// @stdout: loop 1
// @stdout: tried 7
// @stdout: end
import { factor } from "./topLevelJsOnlyHelper";

when (js) {
	extern function jsSeven(): int32 from "(7)";
	extern function jsLabel(n: int32): string from "('js ' + #)";
}

@wasm
export function twice(x: int32): int32 {
	return x * factor();
}

console.log("start");
console.log(`${twice(21)}`);
console.log(jsLabel(jsSeven()));
{
	const n = jsSeven();
	console.log(`block ${twice(n)}`);
}
for (let i = 0; i < jsSeven() - 5; i += 1) console.log(`loop ${i}`);
try {
	console.log(`tried ${jsSeven()}`);
} catch (e) {
	console.log(e.message);
}
if (jsSeven() > 0) console.log("end");
