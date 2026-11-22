// INVARIANT: ULTRALOCK M11. A foreign thread that registered its own exit destructor before its
//   first allocation sees ours run first; an allocation that destructor then makes acquires a
//   region again, and that region is released when the thread ends.
// RED MEANS: the exit release was not registered again after it had run, so a region acquired by
//   a later exit-time allocation stays with a dead thread and each such thread costs a region.
@compile("./fixtures/foreignThreadExitLateAlloc.c", "-O2");
@include("./fixtures/foreignThreadExitLateAlloc.h");

extern function msForeignThreadExitLateAlloc(): int32;

const status = msForeignThreadExitLateAlloc();
if (status == 2) {
	console.log("GUARD-SKIP the macOS thread-exit terminator is the only branch this probe reaches");
} else if (status != 0) {
	throw new Error("a late exit-time allocation left its region unreleased");
} else {
	console.log("GUARD-OK");
}
