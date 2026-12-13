// @stdout: 2 q 3
// @stdout: [1] <5>
// @stdout: 2 2 2 2 1 1
// @stdout: 9 9 5
// @stdout: 2 3
// A generic function used where a concrete function type is expected is instantiated from that
// type (Nim paramTypesMatch → semGenerateInstance): as an argument to a non-generic parameter and
// as the initializer of a typed variable. Before, both emitted the uninstantiated name
// (C: "use of undeclared identifier 'twice…'", JS: ReferenceError).
// A generic static method read through its class is instantiated the same way; before, it kept
// the generic name (C: undefined symbol 'JSON_stringify…' at link, JS: SyntaxError on its export).
// An array element, an object field, a conditional arm, an assignment, a return and an arrow's
// return with a function type instantiate it too. An overloaded generic static extension
// (Math.max) used as a value takes the overload its slot's function type selects; before, the
// read always took the first overload, so a varargs slot was refused as 'in instantiation of
// max<...float64[]>'. The refusals of the untyped slots live in handoff/genericRoutineValue.ms.

function twice<T>(x: T): T[] { return [x, x]; }
function thrice<T>(x: T): T[] { return [x, x, x]; }

class Shown {
	static label<T>(x: T): string { return `<${x}>`; }
}

function apply(f: (x: int32) => int32[], v: int32): int32 { return f(v).length as int32; }
function pick(): (x: int32) => int32[] { return twice; }
function both(f: (a: int32, b: int32) => int32): int32 { return f(3 as int32, 9 as int32); }
function made(f: () => (x: int32) => int32[]): (x: int32) => int32[] { return f(); }

interface Box { f: (x: int32) => int32[] }

function main(): void {
	const g: (x: string) => string[] = twice;
	console.log(`${apply(twice, 4 as int32)} ${g("q")[0]} ${apply(thrice, 1 as int32)}`);
	const s: (value: int32[]) => string = JSON.stringify;
	const l: (x: int32) => string = Shown.label;
	console.log(`${s([1 as int32])} ${l(5 as int32)}`);
	const fs: ((x: int32) => int32[])[] = [twice];
	const b: Box = { f: twice };
	const c = fs.length > 0;
	const t: (x: int32) => int32[] = c ? twice : thrice;
	let a: (x: int32) => int32[] = thrice;
	if (c) a = twice;
	const one: (x: int32) => int32[] = c ? (y: int32): int32[] => [y] : twice;
	console.log(`${fs[0](1 as int32).length} ${b.f(1 as int32).length} ${t(1 as int32).length} ${a(1 as int32).length} ${one(1 as int32).length} ${pick()(1 as int32).length / 2}`);
	const m: (a: int32, b: int32) => int32 = Math.max;
	const v: (...values: float64[]) => float64 = Math.max;
	console.log(`${m(2 as int32, 9 as int32)} ${both(Math.max)} ${v(3, 5, 4)}`);
	console.log(`${made(() => twice)(1 as int32).length} ${made(() => { return thrice; })(1 as int32).length}`);
}
main();
