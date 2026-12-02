import { refusedOnEveryBackend, compileToC, compileToJS } from "../helpers";

const refusal = "to type 'never";

test "neverTypedField: a value written into a never field is refused on every backend" {
	const required = "interface A { id: string; t: never; }\nconst a: A = { id: \"x\", t: 1 };\nconsole.log(a.id);";
	assert refusedOnEveryBackend(required, refusal) == "", refusedOnEveryBackend(required, refusal);
	const optional = "interface A { id: string; t?: never; }\nconst a: A = { id: \"x\", t: 1 };\nconsole.log(a.id);";
	assert refusedOnEveryBackend(optional, refusal) == "", refusedOnEveryBackend(optional, refusal);
}

test "neverTypedField: a never field is declared without storage and a literal may omit the optional key" {
	const src = "interface A { id: string; blockedKey: never; u?: never; }\nconst a: A = { id: \"x\" } as A;\nconsole.log(a.id);";
	const c = compileToC(src);
	assert c.ok, c.error;
	assert !c.value.includes(" blockedKey;"), "never field stored";
	const js = compileToJS(src);
	assert js.ok, js.error;
}
