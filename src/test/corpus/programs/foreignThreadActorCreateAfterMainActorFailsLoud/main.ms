// @exit: 7
// @xfail(san): the abort handler stops the program with _exit, which skips the exit-time ledger dump
// @stdout: main made an actor
// @stdout: aborted actor create
// @skip-js: binds the C fixture foreign.c, which creates an actor from a pthread the runtime did not create
// @skip-raiser: binds the C fixture foreign.c, whose pthread has no Raiser host bridge
@include("../foreignThreadActorCreateFailsLoud/foreign.h")
@compile("../foreignThreadActorCreateFailsLoud/abortProbe.c")
@compile("../foreignThreadActorCreateFailsLoud/foreign.c")
extern function msTestActorOnForeignThread(): int32;

actor B {
	take(v: int32): void {}
}

@exportName("foreignActorWork")
export function foreignActorWork(): int32 {
	const b = new B();
	b.take(1);
	return 0;
}

const own = new B();
own.take(0);
console.log("main made an actor");
console.log(`returned ${msTestActorOnForeignThread()}`);
