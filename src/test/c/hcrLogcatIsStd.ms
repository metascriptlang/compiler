// The Android logcat pump of an --hcr core (stdout and stderr through pipes into __android_log_write) is
// std/hcr/engine.cms, not runtime/hcr.c.
// Build: hcr case `hcrAndroidImages` links the core image for x86_64 and aarch64 with the NDK.

import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readDir, readFile } from "std/fs";

function engineC(): string {
	const root = cwd();
	const mscEnv = env.get("MSC");
	const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
	const at = `${root}/out/hcrLogcatIsStd`;
	removeAll(at);
	ensureDir(at);
	writeFile(`${at}/prog.ms`, "import { reload } from \"std/hcr\";\nreload();\n");
	const r = execFileResult(msc, ["build", `${at}/prog.ms`, "--hcr", "--os=android", "--cpu=aarch64", "--cc=clang", "--emit=c", "--output=prog"], at);
	if (r.exitCode != 0) return "error: " + r.errorOutput;
	for (const mode of readDir(`${at}/out`)) {
		for (const file of readDir(`${at}/out/${mode}`)) {
			if (file.endsWith("ZhcrZengineOcms.c")) {
				const text = readFile(`${at}/out/${mode}/${file}`);
				return text.ok ? text.value : "error: unreadable " + file;
			}
		}
	}
	return "error: no C unit ending ZhcrZengineOcms.c";
}

test "hcrLogcatIsStd: the Android engine pumps stdout and stderr into logcat from std" {
	const c = engineC();
	assert !c.startsWith("error:"), c;
	for (const word of ["\"__android_log_write\"", "\"liblog.so\"", "pthread_create(", "pthread_join(", "dup2(", "atexit("]) assert c.contains(word), `std/hcr/engine.cms for Android does not use ${word}`;
	assert !c.contains("msHcrLogToLogcat"), "std/hcr/engine.cms still calls the C pump msHcrLogToLogcat";
}

test "hcrLogcatIsStd: runtime/hcr.c holds no logcat pump" {
	const kept = readFile(`${cwd()}/runtime/hcr.c`);
	assert kept.ok;
	const text = kept.ok ? kept.value : "";
	for (const word of ["__ANDROID__", "msHcrLogToLogcat", "__android_log_write", "pthread_create"]) assert !text.contains(word), `runtime/hcr.c still names ${word}`;
}
