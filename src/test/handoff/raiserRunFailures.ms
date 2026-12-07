import { execFileResult, cwd, env } from "std/process";
import { mkdirExclusive, removeAll, writeFile } from "std/fs";
import { tmpDir } from "std/os";

interface Ran {
	code: int32;
	stdout: string;
	stderr: string;
}

// The compiler under test is MSC: a test binary's own execPath is the runner, not msc.
function raiserRun(source: string): Ran {
	const compiler = env.get("MSC");
	if (compiler == "") throw new Error("set MSC to the msc binary under test");
	const dir = tmpDir() + "/ms-raiserRunFailures-" + String(Math.floor(Math.random() * 1000000000));
	if (!mkdirExclusive(dir).ok) throw new Error(`cannot create ${dir}`);
	try {
		const file = dir + "/main.ms";
		if (!writeFile(file, source).ok) throw new Error(`cannot write ${file}`);
		const r = execFileResult(compiler, ["run", "--target=raiser", file], cwd());
		if (!r.started || !r.pipeOk || r.signal != 0) throw new Error(`msc run did not run to an exit: ${r.output}${r.errorOutput}`);
		return { code: r.exitCode as int32, stdout: r.output, stderr: r.errorOutput };
	} finally {
		removeAll(dir);
	}
}

test "an uncaught throw prints its error on stderr and the program's output stays alone on stdout" {
	const r = raiserRun(`function fail(): void { throw new Error("uncaught boom"); }\nconsole.log("before");\nfail();\n`);
	assert r.code == 1;
	assert r.stdout == "before\n";
	assert r.stderr.includes("Error: unhandled exception: uncaught boom");
}

test "an unhandled rejection prints its error on stderr and exits 1" {
	const r = raiserRun(`async function fail(): Promise<void> { throw new Error("rejected boom"); }\nconsole.log("before");\nfail();\n`);
	assert r.code == 1;
	assert r.stdout == "before\n";
	assert r.stderr.includes("Error: unhandled rejection: rejected boom");
}

test "a site the Raiser cannot compile in the program's own code fails the compile, naming it on stderr" {
	const r = raiserRun(`@include("stdlib.h")\nextern function malloc(size: uint64): Ptr<void>;\nfunction unreached(p: Ptr<uint8>): uint8 { return p[1]; }\nconsole.log("ran");\nif (false) console.log(\`\${unreached(malloc(4) as Ptr<uint8>)}\`);\n`);
	assert r.code != 0;
	assert r.stdout == "";
	assert r.stderr.includes("cannot index a pointer past the element it addresses on the Raiser VM");
}

test "a second unsupported construct in the program's own code fails the compile too" {
	const r = raiserRun(`@include("stdlib.h")\nextern function malloc(size: uint64): Ptr<void>;\nconsole.log("ran");\nconst p = malloc(4) as Ptr<uint8>;\nconst q = p + 1;\n`);
	assert r.code != 0;
	assert r.stdout == "";
	assert r.stderr.includes("cannot apply '+' to a pointer");
}
