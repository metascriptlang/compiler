// E2E C: a @threadLocal module let is one copy per thread. Codegen gives it the thread storage class at its
// definition and at another module's extern, the checker refuses every shape whose value could differ from
// that promise, and a spawn may reach it because it is not module state that crosses threads. The one JS
// case sits here beside its C twin: there the same declaration is a module let, the target having one thread.
// The running consumer is corpus threadLocalKeepsEachThreadsValue.

import { compileToC, compileToCWithStd, compileToJS, compileProjectToC, MapEntry } from "../helpers";
import { setParserDefines, resetParserDefines } from "../../parser/context";
import { createDefineTable, applyDefineSwitch } from "../../compiler/defines";

const USE = "\nfunction bump(): int32 { hits += 1; return hits; }\nconst n = bump();\n";

function refusal(source: string): string {
	const c = compileToC(source);
	return c.ok ? "" : c.error;
}

test "C: a @threadLocal let is declared with the thread storage class" {
	const c = compileToC("@threadLocal let hits: int32;" + USE);
	assert c.ok, c.ok ? "" : c.error;
	assert c.value.contains("MS_THREAD_LOCAL int32_t hits"), c.value;
}

test "C: a plain module let keeps process storage" {
	const c = compileToC("let hits: int32 = 0;" + USE);
	assert c.ok, c.ok ? "" : c.error;
	assert !c.value.contains("MS_THREAD_LOCAL int32_t hits"), c.value;
}

test "C: a @threadLocal struct of numbers and pointers is accepted" {
	const c = compileToC("struct Rng { state: uint64; calls: int32; at: Ptr<void>; }\n@threadLocal let rng: Rng;\n"
		+ "function bump(): int32 { rng.calls += 1; return rng.calls; }\nconst n = bump();\n");
	assert c.ok, c.ok ? "" : c.error;
	assert c.value.contains("MS_THREAD_LOCAL Rng"), c.value;
}

test "C: a @threadLocal initializer is refused, since it would run on the main thread only" {
	const e = refusal("@threadLocal let hits: int32 = 3;" + USE);
	assert e.contains("a @threadLocal variable takes no initializer"), e;
	assert e.contains("'hits' starts at zero on every thread"), e;
}

test "C: @threadLocal on a const is refused" {
	const e = refusal("@threadLocal const hits: int32 = 3;\nconst n = hits;\n");
	assert e.contains("@threadLocal applies to a module-level let"), e;
}

test "C: a @threadLocal value that needs destroying is refused by type" {
	const text = refusal("@threadLocal let name: string;\nfunction read(): int32 { return name.length; }\nconst n = read();\n");
	assert text.contains("'name' is @threadLocal and cannot hold string"), text;
	const list = refusal("@threadLocal let xs: int32[];\nfunction read(): int32 { return xs.length; }\nconst n = read();\n");
	assert list.contains("'xs' is @threadLocal and cannot hold"), list;
}

test "C: @threadLocal takes no argument, no function and no local" {
	assert refusal("@threadLocal(\"x\") let hits: int32;" + USE).contains("@threadLocal takes no arguments");
	assert refusal("@threadLocal function f(): void {}\nf();\n").contains("@threadLocal applies to a module-level let");
	const local = refusal("function f(): int32 {\n\t@threadLocal let inner: int32;\n\treturn inner;\n}\nconst n = f();\n");
	assert local.contains("@threadLocal applies to a module-level let"), local;
}

test "C: a reader in another module declares an exported @threadLocal let extern with the thread storage class" {
	const entries: MapEntry[] = [
		{ entryPath: "test/lib.ms", entrySource: "@threadLocal export let hits: int32;\nexport function bump(): void { hits += 1; }\n" },
		{ entryPath: "test/main.ms", entrySource: "import { hits, bump } from \"./lib\";\nbump();\nconst n: int32 = hits;\n" },
	];
	const c = compileProjectToC(entries, "test/main.ms");
	assert c.contains("extern MS_THREAD_LOCAL int32_t hits"), c;
}

