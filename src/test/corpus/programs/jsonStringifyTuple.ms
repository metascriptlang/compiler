// @stdout: ["a",1]
// @stdout: ["x",[2,true],1.5]
// @stdout: {"id":"k","pair":[3,"z"]}
// @stdout: user["a",1]
// @stdout: none[]
// note: JSON.stringify of a tuple is a JSON array of its elements, nested tuples and struct fields included;
// a zero-length one is `[]`, and a rest parameter typed by an inferred tuple type parameter encodes as the arguments.
interface Pair { id: string; pair: [int32, string]; }

function query<A extends unknown[], R>(fn: (...args: A) => Promise<R>, name: string): (...args: A) => Promise<R> {
	return (...args: A): Promise<R> => {
		console.log(name + JSON.stringify(args));
		return fn(...args);
	};
}
async function getUser(id: string, n: int32): Promise<string> { return id + n.toString(); }
async function none(): Promise<string> { return "x"; }

const flat: [string, int32] = ["a", 1];
const nested: [string, [int32, boolean], number] = ["x", [2, true], 1.5];
const holder: Pair = { id: "k", pair: [3, "z"] };
console.log(JSON.stringify(flat));
console.log(JSON.stringify(nested));
console.log(JSON.stringify(holder));
const user = query(getUser, "user");
const idle = query(none, "none");
async function main(): Promise<void> {
	await user("a", 1);
	await idle();
}
main();
