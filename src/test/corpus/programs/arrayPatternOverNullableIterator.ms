// @stdout: closed
// @stdout: default threw
// @stdout: closed
// @stdout: maybe 1 5
function boom(): int32 {
	throw new Error("boom");
}

function* maybe(): Iterator<int32 | undefined> {
	try {
		yield 1;
		yield undefined;
		yield 3;
	} finally {
		console.log("closed");
	}
}

try {
	const [v0, v1 = boom()] = maybe();
	console.log("unreachable", v0, v1);
} catch (e) {
	console.log("default threw");
}
const [v2, v3 = 5] = maybe();
console.log("maybe", v2, v3);
