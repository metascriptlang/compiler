// @exit: 1
// @stdout: Error: unhandled exception: stop
// @skip-js: node reports the uncaught error with its own stack trace on stderr, and parity compares merged stdout+stderr (sibling of 872)

function f(): int32 {
	throw new Error("stop");
}

const v = f();
console.log(`after v=${v}`);
throw new Error("unreachable");
