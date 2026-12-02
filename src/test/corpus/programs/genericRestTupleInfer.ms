// @stdout: inferred:a1
// @stdout: explicit:b2
// @stdout: none:x
// @stdout: three:a-1-true
// @stdout: arrow:x,y
// @stdout: wrapped:4
// note: a rest parameter typed by a tuple type parameter takes the tuple of the callback's parameters,
// and the wrapper it returns is called with them one by one: the callback has two parameters, none
// (a zero-length tuple), or three; the explicit tuple type argument satisfies `unknown[]`; an arrow
// function's own rest parameter holds its arguments.
let wrapped = 0;

function query<A extends unknown[], R>(fn: (...args: A) => Promise<R>, name: string): (...args: A) => Promise<R> {
	return (...args: A): Promise<R> => {
		wrapped += 1;
		return fn(...args);
	};
}

async function getUser(id: string, n: int32): Promise<string> { return id + n.toString(); }
async function none(): Promise<string> { return "x"; }
async function three(a: string, n: int32, flag: boolean): Promise<string> { return a + "-" + n.toString() + "-" + flag.toString(); }

const inferred = query(getUser, "inferred:user");
const explicit = query<[string, int32], string>(getUser, "explicit:user");
const empty = query(none, "none:none");
const wide = query(three, "three:three");
const gather = (...parts: string[]): string => parts.join(",");

async function main(): Promise<void> {
	console.log("inferred:" + await inferred("a", 1));
	console.log("explicit:" + await explicit("b", 2));
	console.log("none:" + await empty());
	console.log("three:" + await wide("a", 1, true));
	console.log("arrow:" + gather("x", "y"));
	console.log("wrapped:" + wrapped.toString());
}
main();
