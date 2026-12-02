// The macOS file-watch exports are defined by std/io/engineReadiness.cms, not by a runtime C file; the watch is
// macOS-only, so the emitted-unit half runs on a macOS host. Runtime results: corpus fsWatch programs.

import { exists } from "std/fs";
import { platform } from "std/process";
import { builtModuleC } from "../helpers";

const signatures = [
	"int32_t msFsWatchLastError(void) {",
	"int32_t msFsWatchOpen(Engine__",
	"void* msIoWatchNext(Engine__",
	"int32_t msFsWriteSettled(msString path_p0) {",
	"void msFsWatchClose(int32_t handle_p0) {",
];

test "mac file watch: no runtime C file holds the watch engine" {
	assert !exists("runtime/io/engineWatchMac.c"), "runtime/io/engineWatchMac.c is back";
}

test "mac file watch: std/io/engineReadiness defines the watch exports" {
	if (platform != "darwin") return;
	const c = builtModuleC("macFsWatchInStd", "watch", `import { watch, closeWatch } from "std/fs/watch";\nconst o = watch("/tmp", false);\nif (o.ok) closeWatch(o.value);\n`, ["--danger"], "engineReadiness");
	assert !c.startsWith("error:"), c.slice(0, 400);
	for (const signature of signatures) assert c.includes(signature), `the unit does not define ${signature}`;
}
