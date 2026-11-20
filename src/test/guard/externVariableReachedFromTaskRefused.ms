// A module-level `extern let` or `extern var` a task reaches through a callee is refused
//
// INVARIANT (ULTRALOCK V0; NIM-REF CK-186): an extern variable is module state, as every
//   module-level variable is, imported from C or not. It crosses threads only when it is
//   `@threadLocal`, the accepted neighbour corpus threadLocalExternLetIsItsThreadsErrno pins.
//
// WHAT IT CATCHES: the state measured 2026-11-20 on f4731dcbe68, where the same read and write
//   through a function passed `msc check` and only a module-level `let` was refused.
//
// RED MEANS: two tasks write one C global with no lock, or read it while main writes it.
//
// GUARD-CHECK-FAIL calls 'bump'
// GUARD-CHECK-FAIL calls 'bumpDeep'
// GUARD-CHECK-FAIL calls 'lastCode'
// GUARD-CHECK-FAIL uses module-level 'guardCounter'
// GUARD-CHECK-FAIL uses module-level 'guardCode'
// GUARD-CHECK-FAIL module state crosses threads only as a const value

extern let guardCounter: int32;
extern var guardCode: int32;

function bump(): int32 {
	guardCounter += 1;
	return guardCounter;
}
function bumpDeep(): int32 {
	return bump();
}
function lastCode(): int32 {
	return guardCode;
}

async function main(): Promise<void> {
	const a = spawn(() => bump()); // GUARD-REFUSED
	const b = spawn(() => bumpDeep()); // GUARD-REFUSED
	const c = spawn(() => lastCode()); // GUARD-REFUSED
	console.log((await a) + (await b) + (await c));
}

await main();
