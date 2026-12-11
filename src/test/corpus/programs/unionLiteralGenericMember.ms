// Parity program — an object literal passed into a union whose object member is a generic
// instance builds that instance, as a non-generic member does, on every backend, whether the
// receiver's type argument is written or inferred from the literal.
//
// @stdout: generic receiver 7
// @stdout: number receiver 8
// @stdout: string receiver nine
// @stdout: function arm 10
// @stdout: pair 11 eleven
// @stdout: text twelve
// @stdout: inferred 13
// @stdout: anon 14
// @stdout: box 15 16
// @stdout: null
// @stdout: many 17 18
// @exit: 0

type Cleanup = () => void;

interface Bundle<T> {
	effect: (value: T, previous: T | null) => Cleanup | null;
	error: (err: Error, cleanup: Cleanup) => void;
}

function invokeGeneric<T>(handler: ((value: T, previous: T | null) => Cleanup | null) | Bundle<T>, value: T): void {
	if (typeof handler === "function") { handler(value, null); }
	else { handler.effect(value, null); }
}

function invokeNumber(handler: ((value: number, previous: number | null) => Cleanup | null) | Bundle<number>, value: number): void {
	if (typeof handler === "function") { handler(value, null); }
	else { handler.effect(value, null); }
}

invokeGeneric<number>({
	effect: (value: number, previous: number | null): Cleanup | null => { console.log(`generic receiver ${value}`); return null; },
	error: (err: Error, cleanup: Cleanup): void => { throw err; },
}, 7);

invokeNumber({
	effect: (value: number, previous: number | null): Cleanup | null => { console.log(`number receiver ${value}`); return null; },
	error: (err: Error, cleanup: Cleanup): void => { throw err; },
}, 8);

invokeGeneric<string>({
	effect: (value: string, previous: string | null): Cleanup | null => { console.log(`string receiver ${value}`); return null; },
	error: (err: Error, cleanup: Cleanup): void => { throw err; },
}, "nine");

invokeGeneric<number>((value: number, previous: number | null): Cleanup | null => { console.log(`function arm ${value}`); return null; }, 10);

interface Pair<A, B> { first: A; second: B; }

function describe(value: Pair<int32, string> | string): string {
	if (typeof value === "string") return `text ${value}`;
	return `pair ${value.first} ${value.second}`;
}

console.log(describe({ first: 11, second: "eleven" }));
console.log(describe("twelve"));

invokeGeneric({
	effect: (value: number, previous: number | null): Cleanup | null => { console.log(`inferred ${value}`); return null; },
	error: (err: Error, cleanup: Cleanup): void => { throw err; },
}, 13);

function invokeAnon<T>(handler: ((value: T) => Cleanup | null) | { effect: (value: T) => Cleanup | null }, value: T): void {
	if (typeof handler === "function") { handler(value); }
	else { handler.effect(value); }
}

invokeAnon({ effect: (value: number): Cleanup | null => { console.log(`anon ${value}`); return null; } }, 14);

interface Box<T> { v: T; }

function orNull<T>(b: Box<T> | null, t: T): string { return b == null ? "null" : `box ${b.v} ${t}`; }

console.log(orNull({ v: 15 }, 16));
console.log(orNull<number>(null, 0));

function many<T>(h: Box<T> | ((v: T) => void) | string, t: T): string {
	return typeof h === "string" ? h : typeof h === "function" ? "fn" : `many ${h.v} ${t}`;
}

console.log(many({ v: 17 }, 18));
