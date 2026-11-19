// GUARD-OS wasm
// A program that imports std/process links for WASI, a target with no process ids.
// RED MEANS std/process asks every target for a libc function WASI does not have (the process id reader).
import { platform, argv } from "std/process";

console.log(platform, argv.length);
