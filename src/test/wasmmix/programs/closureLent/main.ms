// @columns: js, mixed
// @stdout: 10
// @stdout: 50000000000
// @stdout: false true 2
// @stdout: <3:abc>|<4:abc!>
// @stdout: got 5 null
// @stdout: 300 null
// @stdout: 120
// @stdout: 1206
// @stdout: 26
// @stdout: 0
// @stdout: js caught boom 1
// @stdout: wasm caught deep é✓
// @stdout: outer reached JS
// @stdout: 10
import {
	sumTo,
	folded,
	flags,
	texts,
	maybes,
	wides,
	fact,
	mixed,
	both,
	never,
	caughtInJs,
	caughtInWasm,
	explode,
} from "./closureLentWasm";

console.log(`${sumTo(5)}`);
console.log(`${folded(5)}`);
console.log(flags());
console.log(texts("abc"));
console.log(maybes());
console.log(wides());
console.log(`${fact(5)}`);
console.log(`${mixed(4)}`);
console.log(`${both()}`);
console.log(`${never()}`);
console.log(caughtInJs());
console.log(caughtInWasm());
try {
	explode();
} catch (e) {
	console.log(`${e.message} reached JS`);
}
console.log(`${sumTo(5)}`);
