// @stdout: ok 2
// @stdout: true bad 7 t
// @stdout: true silent 1 null
// @stdout: false plain Error
// @stdout: false range RangeError
// @stdout: same true code 8
import { describe, bump, CbError } from "./errorFromJsWasm";

function failWith(e: Error): int32 {
	throw e;
}

console.log(describe((x: int32): int32 => x + 1));
console.log(describe((x: int32): int32 => failWith(new CbError("bad", 7, "t"))));
console.log(describe((x: int32): int32 => failWith(new CbError("silent", 1, null))));
console.log(describe((x: int32): int32 => failWith(new Error("plain"))));
console.log(describe((x: int32): int32 => failWith(new RangeError("range"))));
const original = new CbError("again", 7, "t");
try {
	bump((x: int32): int32 => failWith(original));
} catch (e) {
	console.log(`same ${e === original} code ${original.code}`);
}
