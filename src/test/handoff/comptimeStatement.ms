import { compileToC, compileToJS, raiserErrors, refusedOnEveryBackend } from "../helpers";
import { env } from "std/process";
import { readFile, remove } from "std/fs";

test "comptimeStatement: a statement block that fails the check is a compile error at the block" {
	const narrowed = refusedOnEveryBackend("@comptime { const i: int32 = 300; console.log(`ct ${i as int8}`); }\nconsole.log(\"main\");", "cannot convert 300 to int8");
	assert narrowed == "", narrowed;
	const mistyped = refusedOnEveryBackend("@comptime { const s: string = 5; console.log(s); }\nconsole.log(\"main\");", "is not assignable to type 'string'");
	assert mistyped == "", mistyped;
}

test "comptimeStatement: a statement block that passes the check leaves nothing to compile" {
	const source = "@comptime { const n: int32 = 2; console.log(`ct ${n * 21}`); }\nconsole.log(\"main\");";
	const c = compileToC(source);
	assert c.ok, c.ok ? "" : c.error;
	const js = compileToJS(source);
	assert js.ok, js.ok ? "" : js.error;
	assert !js.value.includes("ct 42"), js.value;
	assert raiserErrors(source) == "", raiserErrors(source);
}

test "comptimeStatement: a block that fails the check is not run" {
	const source = "const x: int32 = @comptime { const s: string = 5; throw new Error(\"the body ran\"); };\nconsole.log(`${x}`);";
	const c = compileToC(source);
	assert !c.ok && c.error.includes("is not assignable to type 'string'"), c.ok ? "accepted" : c.error;
	assert !c.error.includes("the body ran"), c.error;
}

test "comptimeStatement: the output of a block, at the top level and inside a function, goes to the toolchain sink and not to the program's stderr" {
	const sink = "comptimeStatementSink.log";
	remove(sink);
	env.set("MSC_DIAGNOSTICS", sink);
	const source = "@comptime { const n: int32 = 2; console.log(`ct ${n * 21}`); }\nfunction work(): string { @comptime { const k: int32 = 3; console.log(`inner ${k}`); } return \"done\"; }\nconsole.log(`main ${work()}`);";
	const errors = raiserErrors(source);
	env.set("MSC_DIAGNOSTICS", "");
	const read = readFile(sink);
	const written = read.ok ? read.value : "unreadable";
	remove(sink);
	assert errors == "", errors;
	assert written == "ct 42\ninner 3\n", written;
}
