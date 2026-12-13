// The int64-handle selector API (std/runtime/selector.cms) calls the std selector backends directly and keeps its poll
// result buffer as its own thread-local: runtime/actor/selector.h holds declarations only and no kept C names the
// bridge. Runtime behaviour: corpus `selectorRegisterPollUnregister`.

import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const BRIDGE = ["msSelectorOpen", "msSelectorClose", "msSelectorAdd", "msSelectorModify", "msSelectorRemove", "msSelectorWait",
	"msSelectorEventFd", "msSelectorEventFlags", "_msEvtBuf"];

function emittedC(): string {
	const root = cwd();
	const mscEnv = env.get("MSC");
	const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
	const at = `${root}/out/selectorBridgeIsStd`;
	removeAll(at);
	ensureDir(at);
	writeFile(`${at}/prog.ms`, "import { createSelector, selectorPoll, eventFd, eventFlags } from \"std/runtime/selector\";\nconst s = createSelector();\nconsole.log(`${selectorPoll(s, 0)} ${eventFd(0)} ${eventFlags(0)}`);\n");
	const r = execFileResult(msc, ["build", `${at}/prog.ms`, "--emit=c", "--output=prog"], at);
	if (r.exitCode != 0) return "error: " + r.errorOutput;
	let all = "";
	for (const mode of readDir(`${at}/out`)) {
		for (const file of readDir(`${at}/out/${mode}`)) {
			if (!file.endsWith(".c")) continue;
			const text = readFile(`${at}/out/${mode}/${file}`);
			if (text.ok) all += text.value;
		}
	}
	return all;
}

function keptText(path: string): string {
	const file = readFile(`${cwd()}/${path}`);
	return file.ok ? file.value : `error: ${path} is unreadable`;
}

test "selectorBridgeIsStd: the emitted C reaches the std selector routines and no bridge name" {
	const c = emittedC();
	assert !c.startsWith("error:"), c;
	assert c.contains("msSelectorCreate("), "createSelector does not call msSelectorCreate";
	assert c.contains("msSelectorPoll("), "selectorPoll does not call msSelectorPoll";
	for (const name of BRIDGE) assert !c.contains(name), `the emitted C still names ${name}`;
}

test "selectorBridgeIsStd: selector.h declares and defines nothing, and no kept C names the bridge" {
	const header = keptText("runtime/actor/selector.h");
	assert !header.startsWith("error:"), header;
	assert !header.contains("static inline"), "runtime/actor/selector.h still has code";
	for (const path of ["runtime/actor/selector.h", "runtime/actor/actor.c", "runtime/hcrTls.h", "std/http/server.cms"]) {
		const text = keptText(path);
		assert !text.startsWith("error:"), text;
		for (const name of BRIDGE) assert !text.contains(name), `${name} is still in ${path}`;
	}
	assert !keptText("std/http/server.cms").contains("MS_SELECTOR_BRIDGE"), "std/http/server.cms still defines the bridge macro";
}
