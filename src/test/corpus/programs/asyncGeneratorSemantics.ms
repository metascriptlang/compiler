// @stdout: values 1,2,3 order=a1,y1,a2,y2,a3,y3
// @stdout: break 1,2 closed=1
// @stdout: throw 1 then boom
// @stdout: rejected await 1 then no
// @stdout: queued 1,2,3 done=true
// @stdout: after finish true
// @stdout: empty 0
// @stdout: strings a,b
// @stdout: delegate 0,1,2,9
// @stdout: delegate break closed=1,1
// @stdout: delegate throw 0 then boom
const order: string[] = [];
const closed: string[] = [];

async function value(n: int32): Promise<int32> {
	return n;
}

async function failing(): Promise<int32> {
	throw new Error("no");
}

async function* counted(limit: int32): AsyncGenerator<int32> {
	for (let i = 1; i <= limit; i += 1) {
		order.push(`a${i}`);
		const v = await value(i);
		yield v;
		order.push(`y${i}`);
	}
}

async function* closing(): AsyncGenerator<int32> {
	try {
		yield 1;
		yield 2;
		yield 3;
	} finally {
		await value(0);
		closed.push("1");
	}
}

async function* throwing(): AsyncGenerator<int32> {
	yield 1;
	throw new Error("boom");
}

async function* rejecting(): AsyncGenerator<int32> {
	yield await value(1);
	yield await failing();
}

async function* nothing(): AsyncGenerator<int32> {
	if (order.length < 0) yield 1;
}

async function* words(): AsyncGenerator<string> {
	yield "a";
	yield "b";
}

async function* delegating(): AsyncGenerator<int32> {
	yield 0;
	yield* counted(2);
	yield 9;
}

async function* wrapped(): AsyncGenerator<int32> {
	yield* closing();
}

async function* wrappedThrow(): AsyncGenerator<int32> {
	yield 0;
	yield* throwing();
}

async function main(): Promise<void> {
	const got: number[] = [];
	for await (const n of counted(3)) got.push(n);
	console.log(`values ${got.join(",")} order=${order.join(",")}`);

	const early: number[] = [];
	for await (const n of closing()) {
		early.push(n);
		if (n == 2) break;
	}
	console.log(`break ${early.join(",")} closed=${closed.join(",")}`);

	const seen: number[] = [];
	try {
		for await (const n of throwing()) seen.push(n);
		console.log("throw none");
	} catch (e) {
		console.log(`throw ${seen.join(",")} then ${(e as Error).message}`);
	}

	const first: number[] = [];
	try {
		for await (const n of rejecting()) first.push(n);
		console.log("rejected none");
	} catch (e) {
		console.log(`rejected await ${first.join(",")} then ${(e as Error).message}`);
	}

	const it = counted(2);
	const p1 = it.next();
	const p2 = it.next();
	const p3 = it.next();
	const r1 = await p1;
	const r2 = await p2;
	const r3 = await p3;
	console.log(`queued ${r1.value},${r2.value},${r3.done ? 3 : 0} done=${r3.done}`);

	const again = await it.next();
	console.log(`after finish ${again.done}`);

	let n = 0;
	for await (const x of nothing()) n += 1;
	console.log(`empty ${n}`);

	const ws: string[] = [];
	for await (const w of words()) ws.push(w);
	console.log(`strings ${ws.join(",")}`);

	const parts: number[] = [];
	for await (const n of delegating()) parts.push(n);
	console.log(`delegate ${parts.join(",")}`);

	for await (const n of wrapped()) {
		if (n == 1) break;
	}
	console.log(`delegate break closed=${closed.join(",")}`);

	const upTo: number[] = [];
	try {
		for await (const n of wrappedThrow()) {
			if (n == 0) upTo.push(n);
		}
	} catch (e) {
		console.log(`delegate throw ${upTo.join(",")} then ${(e as Error).message}`);
	}
}

main();
