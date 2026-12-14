// @stdout: callback-return first first first first first first first first first first
// note: a first overload whose type parameter is inferred only from a callback's return is the more specific one against a later overload that also generalises the callback's parameter, so it wins; a named function and an annotated arrow, a Promise return, a plain return, the callback in the second parameter, and two type parameters inferred from the callback. The later overload won on C and JS.
class FD { x: int32 = 0; }

function prom<R>(fn: (input: FD) => Promise<R>, name: string): string { return "first"; }
function prom<I, R>(fn: (input: I) => Promise<R>, name: string): string { return "generic"; }
async function add(d: FD): Promise<string> { return "a"; }

function plain<R>(fn: (input: FD) => R, name: string): string { return "first"; }
function plain<I, R>(fn: (input: I) => R, name: string): string { return "generic"; }
function plainAdd(d: FD): string { return "a"; }

function second<R>(name: string, fn: (input: FD) => R): string { return "first"; }
function second<I, R>(name: string, fn: (input: I) => R): string { return "generic"; }

function two<A, R>(fn: (input: FD, a: A) => R, name: string): string { return "first"; }
function two<I, A, R>(fn: (input: I, a: A) => R, name: string): string { return "generic"; }
function twoAdd(d: FD, n: int32): string { return "a"; }

function fixed(fn: (input: FD) => Promise<string>, name: string): string { return "first"; }
function fixed<I, R>(fn: (input: I) => Promise<R>, name: string): string { return "generic"; }

function value<R>(x: FD, r: R): string { return "first"; }
function value<I, R>(x: I, r: R): string { return "generic"; }

const out = [
	prom(add, "n"),
	prom((d: FD): Promise<string> => add(d), "n"),
	plain(plainAdd, "n"),
	plain((d: FD): string => plainAdd(d), "n"),
	second("n", plainAdd),
	second("n", (d: FD): string => plainAdd(d)),
	two(twoAdd, "n"),
	two((d: FD, n: int32): string => twoAdd(d, n), "n"),
	fixed(add, "n"),
	value(new FD(), "r"),
];
const want = "first first first first first first first first first first";
console.log(out.join(" ") == want ? "callback-return " + want : "callback-return wrong " + out.join(" "));
