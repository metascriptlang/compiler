// @stdout: Second 2 true
// @stdout: First 1 true
import { swap, same, First, Second } from "./errorMessageCollisionWasm";

const first = new First("boom", 1);

function failFirst(x: int32): int32 {
	throw first;
}

try {
	swap(failFirst);
} catch (e) {
	console.log(`${e instanceof Second ? "Second" : e instanceof First ? "First" : "other"} ${(e as Second).n} ${e !== first}`);
}

try {
	same(failFirst);
} catch (e) {
	console.log(`${e instanceof Second ? "Second" : e instanceof First ? "First" : "other"} ${(e as First).n} ${e === first}`);
}
