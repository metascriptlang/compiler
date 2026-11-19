// @stdout: 41
// @stdout: -3
// @stdout: threw é
import { evaluate } from "./callbackWasm";

console.log(`${evaluate(20, (x: int32): int32 => x * 2)}`);
console.log(`${evaluate(1, (x: int32): int32 => evaluate(x, (y: int32): int32 => y - 6))}`);
try {
	evaluate(1, (x: int32): int32 => {
		throw new Error("é");
	});
} catch (e) {
	console.log(`threw ${e.message}`);
}
