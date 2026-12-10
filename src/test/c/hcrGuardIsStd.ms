// The --hcr crash guard, on POSIX (sigsetjmp) and on Windows (RtlCaptureContext and a vectored handler), with
// msHcrDefer and the module guard, is std/hcr/guard.cms, not runtime/hcr.c.
// Runtime behaviour: hcr cases `hcrStepCrash`, `hcrStepJoinCrash`, `hcrStepSpareCrash`, `hcrEngine`.

import { execFileResult, cwd, env, platform } from "std/process";
import { writeFile, ensureDir, removeAll, readDir, readFile } from "std/fs";

const GUARD = ["msHcrGuardRun", "msHcrGuardInit", "msHcrGuardProbe", "msHcrGuardText", "msHcrDefer"];
const PLATFORM_ONLY = ["sigsetjmp", "siglongjmp", "sigaction", "sigaltstack", "RtlCaptureContext", "RtlRestoreContext", "AddVectoredExceptionHandler"];

function definesIn(text: string, name: string): boolean {
	for (const line of text.split("\n")) {
		if (line.contains(` ${name}(`) && line.endsWith(") {") && !line.startsWith(" ") && !line.startsWith("\t")) return true;
	}
	return false;
}

function guardC(): string {
	const root = cwd();
	const mscEnv = env.get("MSC");
	const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
	const at = `${root}/out/hcrGuardIsStd`;
	removeAll(at);
	ensureDir(at);
	writeFile(`${at}/prog.ms`, "import { step } from \"std/hcr\";\nstep(() => { console.log(\"x\"); });\n");
	const r = execFileResult(msc, ["build", `${at}/prog.ms`, "--hcr", "--emit=c", "--output=prog"], at);
	if (r.exitCode != 0) return "error: " + r.errorOutput;
	for (const mode of readDir(`${at}/out`)) {
		for (const file of readDir(`${at}/out/${mode}`)) {
			if (file.endsWith("ZhcrZguardOcms.c")) {
				const text = readFile(`${at}/out/${mode}/${file}`);
				return text.ok ? text.value : "error: unreadable " + file;
			}
		}
	}
	return "error: no C unit ending ZhcrZguardOcms.c";
}

test "hcrGuardIsStd: std/hcr/guard.cms defines the guard entry points and takes the jump" {
	const c = guardC();
	assert !c.startsWith("error:"), c;
	for (const name of GUARD) assert definesIn(c, name), `${name} is not defined by std/hcr/guard.cms`;
	const capture = platform == "windows" ? "RtlCaptureContext(" : "sigsetjmp(";
	assert c.contains(capture), `std/hcr/guard.cms does not call ${capture}`;
}

test "hcrGuardIsStd: runtime/hcr.c holds no guard" {
	const kept = readFile(`${cwd()}/runtime/hcr.c`);
	assert kept.ok;
	const text = kept.ok ? kept.value : "";
	for (const name of PLATFORM_ONLY) assert !text.contains(name), `runtime/hcr.c still uses ${name}`;
	for (const name of GUARD) assert !text.contains(name), `runtime/hcr.c still names ${name}`;
}
