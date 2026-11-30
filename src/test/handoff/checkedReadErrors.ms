import { compileToJSWithStd } from "../helpers";

test "checked reads: a JavaScript length change during iteration is a stop, not a thrown Error" {
	const cases = [
		{ source: "const xs: string[] = [\"a\", \"b\"]; for (const x of xs) { xs.pop(); }", raised: "unreachable: the length of the array changed while iterating over it\")" },
	];
	for (const item of cases) {
		const js = compileToJSWithStd(item.source);
		assert js.ok, js.error;
		assert js.value.contains(item.raised), item.source;
		assert !js.value.contains("throw new globalThis.Error(\"the length of the"), item.source;
	}
}

test "checked reads: JavaScript variant errors retain the discriminant identity" {
	for (const field of ["kind", "tag"]) {
		const source = "enum K { Num, Str } type Data = match (" + field + ": K) { K.Num => { value: float64 }, K.Str => { text: string }, }; class Box { data: Data = { " + field + ": K.Str, text: \"hello\" }; } function replace(box: Box): void { box.data = { " + field + ": K.Num, value: 1.5 }; } function read(box: Box): string { if (box.data." + field + " == K.Str) { replace(box); return box.data.text; } return \"\"; }";
		const js = compileToJSWithStd(source);
		assert js.ok, js.error;
		assert js.value.contains("using '" + field + " = \", K_toString"), field;
	}
}
