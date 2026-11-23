// @serial
// @stdout: first ok
// @stdout: second ok
// @exit: 1
// note: two void actor methods sent without a reply, each throwing after its first await, are each an orphan error: the actor keeps serving, the sender sees nothing, and both are reported when the program ends with exit 1 (ULTRALOCK A5)
actor Bad {
	n: int32 = 0;
	boomOne(): void {
		await sleepAsync(5);
		throw new Error("one");
	}
	boomTwo(): void {
		await sleepAsync(5);
		throw new Error("two");
	}
	get(): int32 {
		return this.n;
	}
}

const b = new Bad();
b.boomOne();
b.boomTwo();
console.log(`first ${(await b.get()) == 0 ? "ok" : "bad"}`);
await sleepAsync(30);
console.log(`second ${(await b.get()) == 0 ? "ok" : "bad"}`);
