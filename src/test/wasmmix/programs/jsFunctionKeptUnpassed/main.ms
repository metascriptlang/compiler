// @columns: js, mixed
// @ledger-balanced: Tally
// @stdout: 7
// @stdout: 9
import { unpassed, dropped } from "./jsFunctionKeptUnpassedWasm";

console.log(`${unpassed(7)}`);
console.log(`${dropped(9)}`);
