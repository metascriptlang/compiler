// @stdout: 21 k2
import { tripled } from "./closureGlobalBothHalvesWasm";
import { show } from "./closureGlobalBothHalvesHelper";

console.log(`${tripled(7)} ${show(2)}`);
