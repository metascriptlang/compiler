// An actor constructor takes a closure like a method does: Sendable, and checked for module state
//
// INVARIANT (ULTRALOCK V0): a closure handed to an actor constructor crosses to the actor, so a plain
//   function type is refused with the message-argument message, and a Sendable<F> closure that writes a
//   module `let` is refused with the module-state message. A Sendable closure over its own const
//   captures still constructs.
//
// RED MEANS: a constructor argument is no longer classified as a message argument. Old output
//   (host msc 97e4f6ca592, C and JS): `fn to ctor 1 1`, the actor ran `hits = hits + 1` on its own thread.
//   Proven red 2026-11-22: with the `checkActorArgSendable` call for an actor `new` disabled in
//   src/checker/callResolve.ms, [drc] and [js] fail with "line 37 is marked GUARD-REFUSED but the build
//   reports no error there" and the missing "closures may capture mutable state" diagnostic. Line 38 keeps
//   its refusal, which comes from the Sendable-closure module-state rule, not the crossing check.
//
// GUARD-JS
// GUARD-CHECK-FAIL closures may capture mutable state; take a Sendable<F> instead
// GUARD-CHECK-FAIL a Sendable function may run on another thread, but it uses module-level 'hits'

import { stop, ExitReason } from "std/actor";

let hits: int32 = 0;

actor Runner {
	private f: () => void;
	constructor(f: () => void) { this.f = f; }
	run(): int32 { this.f(); return 1; }
}

actor SendableRunner {
	private f: Sendable<() => void>;
	constructor(f: Sendable<() => void>) { this.f = f; }
	run(): int32 { this.f(); return 1; }
}

actor OwnRunner {
	private f: Sendable<() => int32>;
	constructor(f: Sendable<() => int32>) { this.f = f; }
	run(): int32 { return this.f(); }
}

const r = new Runner((): void => { hits = hits + 1; }); // GUARD-REFUSED
const s = new SendableRunner((): void => { hits = hits + 1; }); // GUARD-REFUSED
const k = 41;
const o = new OwnRunner((): int32 => k + 1);
stop(r.pid, ExitReason.Normal);
stop(s.pid, ExitReason.Normal);
stop(o.pid, ExitReason.Normal);
