// @stdout: count 2
// @stdout: 2 3
import { hit, bump } from "./moduleStateDisjointWasm";

console.log(`${hit()} ${bump()}`);
