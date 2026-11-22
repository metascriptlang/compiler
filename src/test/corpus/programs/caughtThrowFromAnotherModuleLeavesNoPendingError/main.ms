// @stdout: bare -1 -1
// @stdout: named boom a|boom b
// @stdout: after 20 30
// @stdout: exit 0
// @exit: 0
// A throw caught in another module, by a bare `catch` and by a named one, leaves no pending error: the next call and process.exit run clean, and a number-literal conversion still passes an in-set value.
import { boom, safe, pick } from "./lib";

console.log("bare", safe("a"), safe("b"));

const seen: string[] = [];
for (const tag of ["a", "b"]) {
	try {
		boom(tag);
	} catch (e) {
		seen.push((e as Error).message);
	}
}
console.log("named", seen.join("|"));
console.log("after", pick(20), pick(30));
console.log("exit 0");
process.exit(0);
