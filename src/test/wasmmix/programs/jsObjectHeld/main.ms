// @columns: js, mixed
// @stdout: a 3
// @stdout: nothing kept
// @stdout: k 1 k 2
// @stdout: nothing kept
// @stdout: b0b1b2 2
// @stdout: x x null | absent nobody null
// @stdout: true false 2
// @stdout: caught [no r] 1
// @stdout: 70000
// @stdout: true true 7 false true 1
// @stdout: 42
// @stdout: z 1 true false
import { hitThrice, keep, hitKept, dropKept, lined, found, shared, refused, churn, same, crated, later } from "./jsObjectHeldWasm";

console.log(hitThrice("a"));
console.log(hitKept());
keep("k");
console.log(`${hitKept()} ${hitKept()}`);
dropKept();
console.log(hitKept());
console.log(lined(3));
console.log(`${found("x")} | ${found("none")}`);
console.log(shared());
console.log(refused("r"));
console.log(`${churn(70000)}`);
console.log(same());
console.log(`${crated(41)}`);
later("z").then((line: string): void => { console.log(line); });
