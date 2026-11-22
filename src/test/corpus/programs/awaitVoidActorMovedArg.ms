// @serial
// @stdout: moved seen=300
// note: a value moved into an awaited call of a void actor method is released once, on every one of 300 calls; the argument rules of the call are those of a send (old compiler: the C build fails at the await)
interface Box { v: int32; }
actor Sink {
	seen: int32 = 0;
	take(b: Box): void {
		this.seen = this.seen + b.v;
	}
	get(): int32 {
		return this.seen;
	}
}

async function main(): Promise<void> {
	const s = new Sink();
	for (let i = 0; i < 300; i = i + 1) {
		const b: Box = { v: 1 };
		await s.take(move b);
	}
	console.log(`moved seen=${await s.get()}`);
}

await main();
