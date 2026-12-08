import { compileToC } from "../helpers";

const HEAD = `type Fn = CFunction<(x: int32) => int32>;
struct Ops { run: Fn; n: int32; name: string }
function triple(x: int32): int32 { return x * 3; }
function four(): int32 { return 4; }
`;

function emitted(body: string): string {
	const c = compileToC(HEAD + body);
	return c.ok ? c.value : "error: " + c.error;
}

function initStoresTo(code: string, name: string): int32 {
	let stores = 0;
	for (const line of code.split("\n")) {
		if (line.startsWith("  " + name) && line.includes(" = ")) stores += 1;
	}
	return stores;
}

function definition(code: string, name: string): string {
	for (const line of code.split("\n")) {
		if (line.startsWith("Ops__") && line.includes(" " + name) && line.includes(" = {")) return line;
	}
	return "";
}

test "C: a module const struct of a function address, a number and a string is a static initializer with no init store" {
	const c = emitted("const TABLE: Ops = { run: triple, n: 7, name: \"tbl\" };\nconsole.log(TABLE.run(TABLE.n));\n");
	assert !c.startsWith("error: "), c.slice(0, 400);
	const def = definition(c, "TABLE__");
	assert def.includes(".run = triple__") && def.includes(".n = 7") && def.includes(".name = MS_STRING_LIT"), c;
	assert initStoresTo(c, "TABLE__") == 0, c;
}

test "C: a module const struct whose field is computed at start is still assigned at init" {
	const c = emitted("const TABLE: Ops = { run: triple, n: four(), name: \"tbl\" };\nconsole.log(TABLE.run(TABLE.n));\n");
	assert !c.startsWith("error: "), c.slice(0, 400);
	assert definition(c, "TABLE__") == "", c;
	assert initStoresTo(c, "TABLE__") == 1, c;
}

test "C: a module const struct holding a closure field is still assigned at init" {
	const c = compileToC("struct Hook { f: (x: int32) => int32; n: int32 }\nconst H: Hook = { f: (x: int32): int32 => x + 1, n: 2 };\nconsole.log(H.f(H.n));\n");
	assert c.ok, c.error;
	let stores = 0;
	for (const line of c.value.split("\n")) {
		if (line.startsWith("  H__") && line.includes(" = ")) stores += 1;
	}
	assert stores == 1, c.value;
}
