// The Windows I/O engine (the overlapped accept, receive and send, the directory watch, the request and OVERLAPPED
// pools, the poll) is std/io/engineIocp.cms, runtime/io/engineIOCP.c no longer exists and engineSelect.c holds no code. The
// program is emitted for the Windows target, so the pin reads the same C on every host.

import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const ENGINE_API = ["msIoEngineCreate", "msIoEngineDestroy", "msGetIoEngine", "msGetIoEngineIfExists", "msIoAccept", "msIoRecv",
	"msIoSend", "msIoSendString", "msFsWatchOpen", "msFsWatchLastError", "msIoWatchNext", "msFsWatchClose", "msFsWriteSettled",
	"msIoEngineCancelFd", "msIoEngineAddWakeFd", "msIoEngineWake", "msIoEnginePoll"];
const NET_PROGRAM = "import { createSocket, acceptAsync } from \"std/net\";\nconst c = await acceptAsync(createSocket());\nconsole.log(`${c}`);\n";
const WATCH_PROGRAM = "import { watch, nextChanges } from \"std/fs/watch\";\nconst w = watch(\".\");\nif (w.ok) console.log((await nextChanges(w.value)).paths.length);\n";

function definesIn(text: string, name: string): boolean {
	for (const line of text.split("\n")) {
		if (line.contains(` ${name}(`) && line.endsWith(") {") && !line.startsWith(" ") && !line.startsWith("\t")) return true;
	}
	return false;
}

function engineC(program: string, cpu: string): string {
	const root = cwd();
	const mscEnv = env.get("MSC");
	const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
	const at = `${root}/out/ioEngineIocpIsStd${cpu}`;
	removeAll(at);
	ensureDir(at);
	writeFile(`${at}/prog.ms`, program);
	const r = execFileResult(msc, ["build", `${at}/prog.ms`, "--os=windows", `--cpu=${cpu}`, "--emit=c", "--output=prog"], at);
	if (r.exitCode != 0) return "error: " + r.errorOutput;
	for (const mode of readDir(`${at}/out`)) {
		for (const file of readDir(`${at}/out/${mode}`)) {
			if (file.endsWith("ZioZengineU49ocpOcms.c")) {
				const text = readFile(`${at}/out/${mode}/${file}`);
				return text.ok ? text.value : "error: unreadable " + file;
			}
		}
	}
	return "error: no C unit ending ZioZengineU49ocpOcms.c";
}

test "ioEngineIocpIsStd: a program that awaits a socket gets every engine export from std/io/engineIocp.cms" {
	const c = engineC(NET_PROGRAM, "x86_64");
	assert !c.startsWith("error:"), c;
	for (const name of ENGINE_API) assert definesIn(c, name), `${name} is not defined by std/io/engineIocp.cms`;
	assert c.contains("GetQueuedCompletionStatusEx("), "the module does not read the completion port";
	assert c.contains("AcceptEx") || c.contains("SIO_GET_EXTENSION_FUNCTION_POINTER"), "the module does not load AcceptEx";
}

test "ioEngineIocpIsStd: a program that only watches a directory gets them on arm64, and at most the one known error-flag test" {
	const c = engineC(WATCH_PROGRAM, "aarch64");
	assert !c.startsWith("error:"), c;
	for (const name of ENGINE_API) assert definesIn(c, name), `${name} is not defined by std/io/engineIocp.cms`;
	assert c.contains("ReadDirectoryChangesW("), "the module does not arm the directory watch";
	const errTests = c.split("MS_UNLIKELY(msErr)").length - 1;
	assert errTests <= 1, `${errTests} calls in the IOCP engine test msErr, the C tested none: the one allowed is the finally the watch batch's string local gets beside its loop (~/metascript/.inbox/compiler/2026-12-10-a-scope-finally-tests-msErr-when-nothing-in-it-can-raise.md)`;
}

test "ioEngineIocpIsStd: runtime/io holds no IOCP engine or engine selection file" {
	assert !readFile(`${cwd()}/runtime/io/engineIOCP.c`).ok, "runtime/io/engineIOCP.c exists again";
	const selection = readFile(`${cwd()}/runtime/io/engineSelect.c`);
	const selectionText = selection.ok ? selection.value : "";
	assert !selectionText.contains("#include") && !selectionText.contains("msIoEngine"), "runtime/io/engineSelect.c holds code again";
	for (const module of ["net/index.cms", "fs/watch.cms"]) {
		const text = readFile(`${cwd()}/std/${module}`);
		assert text.ok;
		assert !(text.ok ? text.value : "").contains("engineSelect.c"), `std/${module} compiles engineSelect.c again`;
	}
}
