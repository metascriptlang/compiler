import { execFileResult, cwd, exit, env, cmdExists, platform } from "std/process";
import { writeFile, ensureDir, removeAll, exists } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv == "" ? `${root}/msc` : mscEnv.startsWith(".") ? `${root}/${mscEnv}` : mscEnv;
const dir = `${root}/out/guardLibHostCreatesActorWithoutMsMain`;

const PROGRAM = `import { sleepAsync } from "std/core/promise";

actor B {
	take(v: int32): void {
		console.log("got " + v);
	}
}

@exportName("guardHostActor")
export function hostActor(): int32 {
	const b = new B();
	b.take(7);
	await sleepAsync(20);
	return 0;
}
`;
const HOST = `import ctypes, sys
lib = ctypes.CDLL(sys.argv[1])
lib.guardHostActor()
`;

if (platform == "windows" || !cmdExists("python3")) {
	console.log("GUARD-SKIP the host is a python3 ctypes script on a POSIX library");
	exit(0);
}

removeAll(dir);
ensureDir(dir);
writeFile(`${dir}/library.ms`, PROGRAM);
writeFile(`${dir}/host.py`, HOST);

const library = `${dir}/libguard${platform == "darwin" ? ".dylib" : ".so"}`;
const build = execFileResult(msc, ["build", "library.ms", "--danger", "--app=lib", `--output=${library}`], dir);
if (build.exitCode != 0 || !exists(library)) {
	console.log(`GUARD-FAIL build failed\n${build.output}${build.errorOutput}`);
	exit(1);
}
const run = execFileResult("python3", ["host.py", library], dir);
if (run.exitCode != 0 || run.output.trim() != "got 7") {
	console.log(`GUARD-FAIL a host that never ran MsMain exited ${run.exitCode} printing "${run.output.trim()}", expected "got 7"\n${run.errorOutput}`);
	exit(1);
}
console.log("GUARD-OK");
