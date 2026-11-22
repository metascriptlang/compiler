// @exit: 7
// @stdout: aborted actor create
// @serial
// @skip-raiser: the Raiser runs spawn inline
// @skip-js: JS runs every task on the one thread, so no wait blocks a worker; the program also binds a C fixture
// note: every worker awaits a promise that the main thread resolves once that task's child has run, so the children sit queued behind the waiting workers and run on spare threads; the first child creates an actor on its spare, which owns no scheduler and aborts by name.
import { cpuCount } from "std/os";

@include("../foreignThreadActorCreateFailsLoud/foreign.h")
@compile("../foreignThreadActorCreateFailsLoud/foreign.c")
extern function msTestExpectActorAbort(onSpare: int32): void;

actor B {
	take(v: int32): void {}
}

function makeActor(): int32 {
	const b = new B();
	b.take(1);
	return 5;
}

let resolvers: ((v: int32) => void)[] = [];

function fan(i: int32, n: int32): int32 {
	if (i == n) {
		for (const res of resolvers) spawn(() => makeActor()).then((v: int32): void => res(v));
		resolvers = [];
		return 0;
	}
	const gate = new Promise<int32>((res) => { resolvers.push(res); });
	const h = spawn(() => await gate);
	const rest = fan(i + 1, n);
	return rest + await h;
}

msTestExpectActorAbort(1);
console.log(`unreachable ${fan(0, cpuCount() + 2)}`);
