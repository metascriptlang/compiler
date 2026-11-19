// GUARD-OS wasm
// GUARD-CHECK-FAIL Module 'std/process' has no export 'pid'
// WASI gives a program no process id, so std/process has no pid there and naming it is refused at check time.
// RED MEANS pid became a number on WASI that is the id of no process, or the refusal moved to the linker.
import { pid } from "std/process"; // GUARD-REFUSED

console.log(pid);
