// @stdout: array 6
// @stdout: iterator 3,4
// @stdout: counter 1,2,3 closed=0
// @stdout: break 1,2 closed=1
// @stdout: throw boom closed=2
// @stdout: source failed: next
// @stdout: element failed: bad
// @stdout: nested 11,12,21,22
// @stdout: labelled 11,21 closed=5
let closes = 0;

async function value(n: int32): Promise<int32> {
	return n;
}

async function rejects(n: int32): Promise<int32> {
	throw new Error("bad" + n);
}

class Counter {
	limit: int32;
	failAt: int32;
	constructor(limit: int32, failAt: int32 = 0) {
		this.limit = limit;
		this.failAt = failAt;
	}
	[Symbol.asyncIterator](): AsyncIterator<int32> {
		let i = 0;
		const limit = this.limit;
		const failAt = this.failAt;
		return {
			next: async (): Promise<IteratorResult<int32>> => {
				i += 1;
				if (i == failAt) throw new Error("next");
				if (i > limit) return { value: 0, done: true };
				return { value: i, done: false };
			},
			return: async (): Promise<IteratorResult<int32>> => {
				closes += 1;
				return { value: 0, done: true };
			},
		};
	}
}

function* promised(): Generator<Promise<int32>> {
	yield value(3);
	yield value(4);
}

async function main(): Promise<void> {
	let sum = 0;
	for await (const n of [value(1), value(2), value(3)]) sum += n;
	console.log(`array ${sum}`);

	const fromIterator: string[] = [];
	for await (const n of promised()) fromIterator.push(`${n}`);
	console.log(`iterator ${fromIterator.join(",")}`);

	const seen: string[] = [];
	for await (const n of new Counter(3)) seen.push(`${n}`);
	console.log(`counter ${seen.join(",")} closed=${closes}`);

	const early: string[] = [];
	for await (const n of new Counter(5)) {
		early.push(`${n}`);
		if (n == 2) break;
	}
	console.log(`break ${early.join(",")} closed=${closes}`);

	try {
		for await (const n of new Counter(5)) {
			if (n == 2) throw new Error("boom");
		}
	} catch (e) {
		console.log(`throw ${(e as Error).message} closed=${closes}`);
	}

	try {
		for await (const n of new Counter(5, 2)) sum += n;
	} catch (e) {
		console.log(`source failed: ${(e as Error).message}`);
	}

	try {
		for await (const n of [value(1), rejects(7)]) sum += n;
	} catch (e) {
		console.log(`element failed: ${(e as Error).message.slice(0, 3)}`);
	}

	const grid: string[] = [];
	for await (const a of new Counter(2)) {
		for await (const b of new Counter(2)) grid.push(`${a}${b}`);
	}
	console.log(`nested ${grid.join(",")}`);

	const picked: string[] = [];
	outer: for await (const a of new Counter(3)) {
		for await (const b of new Counter(3)) {
			if (b == 2) continue outer;
			picked.push(`${a}${b}`);
			if (a == 2) break outer;
		}
	}
	console.log(`labelled ${picked.join(",")} closed=${closes}`);
}

main();
