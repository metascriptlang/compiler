// @skip-js: `extern let` binds a C symbol; the JS backend has no C linkage
// @stdout: 5|6
// @exit: 0
// note: an extern variable names a program's exported variable; both are one object, so a write through the definition is read through the extern.

@exportName("exportedCounter")
let counter: int32 = 5;

extern let exportedCounter: int32;

function main(): void {
	const before = exportedCounter;
	counter += 1;
	console.log(`${before}|${exportedCounter}`);
}
main();
