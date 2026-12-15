import { execFileResult, cwd, exit, env, cmdExists, platform } from "std/process";
import { writeFile, ensureDir, removeAll, exists } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv == "" ? `${root}/msc` : mscEnv.startsWith(".") ? `${root}/${mscEnv}` : mscEnv;
const dir = `${root}/out/guardLibraryCompilesRuntimeSourceOnce`;

const API = "guardRuntimeOnceAnswer";
const SHIM_SOURCE = `#include "shim.h"
int shimAnswer(void) { return 42; }
`;
const HOST = `import ctypes, sys
lib = ctypes.CDLL(sys.argv[1])
print(lib.${API}())
lib.msDrainAtExit()
print(lib.msReportOrphanFailures())
lib.MsDestroyGlobals()
`;

interface Variant {
	name: string;
	header: string;
	program: string;
}

const VARIANTS: Variant[] = [
	{
		name: "header",
		header: `#include "runtime/core/string.h"
int shimAnswer(void);
`,
		program: `import { shimAnswer } from "./shim.h";
@compile("./shim.c");

@exportName("${API}")
export function answer(): int32 {
	return shimAnswer();
}
`,
	},
	{
		name: "compile",
		header: `int shimAnswer(void);
`,
		program: `import { shimAnswer } from "./shim.h";
@compile("./shim.c");
@compile("runtime/allocator.c");

@exportName("${API}")
export function answer(): int32 {
	return shimAnswer();
}
`,
	},
];

if (platform == "windows") {
	console.log("GUARD-SKIP the library is loaded through python3 ctypes on POSIX hosts only");
	exit(0);
}

let failed = 0;
for (const v of VARIANTS) {
	const at = `${dir}/${v.name}`;
	removeAll(at);
	ensureDir(at);
	writeFile(`${at}/shim.h`, v.header);
	writeFile(`${at}/shim.c`, SHIM_SOURCE);
	writeFile(`${at}/library.ms`, v.program);
	writeFile(`${at}/host.py`, HOST);
	writeFile(`${at}/main.ms`, `import { answer } from "./library";\nconsole.log(answer());\n`);

	const program = execFileResult(msc, ["build", "main.ms", "--output=program"], at);
	const ran = program.exitCode == 0 ? execFileResult(`${at}/program`, [], at) : program;
	if (ran.exitCode != 0 || ran.output.trim() != "42") {
		console.log(`GUARD-FAIL ${v.name}: the executable control exited ${ran.exitCode} printing "${ran.output.trim()}", expected "42"\n${ran.errorOutput}`);
		failed = failed + 1;
		continue;
	}

	const library = `${at}/libguard${platform == "darwin" ? ".dylib" : ".so"}`;
	const build = execFileResult(msc, ["build", "library.ms", "--app=lib", `--output=${library}`], at);
	if (build.exitCode != 0 || !exists(library)) {
		console.log(`GUARD-FAIL ${v.name}: the library build exited ${build.exitCode}\n${build.output}${build.errorOutput}`);
		failed = failed + 1;
		continue;
	}
	if (cmdExists("python3")) {
		const run = execFileResult("python3", ["host.py", library], at);
		if (run.exitCode != 0 || run.output.trim() != "42\n0") {
			console.log(`GUARD-FAIL ${v.name}: a host loading the library exited ${run.exitCode} printing ${JSON.stringify(run.output)}, expected "42" then "0"; stderr ${JSON.stringify(run.errorOutput)}`);
			failed = failed + 1;
		}
	}
}

if (failed != 0) exit(1);
console.log("GUARD-OK");
