// @stdout: box 1
// @stdout: caught: registered
// @stdout: caught: rebound
// note: a module closure written again after its declaration, inside a function or at top level, is called through as a routine that can raise, so a throw from the routine it now holds reaches the caller's catch. Before, the C build lost the throw and read a null result.
class Box { v: int32 = 1; }
type Make = (n: int32) => Box;
let maker: Make = (n: int32): Box => new Box();
function register(f: Make): void { maker = f; }
function make(n: int32): Box { return maker(n); }
let other: Make = (n: int32): Box => new Box();
function makeOther(n: int32): Box { return other(n); }

function tryMake(): string {
	try {
		const b = make(1);
		return "box " + b.v.toString();
	} catch (e) {
		return "caught: " + (e as Error).message;
	}
}

function tryMakeOther(): string {
	try {
		const b = makeOther(1);
		return "box " + b.v.toString();
	} catch (e) {
		return "caught: " + (e as Error).message;
	}
}

console.log(tryMake());
register((n: int32): Box => { throw new Error("registered"); });
console.log(tryMake());
other = (n: int32): Box => { throw new Error("rebound"); };
console.log(tryMakeOther());
