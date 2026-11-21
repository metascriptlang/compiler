// INVARIANT: ULTRALOCK V0, A4 (a job an actor's constructor arms runs as the actor's job, on any pool thread).
// RED MEANS: a closure the constructor hands to a timer or a promise callback reaches module state unchecked.
// GUARD-JS
// GUARD-CHECK-FAIL its constructor hands to the call at
// GUARD-CHECK-FAIL module state crosses threads only as a const value

let hits: int32 = 0;

actor Timer {
	constructor() {
		setTimeout((): void => { hits = hits + 1; }, 1); // GUARD-REFUSED
	}
	read(): int32 { return 1; }
}

actor Then {
	constructor() {
		sleepAsync(1).then((): void => { hits = hits + 1; }); // GUARD-REFUSED
	}
	read(): int32 { return 1; }
}

actor Bound {
	constructor() {
		const bump = (): void => { hits = hits + 1; }; // GUARD-REFUSED
		setInterval(bump, 5);
	}
	read(): int32 { return 1; }
}

const t = new Timer();
const p = new Then();
const b = new Bound();
console.log(`${await t.read()} ${await p.read()} ${await b.read()} ${hits}`);
