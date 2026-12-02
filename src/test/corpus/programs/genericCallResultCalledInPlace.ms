// @stdout: first:a1
// @stdout: second:3
// @stdout: none:x
// @stdout: index:3
// @stdout: paren:4
// @stdout: indexNone:0
// @stdout: bound:a1
// note: the result of a generic call whose return type is a function with a rest tuple parameter is
// called in place with that tuple's elements one by one, the same as when it is bound to a constant
// first: the callback sits in the first parameter, in the second, and takes no parameter. A callee that is an element of an array or a parenthesised call takes its
// rest arguments the same way, by the type of the callee expression.
function query<A extends unknown[], R>(fn: (...args: A) => Promise<R>, name: string): (...args: A) => Promise<R> {
	return (...args: A): Promise<R> => fn(...args);
}
function late<R, A extends unknown[]>(name: string, fn: (...args: A) => R): (...args: A) => R {
	return (...args: A): R => fn(...args);
}
async function getUser(id: string, n: int32): Promise<string> { return id + n.toString(); }
async function none(): Promise<string> { return "x"; }

const fns: ((...xs: int32[]) => int32)[] = [(...xs: int32[]): int32 => xs.length as int32];
function mk(): (...xs: int32[]) => int32 { return (...xs: int32[]): int32 => xs.length as int32; }

async function main(): Promise<void> {
	console.log("first:" + await query(getUser, "u")("a", 1));
	console.log("second:" + late("l", (a: int32, b: int32): int32 => a + b)(1, 2).toString());
	console.log("none:" + await query(none, "n")());
	console.log("index:" + fns[0](1, 2, 3).toString());
	console.log("paren:" + (mk())(4, 5, 6, 7).toString());
	console.log("indexNone:" + fns[0]().toString());
	const bound = query(getUser, "u");
	console.log("bound:" + await bound("a", 1));
}
main();
