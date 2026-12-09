// @stdout: yield awaits 1,2,3,99
// @stdout: strings a,b
// @stdout: first 1 false
// @stdout: return 1 false 7 true true
// @stdout: return promise 8 true
// @stdout: return queued 1 7 true true
// @stdout: return early 5 true fin
// @stdout: return after loop 6 true fin,fin
// @stdout: return not yielded 1
// @stdout: return string z true
// @stdout: send 0 5 12 9 true
// @stdout: send queued 0 2 5 4
// @stdout: send strings go a ab
const trace: string[] = [];

async function value(n: int32): Promise<int32> {
	return n;
}

async function failing(): Promise<int32> {
	throw new Error("no");
}

async function* promised(): AsyncGenerator<int32> {
	yield value(1);
	const p = value(2);
	yield p;
	yield 3;
	try {
		yield failing();
	} catch (e) {
		yield 99;
	}
}

async function* words(): AsyncGenerator<string> {
	yield Promise.resolve("a");
	yield Promise.resolve("b");
}

async function* returning(): AsyncGenerator<int32, int32> {
	yield 1;
	return 7;
}

async function* returningPromise(): AsyncGenerator<int32, int32> {
	yield 1;
	return value(8);
}

async function* returningEarly(early: boolean): AsyncGenerator<int32, int32> {
	try {
		yield 1;
		if (early) return 5;
		yield 2;
	} finally {
		trace.push("fin");
	}
	return 6;
}

async function* returningWord(): AsyncGenerator<string, string> {
	yield "a";
	return "z";
}

async function* echo(): AsyncGenerator<int32, void, int32> {
	let total = 0;
	const a = yield 0;
	total += a;
	const b = yield total;
	total += b;
	let c = 0;
	c = yield total;
	yield c;
}

async function* echoWords(): AsyncGenerator<string, void, string> {
	let heard = "";
	const first = yield "go";
	heard += first;
	const second = yield heard;
	heard += second;
	yield heard;
}

async function main(): Promise<void> {
	const got: number[] = [];
	for await (const n of promised()) got.push(n);
	console.log(`yield awaits ${got.join(",")}`);
	const ws: string[] = [];
	for await (const w of words()) ws.push(w);
	console.log(`strings ${ws.join(",")}`);
	const one = await promised().next();
	console.log(`first ${one.value} ${one.done}`);

	const r = returning();
	const r1 = await r.next();
	const r2 = await r.next();
	const r3 = await r.next();
	console.log(`return ${r1.value} ${r1.done} ${r2.value} ${r2.done} ${r3.done}`);
	const rp = returningPromise();
	await rp.next();
	const rp2 = await rp.next();
	console.log(`return promise ${rp2.value} ${rp2.done}`);
	const q = returning();
	const q1 = q.next();
	const q2 = q.next();
	const q3 = q.next();
	console.log(`return queued ${(await q1).value} ${(await q2).value} ${(await q2).done} ${(await q3).done}`);
	const e = returningEarly(true);
	await e.next();
	const e2 = await e.next();
	console.log(`return early ${e2.value} ${e2.done} ${trace.join(",")}`);
	const f = returningEarly(false);
	await f.next();
	await f.next();
	const f3 = await f.next();
	console.log(`return after loop ${f3.value} ${f3.done} ${trace.join(",")}`);
	const seen: number[] = [];
	for await (const n of returning()) seen.push(n);
	console.log(`return not yielded ${seen.join(",")}`);
	const z = returningWord();
	await z.next();
	const z2 = await z.next();
	console.log(`return string ${z2.value} ${z2.done}`);

	const s = echo();
	const s1 = await s.next(100);
	const s2 = await s.next(5);
	const s3 = await s.next(7);
	const s4 = await s.next(9);
	const s5 = await s.next(1);
	console.log(`send ${s1.value} ${s2.value} ${s3.value} ${s4.value} ${s5.done}`);
	const t = echo();
	const t1 = t.next(1);
	const t2 = t.next(2);
	const t3 = t.next(3);
	const t4 = t.next(4);
	console.log(`send queued ${(await t1).value} ${(await t2).value} ${(await t3).value} ${(await t4).value}`);
	const w = echoWords();
	const w1 = await w.next("x");
	const w2 = await w.next("a");
	const w3 = await w.next("b");
	console.log(`send strings ${w1.value} ${w2.value} ${w3.value}`);
}

main();
