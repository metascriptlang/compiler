// @stdout: counter is a count or absent true
// @stdout: counter does not go back true
// @skip-js: the counter is a C symbol exported by std/core/performance, which the JS std does not declare
// @skip-raiser: the Raiser has no C symbols
import { cpuInstructions } from "std/core/performance";

const first = cpuInstructions();
let sum = 0;
for (let i = 0; i < 2000000; i += 1) sum += i % 7;
const second = cpuInstructions();
console.log(`counter is a count or absent ${(first >= 0 || first == -1) && (second >= 0 || second == -1)}`);
console.log(`counter does not go back ${first == -1 || second >= first}`);
if (sum < 0) console.log("unreachable");
