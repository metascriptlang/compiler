// @stdout: steps v1 v2 r=done
// @stdout: delegated d1 d2 r=out:in
// @stdout: for 1 2
// @stdout: inferred 1 7
// @stdout: early 1 r=stop
// @stdout: awaited r=late
async function* ag(): AsyncGenerator<int32, string, void> {
	yield 1;
	yield 2;
	return "done";
}

async function* inner(): AsyncGenerator<int32, string, void> {
	yield 1;
	return "in";
}

async function* outer(): AsyncGenerator<int32, string, void> {
	const r = yield* inner();
	yield 2;
	return "out:" + r;
}

async function* inferred() {
	yield 1;
	return 7;
}

async function* early(stop: boolean): AsyncGenerator<int32, string, void> {
	yield 1;
	if (stop) return "stop";
	yield 2;
	return "end";
}

async function later(): Promise<string> {
	return "late";
}

async function* awaited(): AsyncGenerator<int32, string, void> {
	return later();
}

async function main(): Promise<void> {
	const it = ag();
	let r = await it.next();
	let line = "";
	while (!r.done) {
		line += "v" + r.value + " ";
		r = await it.next();
	}
	console.log("steps " + line + "r=" + r.value);

	const d = outer();
	let dr = await d.next();
	let dline = "";
	while (!dr.done) {
		dline += "d" + dr.value + " ";
		dr = await d.next();
	}
	console.log("delegated " + dline + "r=" + dr.value);

	let seen = "";
	for await (const x of ag()) seen += " " + x;
	console.log("for" + seen);

	const inf = inferred();
	const i1 = await inf.next();
	const i2 = await inf.next();
	if (!i1.done && i2.done) console.log("inferred " + i1.value + " " + i2.value);

	const e = early(true);
	const e1 = await e.next();
	const e2 = await e.next();
	if (!e1.done && e2.done) console.log("early " + e1.value + " r=" + e2.value);

	const a = await awaited().next();
	if (a.done) console.log("awaited r=" + a.value);
}

main();
