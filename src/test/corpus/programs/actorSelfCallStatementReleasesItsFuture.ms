// @serial
// @stdout: void=1;ran;
// @stdout: value=7
// @exit: 0
// note: a self-call of an awaiting method used as a statement starts the body in the caller's turn and its future is released by the caller, for a void method and for one with a value. Old compiler: the call was typed void, so the future the body routine returns was never destroyed (SAN ledger msFuture alloc one above destroy)
actor Tape {
	n: int32 = 1;
	log: string = "";
	mark(): void {
		await sleepAsync(1);
		this.log = this.log + "ran;";
	}
	bump(): int32 {
		await sleepAsync(1);
		this.n = this.n + 6;
		return this.n;
	}
	fire(): string {
		this.log = "1;";
		this.mark();
		await sleepAsync(10);
		return this.log;
	}
	fireValue(): int32 {
		this.bump();
		await sleepAsync(10);
		return this.n;
	}
}

const t = new Tape();
console.log(`void=${await t.fire()}`);
console.log(`value=${await t.fireValue()}`);
