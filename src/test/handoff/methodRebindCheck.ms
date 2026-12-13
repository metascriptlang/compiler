// Checker - call, apply and bind on a method hold the receiver's class as the method's `this` and check the rest like a call

import { compileToC, compileToJS, compileToJSWithStd, refusedOnEveryBackend } from "../helpers";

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

test "bind checks its leading arguments like a call and keeps the parameters they leave" {
	assert refusedOnEveryBackend(inMain("\tconsole.log(a.add.bind(a, 1, 2, 3));"), "Too many arguments to 'add'") == "";
	assert refusedOnEveryBackend(inMain("\tconsole.log(a.add.bind(a, \"x\"));"), "Argument type mismatch in 'add' arg 0") == "";
	const f = "\tconst f = (x: number, y: string): number => x;\n";
	assert refusedOnEveryBackend(inMain(f + "\tconsole.log(f.bind(a, 1, 2));"), "Argument type mismatch in 'f' arg 1") == "";
	assert refusedOnEveryBackend(inMain(f + "\tconsole.log(f.bind(a, 1)(2));"), "Argument type mismatch") == "";
	assert compileToC(inMain(f + "\tconsole.log(f.bind(a, 1)(\"s\"));")).ok;
}

test "a generic method read as a value needs a destination that binds its type parameters" {
	const generic = "class P {\n\tpick<U>(u: U): U { return u; }\n\tpair<U, V>(u: U): U { return u; }\n}\nfunction main(): void {\n\tconst p = new P();\n";
	assert refusedOnEveryBackend(generic + "\tconst f = p.pick;\n}", "cannot instantiate: 'U' — annotate the destination type") == "";
	assert refusedOnEveryBackend(generic + "\tconst f: (u: int32) => int32 = p.pair;\n}", "cannot instantiate: 'V'") == "";
	assert refusedOnEveryBackend(generic + "\tconst f = p.pick.bind(p);\n}", "'bind' on the generic method 'pick' is not supported") == "";
	assert compileToC(generic + "\tconst f: (u: int32) => int32 = p.pick;\n\tconsole.log(f(1));\n}").ok;
}

test "a generic function read as a value needs a destination that binds its type parameters" {
	const generic = "function id<T>(x: T): T { return x; }\nfunction two<T, U>(x: T): U { throw new Error(\"x\"); }\nfunction main(): void {\n";
	assert refusedOnEveryBackend(generic + "\tconst f = id;\n}", "'id' is generic, so as a value it has no concrete type until its type parameters are known") == "";
	assert refusedOnEveryBackend(generic + "\tconst f = two;\n}", "'two' is generic") == "";
	assert compileToC(generic + "\tconst f: (x: int32) => int32 = id;\n\tconsole.log(f(1));\n}").ok;
	assert compileToJS(generic + "\tconst f: (x: int32) => int32 = id;\n\tconsole.log(f(1));\n}").ok;
}

function withP(generic: string, body: string): string {
	return generic + "function main(): void {\n\tconst p = new P();\n" + body + "\n}";
}

test "a generic function or method read with no destination is refused in an array literal, an untyped let and an inferred return" {
	const generic = "function id<T>(x: T): T { return x; }\nfunction apply<F>(f: F): F { return f; }\nclass P {\n\tpick<U>(u: U): U { return u; }\n}\n";
	assert refusedOnEveryBackend(withP(generic, "\tconst g = [id];"), "cannot instantiate: 'T'") == "";
	assert refusedOnEveryBackend(withP(generic, "\tconst g = [p.pick];"), "cannot instantiate: 'U'") == "";
	assert refusedOnEveryBackend(withP(generic, "\tconst g = [[id]];"), "cannot instantiate: 'T'") == "";
	assert refusedOnEveryBackend(withP(generic, "\tlet f = id;"), "cannot instantiate: 'T'") == "";
	assert refusedOnEveryBackend(generic + "function r() { return id; }\nfunction main(): void {\n\tr();\n}", "cannot instantiate: 'T'") == "";
	assert refusedOnEveryBackend(generic + "function main(): void {\n\tconst r = () => id;\n}", "cannot instantiate: 'T'") == "";
	assert refusedOnEveryBackend(withP(generic, "\tconst g = apply(p.pick);"), "cannot instantiate") == "";
	assert compileToC(withP(generic, "\tconst g: ((x: int32) => int32)[] = [id, p.pick];\n\tconsole.log(g[0](1));")).ok;
	assert compileToJSWithStd(withP(generic, "\tconst g: ((x: int32) => int32)[] = [id, p.pick];\n\tconsole.log(g[0](1));")).ok;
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
