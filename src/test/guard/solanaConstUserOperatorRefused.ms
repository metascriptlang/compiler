// GUARD-OS solana
// GUARD-CHECK-FAIL solanaConstUserOperatorRefused.ms:15:7
// GUARD-CHECK-FAIL solanaConstUserOperatorRefused.ms:16:7
// GUARD-CHECK-FAIL solanaConstUserOperatorRefused.ms:17:7
// GUARD-CHECK-FAIL is not a compile-time constant, so the binding needs writable static storage
// A user operator that cannot run while compiling (it reads the instruction data), a
// plain function call and a generic function call each leave a Solana module const
// FREESTANDING E02.
// RED MEANS: such a const was accepted, or it lost its E02.
import { logU64, instructionData } from "std/solana";
function `/`(this a: int32, b: int32): int32 { return instructionData().length as int32; }
function twice(n: int32): int32 { return n * 2; }
function same<T>(n: T): T { return n; }
const ONE: int32 = 64;
const STEP: int32 = ONE / 8; // GUARD-REFUSED
const CALLED: int32 = twice(ONE); // GUARD-REFUSED
const GENERIC: int32 = same<int32>(ONE); // GUARD-REFUSED
function main(): void { logU64((STEP + CALLED + GENERIC) as uint64); }
main();
