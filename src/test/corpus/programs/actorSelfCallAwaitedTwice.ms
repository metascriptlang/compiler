// @serial
// @stdout: twice=5
// @stdout: void=1;ran;ran;
// @exit: 0
// note: a self-call of an awaiting method releases its future once per call: the same value-returning method awaited twice in one expression, and a void awaiting method awaited twice, leave no future behind
actor Cell {
	n: int32 = 1;
	log: string = "";
	slow(): int32 {
		await sleepAsync(1);
		return this.n;
	}
	mark(): void {
		await sleepAsync(1);
		this.log = this.log + "ran;";
	}
	twice(): int32 {
		return (await this.slow()) + (await this.slow()) + 3;
	}
	voids(): string {
		this.log = "1;";
		await this.mark();
		await this.mark();
		return this.log;
	}
}

const c = new Cell();
console.log(`twice=${await c.twice()}`);
console.log(`void=${await c.voids()}`);
