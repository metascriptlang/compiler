// @skip-js: a sync function awaits here, which the JS backend refuses (no blocking wait on JS); the program pins the native sync-context await inside an actor
// @stdout: then 4
// @stdout: catch 5
// @stdout: finally 6
// @stdout: then value 12
// @stdout: then flat 13
// @stdout: catch value 14
// @stdout: finally void 15
// @stdout: then of all 9
// @stdout: all of then 11
// @stdout: view 5 size 4099
// @serial
// note: a sync-context await inside an actor method returns when what it awaits is a `.then`, `.catch` or `.finally`
// of a call into another actor, in both lowerings (a void callback attaches to the input, a value or promise callback
// is an async method), and when that output is an input of Promise.all or its input is one. The output waits on its
// input, and the job that runs the callback settles the output, so the visit's wait runs it (ULTRALOCK T3). Box's
// own timer is no such job: it stays queued until the visit ends, so the view of its items stays valid.

actor Owner {
	count: int32 = 0;
	add(n: int32): int32 {
		this.count += n;
		return n;
	}
	fail(): int32 { throw new Error("no"); }
}

async function viaAsync(owner: Readonly<Owner>, n: int32): Promise<int32> {
	return await owner.add(n);
}

async function viaVoid(owner: Readonly<Owner>, n: int32): Promise<void> {
	await owner.add(n);
}

function thenVoid(owner: Readonly<Owner>): int32 {
	let got: int32 = 0;
	await owner.add(4).then((v: int32): void => { got = v; });
	return got;
}

function catchVoid(owner: Readonly<Owner>): int32 {
	let got: int32 = 0;
	await owner.fail().catch((e: Error): void => { got = 5; });
	return got;
}

function finallyValue(owner: Readonly<Owner>): int32 {
	return await owner.add(6).finally((): void => {});
}

function thenValue(owner: Readonly<Owner>): int32 {
	return await owner.add(4).then((v: int32): int32 => v + 8);
}

function thenFlat(owner: Readonly<Owner>): int32 {
	return await owner.add(4).then((v: int32): Promise<int32> => viaAsync(owner, v + 9));
}

function catchValue(owner: Readonly<Owner>): int32 {
	return await owner.fail().catch((e: Error): int32 => 14);
}

function finallyVoid(owner: Readonly<Owner>): int32 {
	let got: int32 = 0;
	await viaVoid(owner, 1).finally((): void => { got = 15; });
	return got;
}

function thenOfAll(owner: Readonly<Owner>): int32 {
	let got: int32 = 0;
	await Promise.all([owner.add(4), owner.add(5)]).then((v: int32[]): void => { got = v[0] + v[1]; });
	return got;
}

function allOfThen(owner: Readonly<Owner>): int32 {
	let got: int32 = 0;
	await Promise.all([owner.add(10).then((v: int32): void => { got += v; }), viaAsync(owner, 1).then((v: int32): void => { got += v; })]);
	return got;
}

actor Handler {
	owner: Owner;
	constructor(owner: Owner) { this.owner = owner; }
	thenVoid(): int32 { return thenVoid(this.owner); }
	catchVoid(): int32 { return catchVoid(this.owner); }
	finallyValue(): int32 { return finallyValue(this.owner); }
	thenValue(): int32 { return thenValue(this.owner); }
	thenFlat(): int32 { return thenFlat(this.owner); }
	catchValue(): int32 { return catchValue(this.owner); }
	finallyVoid(): int32 { return finallyVoid(this.owner); }
	thenOfAll(): int32 { return thenOfAll(this.owner); }
	allOfThen(): int32 { return allOfThen(this.owner); }
}

actor Box {
	owner: Owner;
	items: int32[] = [1, 2, 3];
	constructor(owner: Owner) { this.owner = owner; }
	run(): int32 {
		setTimeout((): void => { for (let i = 0; i < 4096; i += 1) this.items.push(i); }, 0);
		const v: Readonly<Span<int32>> = this.items;
		const got = thenVoid(this.owner);
		return v[0] + v[2] + got - 3;
	}
	size(): int32 { return this.items.length; }
}

async function main(): Promise<void> {
	const owner = new Owner();
	const h = new Handler(owner);
	console.log("then", await h.thenVoid());
	console.log("catch", await h.catchVoid());
	console.log("finally", await h.finallyValue());
	console.log("then value", await h.thenValue());
	console.log("then flat", await h.thenFlat());
	console.log("catch value", await h.catchValue());
	console.log("finally void", await h.finallyVoid());
	console.log("then of all", await h.thenOfAll());
	console.log("all of then", await h.allOfThen());
	const box = new Box(owner);
	console.log("view", await box.run(), "size", await box.size());
}
await main();
