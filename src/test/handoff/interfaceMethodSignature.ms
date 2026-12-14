// An interface member written as a method signature is the function-typed property of the
// same name, so every property rule applies to it; the forms with no single meaning are refused.

import { compileToCWithStd, compileProjectToJSWithStd } from "../helpers";

const PRELUDE = "class Ev { a: int32 = 1; }\nclass MouseEv extends Ev { x: float64 = 2.5; }\n";

function errorsOf(source: string): string {
	const c = compileToCWithStd(source);
	const js = compileProjectToJSWithStd([{ entryPath: "test/interfaceMethodSignature.ms", entrySource: source }], "test/interfaceMethodSignature.ms");
	if (c.ok && !js.startsWith("ERROR:")) return "";
	if (!c.ok && js.startsWith("ERROR:")) return c.error + "\n" + js;
	return "backends disagree: " + (c.ok ? "C ok" : c.error) + " / " + js;
}

function refusedOnBoth(errors: string, refusal: string): boolean {
	return errors.split(refusal).length - 1 == 2;
}

test "a method signature and its property form are the same member" {
	const method = errorsOf("interface P { onPress(): void; label?(n: int32): string; }\nconst p: P = { onPress: () => {} };\np.onPress();\n");
	const property = errorsOf("interface P { onPress: () => void; label?: (n: int32) => string; }\nconst p: P = { onPress: () => {} };\np.onPress();\n");
	assert method == "", method;
	assert property == "", property;
}

test "a generic method signature is refused" {
	const errors = errorsOf("interface G { m<T>(x: T): T; }\n");
	assert errors.indexOf("Generic method signature 'm<...>(...)'") >= 0, errors;
}

test "two signatures of one name are refused" {
	const errors = errorsOf("interface G { m(x: int32): int32; m(x: string): string; }\n");
	assert errors.indexOf("Overloaded method signature 'm'") >= 0, errors;
}

test "a method signature and a property of one name are refused in either order" {
	const first = errorsOf("interface G { m(): void; m: int32; }\n");
	const second = errorsOf("interface G { m: int32; m(): void; }\n");
	assert first.indexOf("collides with the method signature") >= 0, first;
	assert second.indexOf("collides with the property") >= 0, second;
}

test "a method signature needs a return type" {
	const errors = errorsOf("interface G { m(x: int32); }\n");
	assert errors.indexOf("A method signature needs a return type") >= 0, errors;
}

test "a handler with a narrower parameter is refused through a method signature and a property alike" {
	const refusal = "parameter 'e' takes MouseEv, but the expected function passes it Ev";
	const method = errorsOf(PRELUDE + "interface H { f(e: Ev): void; }\nconst h: H = { f: (e: MouseEv) => { console.log(e.x); } };\n");
	const property = errorsOf(PRELUDE + "interface H { f: (e: Ev) => void; }\nconst h: H = { f: (e: MouseEv) => { console.log(e.x); } };\n");
	assert refusedOnBoth(method, refusal), method;
	assert refusedOnBoth(property, refusal), property;
}

test "a class method does not satisfy the interface member and the error names the property form" {
	const errors = errorsOf("interface P { onPress(): void; }\nclass B { onPress(): void {} }\nconst p: P = new B();\n");
	assert refusedOnBoth(errors, "write 'onPress' in B as the property `onPress = () => ...`"), errors;
}

test "a function keyword before a method signature is refused" {
	const errors = errorsOf("interface S { id: string; function serialize(): string; }\n");
	assert errors.indexOf("'function serialize(...)' does not belong in interface") >= 0, errors;
}

test "an implements clause refused for a method names the property form" {
	const errors = errorsOf("interface Shape { area(): number; }\nclass Sq implements Shape { area(): number { return 4; } }\n");
	assert refusedOnBoth(errors, "write it as the property `area = () => ...`"), errors;
}
