import { compileRaiser } from "../../compiler/compile";
import { newCliOptions } from "../../compiler/options";
import { RaiserModule } from "../../raiser/module";
import { execModule } from "../../raiser/vm";
import { runtimeHostRoutines } from "../../raiser/hostTable";
import { mkdirExclusive, removeAll, writeFile } from "std/fs";
import { tmpDir } from "std/os";

const RECURSION = `function down(n: int64): int64 { return down(n + 1) + 1; }
console.log("before");
try { down(0); } catch (e) { console.log("caught"); }
console.log("after");
`;

const CLOSURE = `let rec: (x: int64) => int64 = (x: int64): int64 => x;
rec = (x: int64): int64 => rec(x + 1) + 1;
console.log("before");
rec(0);
console.log("after");
`;

const CHAIN = `async function chain(depth: int32): Promise<int32> {
	if (depth == 0) return 1;
	return (await chain(depth - 1)) + 1;
}
`;

const ASYNC_PAST = CHAIN + `console.log("before");
console.log(\`\${await chain(20000)}\`);
console.log("after");
`;

const ASYNC_WITHIN = CHAIN + `console.log(\`\${await chain(3000)}\`);
`;

function compiled(source: string): RaiserModule {
	const dir = tmpDir() + "/ms-callDepth-" + String(Math.floor(Math.random() * 1000000000));
	if (!mkdirExclusive(dir).ok) throw new Error(`cannot create ${dir}`);
	try {
		const file = dir + "/main.ms";
		if (!writeFile(file, source).ok) throw new Error(`cannot write ${file}`);
		return compileRaiser(file, newCliOptions());
	} finally {
		removeAll(dir);
	}
}


test "runaway recursion ends the program with the named depth error, a catch does not run" {
	const vm = execModule(compiled(RECURSION), runtimeHostRoutines(), false);
	assert vm.output == "before\n", vm.output;
	assert vm.error.includes("call stack overflow (depth 32768)"), vm.error;
}

test "runaway recursion through a closure ends the program with the named depth error" {
	const vm = execModule(compiled(CLOSURE), runtimeHostRoutines(), false);
	assert vm.output == "before\n", vm.output;
	assert vm.error.includes("call stack overflow (depth 32768)"), vm.error;
}

test "an async chain past the depth ends the program with the named depth error" {
	const vm = execModule(compiled(ASYNC_PAST), runtimeHostRoutines(), false);
	assert vm.output == "before\n", vm.output;
	assert vm.error.includes("call stack overflow (depth 32768)"), vm.error;
}

test "a comptime run past the depth ends with the named depth error" {
	const vm = execModule(compiled(RECURSION), runtimeHostRoutines(), true);
	assert vm.output == "before\n", vm.output;
	assert vm.error.includes("call stack overflow (depth 32768)"), vm.error;
}

test "a 3000-link await chain stays within the depth" {
	const vm = execModule(compiled(ASYNC_WITHIN), runtimeHostRoutines(), false);
	assert vm.error == "", vm.error;
	assert vm.output == "3001\n", vm.output;
}
