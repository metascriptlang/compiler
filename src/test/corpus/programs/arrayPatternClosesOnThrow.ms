// @stdout: closed flat
// @stdout: caught flat
// @stdout: closed inner
// @stdout: closed outer
// @stdout: caught nested
function* maybe(tag: string): Iterator<int32 | undefined> {
	try {
		yield 1;
		yield undefined;
		yield 3;
	} finally {
		console.log(`closed ${tag}`);
	}
}

function* pairOfGens(): Iterator<Iterator<int32 | undefined>> {
	try {
		yield maybe("inner");
		yield maybe("second");
	} finally {
		console.log("closed outer");
	}
}

function boom(): int32 {
	throw new Error("boom");
}

try {
	const [a, b = boom()] = maybe("flat");
	console.log("unreachable", a, b);
} catch (e) {
	console.log("caught flat");
}

try {
	const [[c, d = boom()], e] = pairOfGens();
	console.log("unreachable", c, d, e);
} catch (e) {
	console.log("caught nested");
}
