// @serial
// @stdout: single=2
// @stdout: chain=4
// @stdout: stmt=1;ran;
// @stdout: overload=8
// @exit: 0
// note: a self-call of a method whose body awaits is a call of an async routine: its type is the Promise of the method's value, `await` unwraps it, down a chain whose middle method awaits too, and a non-awaited call as a statement starts the body in the caller's turn, and an overloaded method picks its overload before the call is typed (one overload awaits, one does not). Old compiler: C failed with `msFuture_int32*` assigned to `int32_t`, the Raiser overflowed at run time
actor Tape {
	n: int32 = 1;
	log: string = "";
	slow(): int32 {
		await sleepAsync(1);
		return this.n;
	}
	outer(): int32 {
		return (await this.slow()) + 1;
	}
	mid(): int32 {
		const v = await this.slow();
		await sleepAsync(1);
		return v + 1;
	}
	top(): int32 {
		return (await this.mid()) + 2;
	}
	mark(): void {
		await sleepAsync(1);
		this.log = this.log + "ran;";
	}
	pick(a: int32): int32 {
		await sleepAsync(1);
		return this.n + a;
	}
	pick(a: string): int32 {
		return this.n + a.length;
	}
	both(): int32 {
		return (await this.pick(1)) + (await this.pick("abc")) + (await this.pick(2)) - 1;
	}
	fire(): string {
		this.log = "1;";
		this.mark();
		await sleepAsync(10);
		return this.log;
	}
}

const t = new Tape();
console.log(`single=${await t.outer()}`);
console.log(`chain=${await t.top()}`);
console.log(`stmt=${await t.fire()}`);
console.log(`overload=${await t.both()}`);
