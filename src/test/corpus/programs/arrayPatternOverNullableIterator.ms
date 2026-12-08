// @stdout: closed
// @stdout: maybe 1 5
function* maybe(): Iterator<int32 | undefined> {
	try {
		yield 1;
		yield undefined;
		yield 3;
	} finally {
		console.log("closed");
	}
}

const [v0, v1 = 5] = maybe();
console.log("maybe", v0, v1);
