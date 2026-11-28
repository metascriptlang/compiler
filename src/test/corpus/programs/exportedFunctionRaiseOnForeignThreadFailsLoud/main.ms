// An `@exportName` function a C thread calls raises; the thread's exit reports the error and ends
// the process with status 1, as for a CFunction start routine (cFunctionRaiseOnForeignThreadFailsLoud).
// Before, the error was lost and the program printed "joined" with status 0.
//
// @skip-js: binds the C fixture thread.c, which calls MS code from a thread the runtime did not create
// @skip-raiser: the fixture's thread calls compiled code, which the Raiser's host bridge does not
// @stdout: started
// @stdout: Error: unhandled exception: seed 3 refused
// @exit: 1
@include("./thread.h")
@compile("./thread.c")

extern function corpusRunExportedOnThread(seed: int32): int32;

@exportName("corpusExportedRaise")
export function raiseOnThread(seed: int32): int32 {
	if (seed > 2) throw new Error(`seed ${seed} refused`);
	return seed;
}

console.log("started");
console.log(`joined ${corpusRunExportedOnThread(3)}`);
