// C hands msSetActorExitHook a NULL hook, as the pre-port C accepted, and the program still
// drains its pending work and exits 0: the exported function takes `CFunction<() => void> | null`.
//
// @skip-js: binds a C fixture; the JS backend has no C linkage
// @skip-raiser: the fixture calls the runtime's C entry point, which the Raiser's host bridge does not
// @stdout: cleared
// @stdout: tick
// @exit: 0
@include("./hook.h")
@compile("./hook.c")

extern function corpusClearActorExitHook(): void;

corpusClearActorExitHook();
console.log("cleared");
setTimeout(() => console.log("tick"), 5);
