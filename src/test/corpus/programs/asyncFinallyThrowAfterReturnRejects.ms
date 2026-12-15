// @stdout: f-await-in-try caught late
// @stdout: f-await-before-try caught late
// @stdout: f-no-await caught late
// @stdout: void-return fin
// @stdout: void-raise fin caught late2
// @stdout: str a!
// @stdout: str-raise caught late b
// @stdout: loop 3
// @stdout: nested inner f1 f2
// @stdout: nested-raise caught outer f1 f2
// @exit: 0
// note: a throw in a finally replaces a return the try already made, so the async function's
// promise rejects with it: with the await inside the try, before it, or absent, for a value,
// a string and no value, through a loop and through two nested finallies.

let log = "";
async function okNum(n: int32): Promise<int32> { await sleepAsync(1); return n; }
async function tick(): Promise<void> { await sleepAsync(1); }
function late(): void { throw new Error("late"); }

async function awaitInTry(p: Promise<int32>): Promise<int32> {
	try {
		return await p;
	} finally {
		late();
	}
}
async function awaitBeforeTry(p: Promise<int32>): Promise<int32> {
	const v = await p;
	try {
		return v;
	} finally {
		late();
	}
}
async function noAwait(): Promise<int32> {
	try {
		return 1;
	} finally {
		late();
	}
}
async function voidFin(n: int32): Promise<void> {
	await tick();
	try {
		if (n > 0) return;
		log += "body ";
	} finally {
		log += "fin";
		if (n > 1) throw new Error("late" + n.toString());
	}
	log += " after";
}
async function strFin(s: string, raise: boolean): Promise<string> {
	try {
		return s + "!";
	} finally {
		if (raise) throw new Error("late " + s);
	}
}
async function loopFin(): Promise<int32> {
	let total = 0;
	try {
		for (let i = 0; i < 5; i += 1) {
			total += i;
			if (i == 2) return total;
		}
	} finally {
		total = 100;
	}
	return -1;
}
async function nested(raise: boolean): Promise<string> {
	try {
		try {
			return "inner";
		} finally {
			log += "f1 ";
		}
	} finally {
		log += "f2";
		if (raise) throw new Error("outer");
	}
}

async function num(label: string, p: Promise<int32>): Promise<void> {
	try { console.log(`${label} returned ${await p}`); } catch (e) { console.log(`${label} caught ${e.message}`); }
}
async function str(label: string, p: Promise<string>): Promise<void> {
	try { console.log(`${label} ${await p}`); } catch (e) { console.log(`${label} caught ${e.message}`); }
}

await num("f-await-in-try", awaitInTry(okNum(1)));
await num("f-await-before-try", awaitBeforeTry(okNum(1)));
await num("f-no-await", noAwait());
await voidFin(1); console.log(`void-return ${log}`); log = "";
try { await voidFin(2); } catch (e) { console.log(`void-raise ${log} caught ${e.message}`); } log = "";
await str("str", strFin("a", false));
await str("str-raise", strFin("b", true));
console.log(`loop ${await loopFin()}`);
try { console.log(`nested ${await nested(false)} ${log}`); } catch (e) { console.log("nested caught"); } log = "";
try { await nested(true); } catch (e) { console.log(`nested-raise caught ${e.message} ${log}`); } log = "";
