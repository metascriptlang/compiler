// A generic actor instance obeys the crossing rules of its own type arguments
//
// INVARIANT (ULTRALOCK V0, V2): the actor checks run on each concrete instance, so an instance whose
//   type argument is a mutable class cannot reply with, or be built from, a reference the actor keeps.
//
// WHAT IT CATCHES: Box<Cell> replying with its Cell field, while Box<int32> from the same declaration
//   beside it compiles (an unmarked line): the rules judge each instance, not the declaration.
//
// RED MEANS: the Box<Cell> instance compiled.
//
// GUARD-JS
// GUARD-CHECK-FAIL the reply of 'get' may cross to the caller while the actor still reaches it
// GUARD-CHECK-FAIL fire-and-forget actor call would share a plain reference across threads

class Cell { n: int32 = 0; }

actor Box<T> {
	v: T;
	constructor(v: T) { this.v = v; }
	get(): T { return this.v; } // GUARD-REFUSED
}

async function main(): Promise<void> {
	const c = new Box<Cell>(new Cell()); // GUARD-REFUSED
	console.log((await c.get()).n);
	const n = new Box<int32>(1);
	console.log(await n.get());
}
await main();
