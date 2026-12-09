// @xfail(c): an async generator is refused off the JavaScript backend, which cannot split its awaits from its yields
// @xfail(danger): an async generator is refused off the JavaScript backend, which cannot split its awaits from its yields
// @xfail(raiser): an async generator is refused off the JavaScript backend, which cannot split its awaits from its yields
// @stdout: sum 6 log=finally
// @stdout: inferred 7,8
// @stdout: break 1,2 log=finally,finally
// @stdout: throw boom log=finally,finally,finally
// @stdout: source failed: gen
// @stdout: log=finally,finally,finally,finally
const log: string[] = [];

async function value(n: int32): Promise<int32> {
	return n;
}

async function* numbers(limit: int32): AsyncGenerator<int32> {
	try {
		for (let i = 1; i <= limit; i += 1) yield await value(i);
	} finally {
		log.push("finally");
	}
}

async function* inferred() {
	yield await value(7);
	yield await value(8);
}

async function* failing(): AsyncGenerator<int32> {
	try {
		yield 1;
		throw new Error("gen");
	} finally {
		log.push("finally");
	}
}

async function main(): Promise<void> {
	let sum = 0;
	for await (const n of numbers(3)) sum += n;
	console.log(`sum ${sum} log=${log.join(",")}`);

	const names: string[] = [];
	for await (const n of inferred()) names.push(`${n}`);
	console.log(`inferred ${names.join(",")}`);

	const early: string[] = [];
	for await (const n of numbers(5)) {
		early.push(`${n}`);
		if (n == 2) break;
	}
	console.log(`break ${early.join(",")} log=${log.join(",")}`);

	try {
		for await (const n of numbers(5)) {
			if (n == 2) throw new Error("boom");
		}
	} catch (e) {
		console.log(`throw ${(e as Error).message} log=${log.join(",")}`);
	}

	try {
		for await (const n of failing()) sum += n;
	} catch (e) {
		console.log(`source failed: ${(e as Error).message}`);
	}
	console.log(`log=${log.join(",")}`);
}

main();
