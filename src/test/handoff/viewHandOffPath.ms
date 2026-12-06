import { compileToCWithStd, compileProjectToJSWithStd } from "../helpers";

const HEAD = "struct H { v: Vec<string>; w: Vec<string>; tag: int32 }\nstruct Outer { h: H; k: int32 }\nclass Box { items: Vec<string> = []; }\n"
	+ "let kept: string[] = [];\n"
	+ "function drop(sink v: Vec<string>): void { kept.push(`${v.length}`); }\n"
	+ "function keep(sink v: string): void { kept.push(v); }\n";

const MAKE = "let h: H = { v: [\"a\" + String(1)], w: [\"b\"], tag: 1 };";

function compiles(body: string): string {
	const source = HEAD + `function run(): int32 { ${body} } run();`;
	const c = compileToCWithStd(source);
	const js = compileProjectToJSWithStd([{ entryPath: "test/handoff.ms", entrySource: source }], "test/handoff.ms");
	if (c.ok && !js.startsWith("ERROR:")) return "";
	if (!c.ok && js.startsWith("ERROR:")) return c.error + "\n" + js;
	return "backends disagree: " + (c.ok ? "C ok" : c.error) + " / " + js;
}

function refusedWith(body: string, needle: string): boolean {
	const errors = compiles(body);
	return errors != "" && !errors.startsWith("backends disagree") && errors.split(needle).length >= 3;
}

test "an implicit hand-off of a Vec field or inner Vec is refused while a view reads its buffer" {
	const refused = [
		`${MAKE} const sp: Span<string> = h.v; drop(h.v); return sp[0].length as int32;`,
		`${MAKE} const sp: Span<string> = h.v; { const o = h.v; kept.push(\`\${o.length}\`); } return sp[0].length as int32;`,
		"let rows: Vec<Vec<string>> = [[\"a\" + String(1)], [\"b\"]]; const sp: Span<string> = rows[0]; drop(rows[0]); return sp[0].length as int32;",
		"let rows: Vec<Vec<string>> = [[\"a\" + String(1)], [\"b\"]]; const sp: Span<string> = rows[0]; { const o = rows[0]; kept.push(`${o.length}`); } return sp[0].length as int32;",
		"let o: Outer = { h: { v: [\"a\" + String(1)], w: [], tag: 1 }, k: 0 }; const sp: Span<string> = o.h.v; drop(o.h.v); return sp[0].length as int32;",
	];
	for (const body of refused) {
		assert refusedWith(body, "is potentially changed at"), body;
	}
}

test "a hand-off that no live view reads, or that moves no buffer, still compiles" {
	const accepted = [
		`${MAKE} const sp: Span<string> = h.v; drop(h.w); return sp[0].length as int32;`,
		`${MAKE} const sp: Span<string> = h.v; const n = sp[0].length as int32; drop(h.v); return n;`,
		`${MAKE} drop(h.v); return 0;`,
		"let rows: Vec<Vec<string>> = [[\"a\" + String(1)], [\"b\"]]; let other: Vec<Vec<string>> = [[\"c\" + String(1)]]; const sp: Span<string> = other[0]; drop(rows[0]); return sp[0].length as int32;",
		"let names: Vec<string> = [\"a\" + String(1), \"b\"]; const sp: Span<string> = names; keep(names[0]); return sp.length as int32;",
		"const b = new Box(); b.items = [\"a\" + String(1)]; const sp: Span<string> = b.items; return sp[0].length as int32;",
	];
	for (const body of accepted) {
		assert compiles(body) == "", body;
	}
}
