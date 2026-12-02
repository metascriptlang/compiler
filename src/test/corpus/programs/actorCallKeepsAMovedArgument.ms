// @stdout: pushed 7
// @stdout: pushed twice 7
// @stdout: assigned 7
// @stdout: array 1
// @stdout: kept 7 total 4 destroyed=0
// @stdout: cleared destroyed=4
// @exit: 0
// @skip-js: onDestroy runs where the DRC runs; JS has no destructors
// @xfail(raiser): prints 'cleared destroyed=0' where C prints 'cleared destroyed=4'
// note: an actor method that keeps a `move`d argument of an awaited CALL (push into a field array, assign a field) owns the count it stores. The impl's parameter used to be inferred `sink` because the body consumes it, so the impl released the count the call lends and the reply returned it a second time: the kept cell was freed while the actor still held it (a segfault or a type-mismatch on the next read). Values that can form a cycle take the other path (the lend's return registers a cycle root on the sender's thread): not covered here.

let destroyed: int32 = 0;

class Tally {
	onDestroy() { destroyed += 1; }
}

interface Plain { name: string; n: int64; tally: Tally; }

actor Keeper {
	plains: Plain[] = [];
	one: Plain | null = null;
	batches: Plain[][] = [];

	push(spec: Plain): int64 { this.plains.push(spec); return spec.n; }
	pushTwice(spec: Plain): int64 { this.plains.push(spec); this.plains.push(spec); return spec.n; }
	assign(spec: Plain): int64 { this.one = spec; return spec.n; }
	keepBatch(batch: Plain[]): int64 { this.batches.push(batch); return batch.length; }
	read(): int64 { return this.plains.length + this.batches.length; }
	readKept(): int64 { const one = this.one; return one != null ? one.n : -1; }
	clear(): int64 { this.plains = []; this.one = null; this.batches = []; return 0; }
}

const seven: int64 = 7;
function plain(): Plain { return { name: "p", n: seven, tally: new Tally() }; }

async function main(): Promise<void> {
	const k = new Keeper();
	const a = plain();
	console.log(`pushed ${await k.push(move a)}`);
	const b = plain();
	console.log(`pushed twice ${await k.pushTwice(move b)}`);
	const c = plain();
	console.log(`assigned ${await k.assign(move c)}`);
	const f: Plain[] = [plain()];
	console.log(`array ${await k.keepBatch(move f)}`);
	console.log(`kept ${await k.readKept()} total ${await k.read()} destroyed=${destroyed}`);
	await k.clear();
	console.log(`cleared destroyed=${destroyed}`);
}

await main();
