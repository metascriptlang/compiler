// @stdout: finished caught late [fin]
// @stdout: returned caught late [fin]
// @stdout: valued caught late [fin]
// @stdout: closed caught late [fin]
// @stdout: closedInNested caught late [in out]
// @stdout: closedInCatch caught late [fin]
// @stdout: delegated caught late [fin]
// @stdout: quiet 1 [fin]
// @stdout: caughtInside 1 [fin c]
// @exit: 0
// note: an async generator leaves through its finally once, by a return, by the consumer's break and
// through a yield*, and what that finally throws rejects the step or reaches a try around it.

let log: string[] = [];
function late(): void { throw new Error("late"); }
async function tick(): Promise<void> {}

async function* numbers(mode: int32): AsyncGenerator<int32> {
	try { yield 1; await tick(); if (mode == 1) return; yield 2; } finally { log.push("fin"); late(); }
}

async function* valued(): AsyncGenerator<int32, string> {
	try { yield 1; return "v"; } finally { log.push("fin"); late(); }
}

async function* nested(): AsyncGenerator<int32> {
	try { try { yield 1; yield 2; } finally { log.push("in"); } } finally { log.push("out"); late(); }
}

async function* yieldsInCatch(): AsyncGenerator<int32> {
	try { late(); } catch (e) { yield 1; yield 2; } finally { log.push("fin"); late(); }
}

async function* delegating(): AsyncGenerator<int32> {
	try { yield* plain(); } finally { log.push("fin"); late(); }
}

async function* plain(): AsyncGenerator<int32> { yield 1; yield 2; }

async function* quiet(): AsyncGenerator<int32> {
	try { yield 1; yield 2; } finally { log.push("fin"); }
}

async function* caughtInside(): AsyncGenerator<int32> {
	try { try { yield 1; yield 2; } finally { log.push("fin"); late(); } } catch (e) { log.push("c"); }
}

async function all(source: AsyncGenerator<int32>): Promise<int32> {
	let sum: int32 = 0;
	for await (const x of source) sum += x;
	return sum;
}

async function first(source: AsyncGenerator<int32>): Promise<int32> {
	for await (const x of source) return x;
	return 0;
}

async function firstByBreak(source: AsyncGenerator<int32>): Promise<int32> {
	let sum: int32 = 0;
	for await (const x of source) { sum += x; break; }
	return sum;
}

async function stepValued(): Promise<int32> {
	const g = valued();
	await g.next();
	await g.next();
	return 0;
}

async function show(label: string, sum: Promise<int32>): Promise<void> {
	let text = "";
	try { text = `${await sum}`; } catch (e) { text = `caught ${e.message}`; }
	console.log(`${label} ${text} [${log.join(" ")}]`);
	log = [];
}

await show("finished", all(numbers(0)));
await show("returned", all(numbers(1)));
await show("valued", stepValued());
await show("closed", firstByBreak(numbers(0)));
await show("closedInNested", firstByBreak(nested()));
await show("closedInCatch", firstByBreak(yieldsInCatch()));
await show("delegated", firstByBreak(delegating()));
await show("quiet", first(quiet()));
await show("caughtInside", firstByBreak(caughtInside()));
