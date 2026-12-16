// @stdout: none one:x two:y3 | 0 1 2 | late | 0 1 | 0 1 | 5:0 5:1 | none
// Generic overloads that differ by a callback's arity take the first declared one the function fits, not the one with the most type parameters.
function wrap<R>(fn: () => R, name: string): () => R { return fn; }
function wrap<A, R>(fn: (a: A) => R, name: string): (a: A) => R { return fn; }
function wrap<A, B, R>(fn: (a: A, b: B) => R, name: string): (a: A, b: B) => R { return fn; }

function arity<R>(fn: () => R): string { return "0"; }
function arity<A, R>(fn: (a: A) => R): string { return "1"; }
function arity<A, B, R>(fn: (a: A, b: B) => R): string { return "2"; }

function later<R>(fn: () => Promise<R>): () => Promise<R> { return fn; }
function later<A, R>(fn: (a: A) => Promise<R>): (a: A) => Promise<R> { return fn; }

function maybe<R>(fn: (() => R) | null): string { return "0"; }
function maybe<A, R>(fn: ((a: A) => R) | null): string { return "1"; }

class Bus {
	on<R>(fn: () => R): string { return "0"; }
	on<A, R>(fn: (a: A) => R): string { return "1"; }
}

function tag<R>(this n: int32, fn: () => R): string { return `${n}:0`; }
function tag<A, R>(this n: int32, fn: (a: A) => R): string { return `${n}:1`; }

function none(): string { return "none"; }
function one(a: string): string { return `one:${a}`; }
function two(a: string, b: int32): string { return `two:${a}${b}`; }
async function late(): Promise<string> { return "late"; }

const f0 = wrap(none, "0");
const f1 = wrap(one, "1");
const f2 = wrap(two, "2");
const g0 = later(late);
const bus = new Bus();
const five: int32 = 5;
const held = none;
console.log(f0(), f1("x"), f2("y", 3), "|", arity(none), arity(one), arity(two), "|", await g0(), "|", maybe(none), maybe(one), "|",
	bus.on(none), bus.on(one), "|", five.tag(none), five.tag(one), "|", wrap(held, "h")());
