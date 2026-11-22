// An `extern const` whose type holds counted memory, reached from a task, is refused as a module const of that type is
//
// INVARIANT (ULTRALOCK V0; NIM-REF CK-186): `extern const` is module state; a task reads it as C's
//   promise only when its type holds no counted memory (corpus externConstReadFromTask pins that
//   side); a counted type follows the rule a module `const` of that type follows.
//
// WHAT IT CATCHES: a C `extern const` string array read on two threads while the code that fills
//   it counts references from one.
//
// RED MEANS: a task reads a counted value through a C constant with no count taken for it.
//
// GUARD-CHECK-FAIL calls 'names'
// GUARD-CHECK-FAIL uses module-level 'guardNames'

extern const guardNames: string[];

function names(): int32 {
	return guardNames.length;
}

async function main(): Promise<void> {
	const a = spawn(() => names()); // GUARD-REFUSED
	console.log(await a);
}
await main();
