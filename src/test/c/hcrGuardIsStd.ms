// The POSIX half of the --hcr crash guard, with msHcrDefer and the module guard, is std/hcr/guard.cms,
// not runtime/hcr.c: only the Windows half (RtlCaptureContext, the vectored handler) stays C.
// Runtime behaviour: hcr cases `hcrStepCrash`, `hcrStepJoinCrash`, `hcrStepSpareCrash`, `hcrEngine`.

import { execFileResult, cwd, env, platform } from "std/process";
import { writeFile, ensureDir, removeAll, readDir, readFile } from "std/fs";

const GUARD = ["msHcrGuardRun", "msHcrGuardInit", "msHcrGuardProbe", "msHcrGuardText", "msHcrDefer"];
const POSIX_ONLY = ["sigsetjmp", "siglongjmp", "sigaction", "sigaltstack"];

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
	if (platform == "windows") return;
	const c = guardC();
	assert !c.startsWith("error:"), c;
	for (const name of GUARD) assert definesIn(c, name), `${name} is not defined by std/hcr/guard.cms`;
	assert c.contains("sigsetjmp("), "std/hcr/guard.cms does not call sigsetjmp";
}

test "hcrGuardIsStd: runtime/hcr.c holds no signal guard and keeps the module guard only behind _WIN32" {
	const kept = readFile(`${cwd()}/runtime/hcr.c`);
	assert kept.ok;
	const text = kept.ok ? kept.value : "";
	for (const name of POSIX_ONLY) assert !text.contains(name), `runtime/hcr.c still uses ${name}`;
	const windows = text.indexOf("#if defined(_WIN32)\n/* Windows resumes");
	assert windows >= 0, "the Windows guard block moved";
	for (const name of GUARD) assert !definesIn(text.slice(0, windows), name), `${name} is defined by runtime/hcr.c outside the Windows block`;
}
