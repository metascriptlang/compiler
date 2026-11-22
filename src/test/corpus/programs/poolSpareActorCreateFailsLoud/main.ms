// @exit: 7
// @stdout: aborted actor create
// @serial
// @skip-raiser: the Raiser runs spawn inline
// @skip-windows: on d87 the spare path hangs (300 s cell timeout) or crashes with 0xC0000005 before the named abort, 3 runs; unexplained, see the lane report
// @skip-js: JS runs every task on the one thread, so no wait blocks a worker; the program also binds a C fixture
// note: every worker awaits a promise that the main thread resolves once that task's child has run, so the children sit queued behind the waiting workers and run on spare threads; one child creates an actor on its spare (the rest return, so one abort writes the stderr the fixture reads), which owns no scheduler and aborts by name.
import { cpuCount } from "std/os";

@include("../foreignThreadActorCreateFailsLoud/abortProbe.h")
@compile("../foreignThreadActorCreateFailsLoud/abortProbe.c")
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
		spawn(() => makeActor()).then((v: int32): void => resolvers[0](v));
		for (let k = 1; k < resolvers.length; k++) {
			const res = resolvers[k];
			spawn(() => 5 as int32).then((v: int32): void => res(v));
		}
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
