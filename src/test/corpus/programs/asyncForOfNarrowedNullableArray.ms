// @stdout: flush true
// @stdout: join ab
// @stdout: sum 6
// @stdout: each 12
class Conn { outbox: uint8[][] | null; constructor() { this.outbox = null; } }
async function sendOne(b: uint8[]): Promise<int32> { await sleepAsync(1); return b.length as int32; }
async function flush(c: Conn): Promise<boolean> {
	const outbox = c.outbox;
	c.outbox = null;
	if (outbox == null) return true;
	for (const bytes of outbox) {
		if (await sendOne(bytes) != bytes.length) return false;
	}
	return true;
}
async function join(held: string[] | null): Promise<string> {
	const parts = held;
	if (parts == null) return "none";
	let out = "";
	for (const p of parts) { await sleepAsync(1); out += p; }
	return out;
}
async function sum(held: int32[] | null): Promise<int32> {
	const xs = held;
	if (xs == null) return -1;
	await sleepAsync(1);
	let n = 0;
	for (const v of xs) n += v;
	return n;
}
function* each(held: int32[] | null): Iterator<int32> {
	const xs = held;
	if (xs == null) return;
	yield 0;
	for (const v of xs) yield v * 2;
}
const c = new Conn();
c.outbox = [[1, 2], [3]];
console.log("flush", await flush(c));
console.log("join", await join(["a", "b"]));
console.log("sum", await sum([1, 2, 3]));
let doubled = 0;
for (const v of each([1, 2, 3])) doubled += v;
console.log("each", doubled);
