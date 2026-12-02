// The macOS file-watch exports are defined by std/io/engineReadiness.cms, not by a runtime C file; the watch is
// macOS-only, so the emitted-unit half runs on a macOS host. Runtime results: corpus fsWatch programs.

import { exists, writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";
import { platform, execFileResult, cwd, env } from "std/process";

const signatures = [
	"int32_t msFsWatchLastError(void)",
	"int32_t msFsWatchOpen(Engine__",
	"void* msIoWatchNext(Engine__",
	"int32_t msFsWriteSettled(msString path_p0)",
	"void msFsWatchClose(int32_t handle_p0)",
];

function defines(c: string, prefix: string): boolean {
	for (const line of c.split("\n")) {
		if (line.startsWith(prefix) && line.endsWith(") {")) return true;
	}
	return false;
}

function engineUnitC(): string {
	const root = cwd();
	const mscEnv = env.get("MSC");
	const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
	const at = `${root}/out/macFsWatchInStd`;
	removeAll(at);
	ensureDir(at);
	writeFile(`${at}/prog.ms`, `import { watch, closeWatch } from "std/fs/watch";\nconst o = watch("/tmp", false);\nif (o.ok) closeWatch(o.value);\n`);
	const r = execFileResult(msc, ["build", `${at}/prog.ms`, "--emit=c", "--output=prog", "--danger"], at);
	if (r.exitCode != 0) return "error: " + r.errorOutput;
	for (const mode of readDir(`${at}/out`)) {
		for (const file of readDir(`${at}/out/${mode}`)) {
			if (file.endsWith("ZengineU52eadinessOcms.c")) {
				const text = readFile(`${at}/out/${mode}/${file}`);
				return text.ok ? text.value : "error: unreadable " + file;
			}
		}
	}
	return "error: no C unit ending ZengineU52eadinessOcms.c";
}

test "mac file watch: no runtime C file holds the watch engine" {
	assert !exists("runtime/io/engineWatchMac.c"), "runtime/io/engineWatchMac.c is back";
}

test "mac file watch: std/io/engineReadiness defines the watch exports" {
	if (platform != "darwin") return;
	const c = engineUnitC();
	assert !c.startsWith("error:"), c.slice(0, 400);
	for (const signature of signatures) assert defines(c, signature), `the unit does not define ${signature}`;
}
