// @columns: js, mixed
// @stdout: 5
// @stdout: true false
// @stdout: 6 201 2 10000000000 2 -1 42
// @stdout: caught [bad label]
// @stdout: threw bad é✓
// @stdout: 4
// @stdout: ok
// @stdout: 100 caught late
// @stdout: 8
// @stdout: 42|É✓AB||2
// @stdout: bb none 2 -1
import {
	measure,
	whole,
	describe,
	recover,
	uncaught,
	note,
	mapped,
	summed,
	titled,
	found,
} from "./jsImportCallWasm";

console.log(`${measure(3, 4)}`);
console.log(`${whole(2)} ${whole(2.5)}`);
console.log(describe("é✓", 3));
console.log(recover("label"));
try {
	console.log(`${uncaught("é✓")}`);
} catch (e) {
	console.log(`threw ${e.message}`);
}
console.log(`${note("ab")}`);
console.log(recover("") == "caught [bad ]" ? "ok" : "lost");
let late = "returned";
try {
	mapped(1, (x: int32): int32 => {
		throw new Error("late");
	});
} catch (e) {
	late = `caught ${e.message}`;
}
console.log(`${mapped(60, (x: int32): int32 => x * 2)} ${late}`);
console.log(`${summed(4)}`);
console.log(titled(42, "é✓ab"));
console.log(found("abbc"));
