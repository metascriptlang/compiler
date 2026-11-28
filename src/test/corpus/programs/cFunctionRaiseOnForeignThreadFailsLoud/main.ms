// A function C runs as a thread's start routine raises; nothing on that thread reads the error
// flag, so the thread's exit reports the error and ends the process with status 1, as an
// unhandled error at the end of the main thread does. Before, the error was lost: the thread
// ended, the join returned and the program went on to print "joined" with status 0.
//
// @skip-js: binds the C fixture thread.c, which starts a thread the runtime did not create
// @skip-raiser: the fixture's thread calls compiled code, which the Raiser's host bridge does not
// @stdout: started
// @stdout: Error: unhandled exception: lost on the thread
// @exit: 1
@include("./thread.h")
@compile("./thread.c")

extern function corpusRunOnThread(start: CFunction<(arg: Ptr<void> | null) => Ptr<void> | null>, arg: Ptr<void> | null): int32;

function work(arg: Ptr<void> | null): Ptr<void> | null {
	throw new Error("lost on the thread");
}

console.log("started");
console.log(`joined ${corpusRunOnThread(work, null)}`);
