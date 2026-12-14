import { checkProjectDiagnostics } from "../helpers";

function diagnostics(source: string): string[] {
	return checkProjectDiagnostics([{ entryPath: "src/main.ms", entrySource: source }], "src/main.ms");
}

const tableInTask = "import { createHostRoutines, addHostRoutine } from \"./raiser/hostRegistry\";\n"
	+ "import { RaiserValue } from \"./raiser/value\";\n"
	+ "import { HostCall } from \"./raiser/vm\";\n"
	+ "function made(): int32 {\n"
	+ "\tconst r = createHostRoutines();\n"
	+ "\taddHostRoutine(r, \"probe.one\", (call: HostCall, args: RaiserValue[]): RaiserValue => args[0], \"\");\n"
	+ "\treturn r.stamp;\n"
	+ "}\n"
	+ "const n = await spawn(() => made());\n"
	+ "console.log(`${n > 0}`);\n";

test "hostRoutinesOffThread: a spawn thunk may create a host routine table and add a routine to it" {
	const found = diagnostics(tableInTask);
	assert found.length == 0, found.join("\n");
}

const declaredInTask = "import { createHostRoutines, declareHostRoutine } from \"./raiser/hostRegistry\";\n"
	+ "function declared(): int32 {\n"
	+ "\tconst r = createHostRoutines();\n"
	+ "\tdeclareHostRoutine(r, \"ui.setStyle\", \"(int32) => int32\");\n"
	+ "\treturn r.entries.size as int32;\n"
	+ "}\n"
	+ "const n = await spawn(() => declared());\n"
	+ "console.log(`${n}`);\n";

test "hostRoutinesOffThread: a spawn thunk may declare a host routine in a table of its own" {
	const found = diagnostics(declaredInTask);
	assert found.length == 0, found.join("\n");
}
