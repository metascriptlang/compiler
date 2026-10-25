// Method shorthand in an object literal is the property with a function expression, so a
// function-expression rule is the shorthand's rule; the forms with no single meaning are refused.

import { compileToCWithStd, compileProjectToJSWithStd } from "../helpers";

function errorsOf(source: string): string {
	const c = compileToCWithStd(source);
	const js = compileProjectToJSWithStd([{ entryPath: "test/objectLiteralMethodShorthand.ms", entrySource: source }], "test/objectLiteralMethodShorthand.ms");
	if (c.ok && !js.startsWith("ERROR:")) return "";
	if (!c.ok && js.startsWith("ERROR:")) return c.error + "\n" + js;
	return "backends disagree: " + (c.ok ? "C ok" : c.error) + " / " + js;
}

function refusedOnBoth(errors: string, refusal: string): boolean {
	return errors.split(refusal).length - 1 == 2;
}

test "a method shorthand and its function-expression property are the same member" {
	const method = errorsOf("const o = { f(n: int32): int32 { return n + 1; } };\nconsole.log(o.f(1));\n");
	const property = errorsOf("const o = { f: function (n: int32): int32 { return n + 1; } };\nconsole.log(o.f(1));\n");
	assert method == "", method;
	assert property == "", property;
}

test "this in a method shorthand and in a function expression is refused with one message" {
	const refusal = "'this' in a function inside an object literal is not supported: write an arrow function or a class";
	const method = errorsOf("const o = { n: 1, f(): int32 { return this.n; } };\nconsole.log(o.f());\n");
	const property = errorsOf("const o = { n: 1, f: function (): int32 { return this.n; } };\nconsole.log(o.f());\n");
	assert refusedOnBoth(method, refusal), method;
	assert refusedOnBoth(property, refusal), property;
}

test "this outside a function in an object literal keeps the plain message" {
	const errors = errorsOf("const o = { n: this.x };\nconsole.log(o.n);\n");
	assert errors.indexOf("not supported: write an arrow function or a class") < 0, errors;
}

test "super in a method shorthand and in a function expression is refused with one message" {
	const refusal = "'super' in a function inside an object literal is not supported: write an arrow function or a class";
	const method = errorsOf("const o = { f(): int32 { return super.x; } };\nconsole.log(o.f());\n");
	const property = errorsOf("const o = { f: function (): int32 { return super.x; } };\nconsole.log(o.f());\n");
	assert refusedOnBoth(method, refusal), method;
	assert refusedOnBoth(property, refusal), property;
}

test "a generator method is refused" {
	const plain = errorsOf("const o = { *g(): Iterator<int32> { yield 1; } };\n");
	const async = errorsOf("const o = { async *g(): Iterator<int32> { yield 1; } };\n");
	assert plain.indexOf("A generator method in an object literal is not supported") >= 0, plain;
	assert async.indexOf("An async generator method in an object literal is not supported") >= 0, async;
}

test "a computed method name is refused" {
	const errors = errorsOf("const o = { [\"f\"](): int32 { return 1; } };\n");
	assert errors.indexOf("A computed method name is not supported") >= 0, errors;
}

test "a getter and a setter stay refused" {
	const getter = errorsOf("const o = { get x(): int32 { return 1; } };\n");
	const setter = errorsOf("const o = { set x(v: int32) {} };\n");
	assert getter != "", "getter parsed";
	assert setter != "", "setter parsed";
}

test "async as a property name keeps its property meaning" {
	const errors = errorsOf("const o = { async: 1, b: 2 };\nconst p = { async };\nconsole.log(o.async);\n");
	assert errors.indexOf("Parse:") < 0, errors;
}
