// @skip-js: JS keeps native async generators and has no driver
// @stdout: sum 6 finally
// @stdout: ret 1 2 true finally,finally
// @stdout: q 1 2 true
// @stdout: a
// @stdout: threw gen
// @stdout: true 4
// @stdout: true true
async function value(n: int32): Promise<int32> { return n; }
function agen(limit: int32, log: string[]): AsyncIterator<int32> {
	const d = asyncGeneratorDriver<int32>();
	const body = async (): Promise<void> => {
		try {
			if (!(await d.wait())) {
				for (let i = 1; i <= limit; i += 1) {
					d.put(await value(i));
					if (await d.wait()) return;
				}
			}
		} catch (e) { d.fail(e); } finally { log.push("finally"); d.finish(0, 0); }
	};
	body();
	return d.iter;
}
function boom(log: string[]): AsyncIterator<string> {
	const d = asyncGeneratorDriver<string>();
	const body = async (): Promise<void> => {
		try {
			if (!(await d.wait())) {
				d.put("a");
				if (await d.wait()) return;
				throw new Error("gen");
			}
		} catch (e) { d.fail(e); } finally { log.push("finally"); d.finish("", ""); }
	};
	body();
	return d.iter;
}
async function main() {
	const log: string[] = [];
	let t = 0;
	const it = agen(3, log);
	while (true) { const r = await it.next(); if (r.done) break; t += r.value; }
	console.log("sum", t, log.join(","));
	const it2 = agen(5, log);
	const a = await it2.next(); const b = await it2.next();
	const c = await it2.return!();
	console.log("ret", a.value, b.value, c.done, log.join(","));
	const it3 = agen(2, log);
	const p1 = it3.next(); const p2 = it3.next(); const p3 = it3.next();
	console.log("q", (await p1).value, (await p2).value, (await p3).done);
	const it4 = boom(log);
	console.log((await it4.next()).value);
	try { await it4.next(); console.log("no throw"); } catch (e) { console.log("threw", (e as Error).message); }
	console.log((await it4.next()).done, log.length);
	const it5 = agen(3, log);
	console.log((await it5.return!()).done, (await it5.next()).done);
}
main();
