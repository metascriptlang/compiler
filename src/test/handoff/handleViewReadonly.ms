import { compileToCWithStd, compileProjectToJSWithStd } from "../helpers";

const HEAD = `import { Handle, VecBox } from "std/ffi";\nconst h = Handle.retain(new VecBox<int32>());\n`;

function bothBackends(body: string): string[] {
	const source = HEAD + body;
	const c = compileToCWithStd(source);
	const js = compileProjectToJSWithStd([{ entryPath: "test/view.ms", entrySource: source }], "test/view.ms");
	return [c.ok ? "" : c.error, js.startsWith("ERROR:") ? js : ""];
}

test "handleView: a store through the view's Span is refused, a read and Handle.set compile" {
	const refused = [
		"h.view((v: Readonly<Span<int32>>): void => { v[0] = 10; });",
		"h.view((v: Readonly<Span<int32>>): void => { v[0] += 10; });",
		"h.view((v: Span<int32>): void => { v[0] = 10; });",
	];
	for (const body of refused) {
		const errors = bothBackends(body);
		for (const e of errors) assert e != "", body;
		assert errors[0].contains("Span<int32>"), "C: " + body + "\n" + errors[0];
		assert errors[1].contains("Span<int32>"), "JS: " + body + "\n" + errors[1];
	}
	const legal = [
		"h.view((v: Readonly<Span<int32>>): void => { console.log(v.length); });",
		"h.set(0, 10);",
	];
	for (const body of legal) {
		const errors = bothBackends(body);
		assert errors[0] == "", "C: " + body + "\n" + errors[0];
		assert errors[1] == "", "JS: " + body + "\n" + errors[1];
	}
}
