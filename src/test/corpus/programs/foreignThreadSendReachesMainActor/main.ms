// @stdout: foreign sent
// @stdout: got 7
// @skip-js: binds the C fixture foreign.c, which sends from a pthread the runtime did not create
// @skip-raiser: binds the C fixture foreign.c, whose pthread has no Raiser host bridge
import { sleepAsync } from "std/core/promise";

@include("../foreignThreadActorCreateFailsLoud/foreign.h")
@compile("../foreignThreadActorCreateFailsLoud/foreign.c")
extern function msTestSendOnForeignThread(): int32;

actor B {
	take(v: int32): void {
		console.log(`got ${v}`);
	}
}

const own = new B();

@exportName("foreignSendWork")
export function foreignSendWork(): int32 {
	own.take(7);
	return 0;
}

msTestSendOnForeignThread();
console.log("foreign sent");
await sleepAsync(20);
