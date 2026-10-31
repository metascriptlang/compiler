import { compileToCWithStd, compileProjectToJSWithStd } from "../helpers";

const results = [
	"let v: Vec<int32> = [2, 1]; const r = v.reverse();",
	"let v: Vec<int32> = [2, 1]; const r = v.sort((a, b) => a - b);",
	"let v: Vec<int32> = [2, 1]; const r = v.fill(1);",
	"let v: Vec<number> = [2, 1]; const r = v.sort();",
	"let v: Vec<number> = [2, 1]; const r = v.reverse();",
	"let v: Vec<string> = [\"b\", \"a\"]; const r = v.sort();",
	"let v: Vec<string> = [\"b\", \"a\"]; const r = v.fill(\"z\");",
];

const statements = [
	"let v: Vec<int32> = [2, 1]; v.reverse(); v.sort((a, b) => a - b); v.fill(1);",
	"let v: Vec<number> = [2, 1]; v.sort(); v.reverse(); v.fill(1);",
	"let v: Vec<string> = [\"b\", \"a\"]; v.sort(); v.reverse(); v.fill(\"z\");",
];

test "the result of sort, reverse and fill on a Vec is judged the same on C and JS" {
	const accepted: string[] = [];
	for (const body of results) {
		const source = `function run(): void { ${body} } run();`;
		const c = compileToCWithStd(source);
		const js = compileProjectToJSWithStd([{ entryPath: "test/result.ms", entrySource: source }], "test/result.ms");
		if (c.ok != !js.startsWith("ERROR:")) accepted.push((c.ok ? "C accepts, JS refuses: " : "JS accepts, C refuses: ") + body);
	}
	assert accepted.length == 0, accepted.join(" | ");
}

test "sort, reverse and fill on a Vec compile as statements on C and JS alike" {
	for (const body of statements) {
		const source = `function run(): void { ${body} } run();`;
		const c = compileToCWithStd(source);
		const js = compileProjectToJSWithStd([{ entryPath: "test/result.ms", entrySource: source }], "test/result.ms");
		assert c.ok, c.ok ? "" : c.error;
		assert !js.startsWith("ERROR:"), js;
	}
}
