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

function readInTask(imports: string, expr: string): string {
	return `${imports}\nconst n = await spawn((): int64 => ${expr});\nconsole.log(\`\${n}\`);\n`;
}

test "hostRoutinesOffThread: a spawn thunk may take a one-character string of the VM" {
	const found = diagnostics(readInTask(`import { asciiCharString } from "./raiser/value";`, "asciiCharString(65).intVal"));
	assert found.length == 0, found.join("\n");
}

test "hostRoutinesOffThread: a spawn thunk may read the operand kinds of an opcode" {
	const found = diagnostics(readInTask(`import { operandKind, RaiserOpcode } from "./raiser/bytecode";`, "operandKind(RaiserOpcode.Halt, 0) as int64"));
	assert found.length == 0, found.join("\n");
}

test "hostRoutinesOffThread: a spawn thunk may note a host call in a table of its own" {
	const found = diagnostics("import { HostCapability, createHostRoutines, noteComptimeHostCall } from \"./raiser/hostRegistry\";\n"
		+ "function noted(): int32 {\n"
		+ "\tconst r = createHostRoutines();\n"
		+ "\tnoteComptimeHostCall(r, HostCapability.Pure, \"msBuildOption\");\n"
		+ "\treturn r.unrecordedCalls;\n"
		+ "}\n"
		+ "const n = await spawn(() => noted());\n"
		+ "console.log(`${n}`);\n");
	assert found.length == 0, found.join("\n");
}

test "hostRoutinesOffThread: a spawn thunk building the runtime host table reads no module-level argv: the argv bridge reads the process argv" {
	const found = diagnostics(readInTask(`import { runtimeHostRoutines } from "./raiser/hostTable";`, "runtimeHostRoutines().stamp as int64"));
	assert found.filter((m: string): boolean => m.indexOf("_bridgeMsProcessArgv") >= 0).length == 0, found.join("\n");
}

test "hostRoutinesOffThread: a spawn thunk may register the bigint kernels, whose bridges are built from Sendable operations" {
	const found = diagnostics("import { createHostRoutines } from \"./raiser/hostRegistry\";\n"
		+ "import { registerBigIntKernels } from \"./raiser/bigintHost\";\n"
		+ "function registered(): int32 {\n"
		+ "\tconst r = createHostRoutines();\n"
		+ "\tregisterBigIntKernels(r);\n"
		+ "\treturn r.entries.size as int32;\n"
		+ "}\n"
		+ "const n = await spawn(() => registered());\n"
		+ "console.log(`${n}`);\n");
	assert found.length == 0, found.join("\n");
}

function namesMetaHandleTable(found: string[]): string[] {
	return found.filter((m: string): boolean => m.indexOf("_boundSyms") >= 0 || m.indexOf("_boundTypes") >= 0 || m.indexOf("_bakedSyms") >= 0 || m.indexOf("_bakedTypes") >= 0);
}

const readsHandles = "import { createArrayHeap, createStructHeap, heapAllocObject } from \"./raiser/value\";\n"
	+ "import { boundSymOfObject, boundTypeOfObject } from \"./compiler/meta/bridge\";\n"
	+ "function unbound(): int64 {\n"
	+ "\tconst objHeap = createStructHeap();\n"
	+ "\tconst arrHeap = createArrayHeap();\n"
	+ "\tconst h = heapAllocObject(objHeap);\n"
	+ "\treturn boundSymOfObject(arrHeap, objHeap, h) == null && boundTypeOfObject(arrHeap, objHeap, h) == null ? 1 : 0;\n"
	+ "}\n"
	+ "const n = await spawn((): int64 => unbound());\n"
	+ "console.log(`${n}`);\n";

test "hostRoutinesOffThread: a spawn thunk may read the bound symbol and type of a macro node, whose handles live in the table its heap holds" {
	const found = diagnostics(readsHandles);
	const named = namesMetaHandleTable(found);
	assert named.length == 0, named.join("\n");
}
