// @stdout: before 1 | held 15 | seen 6 | spawn 7 | loop 20 | loop 21 | forOf 10 | forOf 20 | after 2
// note: a module body that awaits keeps its shared env of block locals in the state machine's frame: a closure made before an await reads the binding after it, a spawned thunk reads a module const without it, and a loop or for-of body awaits between making and calling its closure.
const lines: string[] = [];

class Node { next: Node | null = null; n: int32 = 0; }
function chain(): Node { const a = new Node(); a.next = new Node(); a.next.n = 7; return a; }
const ROOT: Readonly<Node> = chain();

async function tick(v: int32): Promise<int32> { return v; }

lines.push("before " + String(await tick(1)));

{
	let a: int32 = 4;
	const read = (): int32 => a;
	const bump = (): void => { a = a + 1; };
	bump();
	const waited = await tick(10);
	lines.push("held " + String(read() + waited));
	bump();
	lines.push("seen " + String(read()));
}

const spawned = spawn((): int32 => ROOT.next!.n);
lines.push("spawn " + String(await spawned));

for (let i: int32 = 0; i < 2; i += 1) {
	let b: int32 = 20 + i;
	const get = (): int32 => b;
	lines.push("loop " + String(get() + (await tick(0))));
}

for (const p of [tick(1), tick(2)]) {
	let c: int32 = (await p) * 10;
	const f = (): int32 => c;
	lines.push("forOf " + String(f() + (await tick(0))));
}

lines.push("after " + String(await tick(2)));
console.log(lines.join(" | "));
