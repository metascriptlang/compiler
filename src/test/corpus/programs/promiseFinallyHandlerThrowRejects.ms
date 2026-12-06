// @stdout: late -2 | awaited late | forwarded boom | void late | failed void late
// note: a throw inside a finally handler rejects the promise finally makes, in place of the value
// or the rejection it would forward: a catch after it receives the handler's Error, and so does
// an await of it. The same holds when the promise carries no value.

async function okNum(n: int32): Promise<int32> { await sleepAsync(1); return n; }
async function boomNum(): Promise<int32> { await sleepAsync(1); throw new Error("first"); }

async function okVoid(): Promise<void> { await sleepAsync(1); }
async function boomVoid(): Promise<void> { await sleepAsync(1); throw new Error("first"); }

async function settledAs(p: Promise<void>): Promise<string> {
	try {
		await p;
		return "fulfilled";
	} catch (e) {
		return e.message;
	}
}

async function run(): Promise<void> {
	const late: int32 = await okNum(1).finally(() => { throw new Error("late"); }).catch((e: Error) => -2);
	let out = `late ${late}`;
	try {
		await okNum(5).finally(() => { throw new Error("late"); });
		out += " | not thrown";
	} catch (e) {
		out += ` | awaited ${e.message}`;
	}
	const forwarded: string = await boomNum().finally(() => { throw new Error("boom"); }).then((n: int32) => "value", (e: Error) => e.message);
	const fromOk = await settledAs(okVoid().finally((): void => { throw new Error("late"); }));
	const fromFailed = await settledAs(boomVoid().finally((): void => { throw new Error("late"); }));
	console.log(`${out} | forwarded ${forwarded} | void ${fromOk} | failed void ${fromFailed}`);
}

await run();