test "C: @threadLocal on a declaration list gives every variable the thread storage class" {
	const c = compileToC("@threadLocal let hits: int32, misses: int32;\nfunction bump(): int32 { hits += 1; misses += 2; return hits + misses; }\nconst n = bump();\n");
	assert c.ok, c.ok ? "" : c.error;
	assert c.value.contains("MS_THREAD_LOCAL int32_t hits"), c.value;
	assert c.value.contains("MS_THREAD_LOCAL int32_t misses"), c.value;
	const started = refusal("@threadLocal let hits: int32, misses: int32 = 3;\nconst n = hits + misses;\n");
	assert started.contains("'misses' starts at zero on every thread"), started;
}

test "C: an exported @threadLocal declaration list is extern with the thread storage class for every variable" {
	const entries: MapEntry[] = [
		{ entryPath: "test/lib.ms", entrySource: "@threadLocal export let hits: int32, misses: int32;\nexport function bump(): void { hits += 1; misses += 1; }\n" },
		{ entryPath: "test/main.ms", entrySource: "import { hits, misses, bump } from \"./lib\";\nbump();\nconst n: int32 = hits + misses;\n" },
	];
	const c = compileProjectToC(entries, "test/main.ms");
	assert c.contains("extern MS_THREAD_LOCAL int32_t hits"), c;
	assert c.contains("extern MS_THREAD_LOCAL int32_t misses"), c;
}

test "JS: a @threadLocal let is a module let, because the JS target has one thread" {
	const c = compileToJS("@threadLocal let hits: int32;\nfunction read(): int32 { return hits; }\nconst n = read();\n");
	assert c.ok, c.ok ? "" : c.error;
	assert c.value.contains("hits"), c.value;
}

test "C: a spawned thunk may reach a @threadLocal let and still not a plain one" {
	const body = "\nfunction bump(): int32 { hits += 1; return hits; }\n"
		+ "async function run(): Promise<int32> {\n\tconst a = spawn(() => bump());\n\treturn await a;\n}\nconst n = await run();\n";
	const local = compileToCWithStd("@threadLocal let hits: int32;" + body);
	assert local.ok, local.ok ? "" : local.error;
	const shared = compileToCWithStd("let hits: int32 = 0;" + body);
	assert !shared.ok;
	assert shared.error.contains("uses module-level 'hits'"), shared.error;
}

const C_ERRNO = " extern let cErr: int32 from \"errno\";\n";

test "C: a @threadLocal extern let names C's own thread-local and declares no storage" {
	const c = compileToC("@threadLocal" + C_ERRNO + "function fail(): int32 { cErr = 2; return cErr; }\nconst n = fail();\n");
	assert c.ok, c.ok ? "" : c.error;
	assert c.value.contains("(errno = 2)"), c.value;
	assert !c.value.contains("int32_t errno"), c.value;
}

test "C: a @threadLocal extern let inside a when block is accepted" {
	const defines = createDefineTable();
	applyDefineSwitch(defines, "-d:c");
	applyDefineSwitch(defines, "-d:cpu=amd64");
	setParserDefines(defines);
	const c = compileToC("when (c) {\n\t@threadLocal" + C_ERRNO + "}\nfunction fail(): int32 { cErr = 2; return cErr; }\nconst n = fail();\n");
	resetParserDefines();
	assert c.ok, c.ok ? "" : c.error;
	assert c.value.contains("(errno = 2)"), c.value;
}

test "C: a spawned thunk may write a @threadLocal extern let and still not a plain one" {
	const body = "async function run(): Promise<int32> {\n\tconst a = spawn(() => { cErr = 7; return cErr; });\n\treturn await a;\n}\nconst n = await run();\n";
	const local = compileToCWithStd("@threadLocal" + C_ERRNO + body);
	assert local.ok, local.ok ? "" : local.error;
	const shared = compileToCWithStd("extern let cErr: int32 from \"errno\";\n" + body);
	assert !shared.ok;
	assert shared.error.contains("mutable variable 'cErr' cannot be captured by spawn"), shared.error;
}

test "C: a @threadLocal extern let that needs destroying is refused by type, and an extern const is no thread-local" {
	const text = refusal("@threadLocal extern let name: string;\nfunction read(): int32 { return name.length; }\nconst n = read();\n");
	assert text.contains("'name' is @threadLocal and cannot hold string"), text;
	const fixed = refusal("@threadLocal extern const LIMIT: int32;\nconst n: int32 = LIMIT;\n");
	assert fixed.contains("@threadLocal applies to a module-level let"), fixed;
}
