import { compileToJSWithStd } from "../helpers";

const GENERATOR = "function* g(): Generator<int32, void, void> { yield 1; }\n";

test "JS: a null-refused method read keeps its receiver by calling through it" {
	const js = compileToJSWithStd(GENERATOR + "const it = g();\nconst r = it.return!();\nconsole.log(r.done);");
	assert js.ok;
	assert js.value.contains(".call(it");
}

test "JS: an optional call carries its receiver the same way" {
	const js = compileToJSWithStd(GENERATOR + "const it = g();\nconst r = it.return?.();\nconsole.log(r == null);");
	assert js.ok;
	assert js.value.contains(".call(it");
}

test "JS: a receiver that is not a name is evaluated once and bound to a temporary" {
	const js = compileToJSWithStd(GENERATOR + "const r = g().return!();\nconsole.log(r.done);");
	assert js.ok;
	assert js.value.contains(".call(__once");
}
