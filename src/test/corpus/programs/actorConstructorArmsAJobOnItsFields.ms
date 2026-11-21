// @stdout: sum 6
// @exit: 0
// note: a closure an actor's constructor hands to a call is checked as the actor's job (guard actorConstructorArmedJobReachRefused); one that touches only the actor's fields or the constructor's locals still compiles and runs

function each(xs: int32[], f: (x: int32) => void): void {
	for (const x of xs) f(x);
}

actor Ticker {
	sum: int32 = 0;
	ticks: int32 = 0;
	constructor() {
		let local = 0;
		each([1, 2, 3], (x: int32): void => { local = local + x; });
		this.sum = local;
		setTimeout((): void => { this.ticks = this.ticks + 1; }, 1);
	}
	read(): string { return `sum ${this.sum}`; }
}

const k = new Ticker();
console.log(await k.read());
