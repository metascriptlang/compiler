// @stdout: then string: plain text 1|then subclass: coded 42 sub|then text: plain from s|then struct: plain from p3|then void: plain from void
// @stdout: catch string: plain again first|catch subclass: coded 4 void first|then rejected: coded 9 g first|chained: coded 5 chain|two readers: shared1shared2|count 4
// note: whatever a handler that returns nothing throws rejects the promise then or catch made,
// with that object: a string arrives as an Error carrying it, an Error subclass keeps its
// fields. The handler may take a number, a string, a struct or nothing, capture or not, and be
// the fulfilled callback, the rejected callback of a two-callback then, or a catch handler; the
// rejection reaches an await, a later catch, and two catch readers of the same promise.

class CodeError extends Error {
	code: int32;
	constructor(message: string, code: int32) {
		super(message);
		this.code = code;
	}
}

struct Pair { n: int32; tag: string; }
class Counter { n: int32 = 0; }

async function okNum(n: int32): Promise<int32> { await sleepAsync(1); return n; }
async function okText(s: string): Promise<string> { await sleepAsync(1); return s; }
async function okPair(n: int32): Promise<Pair> { await sleepAsync(1); return { n: n, tag: "p" + n.toString() }; }
async function okVoid(): Promise<void> { await sleepAsync(1); }
async function boomNum(): Promise<int32> { await sleepAsync(1); throw new Error("first"); }
async function boomVoid(): Promise<void> { await sleepAsync(1); throw new Error("void first"); }

function coded(e: Error): string {
	if (e instanceof CodeError) return `coded ${(e as CodeError).code} ${e.message}`;
	return `plain ${e.message}`;
}

async function run(): Promise<void> {
	const c = new Counter();
	let out = "";
	try { await okNum(1).then((v: int32): void => { throw "text " + v.toString(); }); out += "lost"; } catch (e) { out += `then string: ${coded(e)}`; }
	try { await okNum(2).then((v: int32): void => { c.n += v; throw new CodeError("sub", 40 + c.n); }); out += "|lost"; } catch (e) { out += `|then subclass: ${coded(e)}`; }
	try { await okText("s").then((v: string): void => { throw new Error("from " + v); }); out += "|lost"; } catch (e) { out += `|then text: ${coded(e)}`; }
	try { await okPair(3).then((v: Pair): void => { throw new Error("from " + v.tag); }); out += "|lost"; } catch (e) { out += `|then struct: ${coded(e)}`; }
	try { await okVoid().then((): void => { c.n += 1; throw new Error("from void"); }); out += "|lost"; } catch (e) { out += `|then void: ${coded(e)}`; }
	console.log(out);
	out = "";
	try { await boomNum().catch((e: Error): void => { throw "again " + e.message; }); out += "lost"; } catch (e) { out += `catch string: ${coded(e)}`; }
	try { await boomVoid().catch((e: Error): void => { c.n += 1; throw new CodeError(e.message, c.n); }); out += "|lost"; } catch (e) { out += `|catch subclass: ${coded(e)}`; }
	try { await boomNum().then((v: int32): void => { out += "|lost"; }, (e: Error): void => { throw new CodeError("g " + e.message, 9); }); out += "|lost"; } catch (e) { out += `|then rejected: ${coded(e)}`; }
	let seen = "";
	await okNum(5).then((v: int32): void => { throw new CodeError("chain", v); }).catch((e: Error): void => { seen = coded(e); });
	out += `|chained: ${seen}`;
	const shared = okNum(6).then((v: int32): void => { throw new Error("shared"); });
	let readers = "";
	const first = shared.catch((e: Error): void => { readers += e.message + "1"; });
	const second = shared.catch((e: Error): void => { readers += e.message + "2"; });
	await first;
	await second;
	console.log(`${out}|two readers: ${readers}|count ${c.n}`);
}

await run();
