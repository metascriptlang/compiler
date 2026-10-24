// Checker - call, apply and bind on a method hold the receiver's class as the method's `this` and check the rest like a call

import { compileToC, compileToJS, refusedOnEveryBackend } from "../helpers";

const classes = "class Counter {\n\tn: number = 3;\n\ttick(): number { return this.n; }\n\tadd(a: number, b: number): number { return this.n + a + b; }\n\tstatic make(k: number): Counter { return new Counter(); }\n}\nclass Other { m: number = 1; }\n";
const thisMessage = "The 'this' context of type 'Other' is not assignable to method's 'this' of type 'Counter'.";

function inMain(body: string): string {
	return classes + "function main(): void {\n\tconst a = new Counter();\n\tconst o = new Other();\n" + body + "\n}";
}

test "an object that is not a Counter is refused as the this of call, apply and bind" {
	assert refusedOnEveryBackend(inMain("\tconsole.log(a.tick.call(o));"), thisMessage) == "";
	assert refusedOnEveryBackend(inMain("\tconsole.log(a.add.apply(o, [1, 2]));"), thisMessage) == "";
	assert refusedOnEveryBackend(inMain("\tconsole.log(a.tick.bind(o));"), thisMessage) == "";
}

test "a static method takes its class as this and refuses any other object" {
	assert refusedOnEveryBackend(inMain("\tconsole.log(Counter.make.call(o, 1));"), "of type 'typeof Counter'") == "";
}

test "the arguments after this are checked like a call to the method" {
	assert refusedOnEveryBackend(inMain("\tconsole.log(a.add.call(a, 1));"), "Too few arguments to 'add'") == "";
	assert refusedOnEveryBackend(inMain("\tconsole.log(a.add.call(a, 1, 2, 3));"), "Too many arguments to 'add'") == "";
	assert refusedOnEveryBackend(inMain("\tconsole.log(a.add.call(a, 1, \"x\"));"), "Argument type mismatch in 'add' arg 1") == "";
	assert refusedOnEveryBackend(inMain("\tconsole.log(a.add.apply(a, [1]));"), "Too few arguments to 'add'") == "";
}

test "call needs a this argument and apply an array literal" {
	assert refusedOnEveryBackend(inMain("\tconsole.log(a.tick.call());"), "'call' needs the 'this' argument first") == "";
	assert refusedOnEveryBackend(inMain("\tconst xs = [1, 2];\n\tconsole.log(a.add.apply(a, xs));"), "'apply' takes its arguments as an array literal") == "";
}

test "bind with leading arguments and bind of a function value are refused by name" {
	assert refusedOnEveryBackend(inMain("\tconsole.log(a.add.bind(a, 1));"), "partial application) is not supported") == "";
	assert refusedOnEveryBackend(inMain("\tconst f = (x: number): number => x;\n\tconsole.log(f.bind(a));"), "'bind' on a function value is not supported") == "";
}

test "call on a function value ignores a pure this argument and refuses one with effects" {
	const f = "\tconst f = (x: number): number => x + 1;\n";
	assert compileToC(inMain(f + "\tconsole.log(f.call(a, 1));")).ok;
	assert compileToJS(inMain(f + "\tconsole.log(f.call(a, 1));")).ok;
	assert refusedOnEveryBackend(inMain(f + "\tconsole.log(f.call(new Other(), 1));"), "must be a name or a field read") == "";
}

test "a method that happens to be named call, apply or bind is an ordinary call" {
	const src = "class Dial {\n\tcall(x: number): number { return x; }\n\tbind(x: number): number { return x + 1; }\n}\nfunction main(): void {\n\tconst d = new Dial();\n\tconsole.log(d.call(1) + d.bind(2));\n}";
	assert compileToC(src).ok;
	assert compileToJS(src).ok;
}
