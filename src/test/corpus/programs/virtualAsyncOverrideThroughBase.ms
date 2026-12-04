// @stdout: 1 20 300
// note: an async override awaited through a call on the base type resolves to the override's value, for the base, a derived and a derived-of-derived class. Same output on every lane.
class Task {
	async run(n: int32): Promise<int32> { return n; }
}
class Twice extends Task {
	async run(n: int32): Promise<int32> { return n * 2; }
}
class Hundred extends Twice {
	async run(n: int32): Promise<int32> { return n * 100; }
}
async function viaBase(t: Task, n: int32): Promise<int32> {
	return await t.run(n);
}
async function main(): Promise<void> {
	const a = await viaBase(new Task(), 1);
	const b = await viaBase(new Twice(), 10);
	const c = await viaBase(new Hundred(), 3);
	console.log(a, b, c);
}
main();
