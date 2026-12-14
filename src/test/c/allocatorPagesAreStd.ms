// The heap's page layer is std/core/system/heap/pages.cms, not runtime/allocatorPages.c: the std module's
// C defines the C-ABI names runtime/allocator.c calls, one set per page source, and no kept C defines them.
// Runtime behaviour: guards allocatorOsPageRounding, allocatorReturnsIdlePages, allocatorCoreContracts.

import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const HEAP_THREADS = ["msHeapTryAllocPages", "msHeapDeallocPages", "msHeapDiscardPages", "msHeapReusePages", "msHeapKeepFirstPage",
	"msHeapDropFirstPage", "msHeapResetPages", "msHeapOutOfMemory", "msHeapFreedTwice"];
const HEAP_BARE = ["msHeapTryAllocPages", "msHeapDeallocPages", "msHeapResetPages", "msHeapOutOfMemory", "msHeapFreedTwice"];
const BARE_ONLY_ABSENT = ["msHeapDiscardPages", "msHeapReusePages", "msHeapKeepFirstPage", "msHeapDropFirstPage"];

function definesIn(text: string, name: string): boolean {
	for (const line of text.split("\n")) {
		if (line.contains(` ${name}(`) && line.endsWith(") {") && !line.startsWith(" ") && !line.startsWith("\t")) return true;
	}
	return false;
}

function pagesC(suffix: string, flags: string[]): string {
	const root = cwd();
	const mscEnv = env.get("MSC");
	const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
	const at = `${root}/out/allocatorPagesAreStd/${suffix}`;
	removeAll(at);
	ensureDir(at);
	writeFile(`${at}/prog.ms`, "console.log(\"pages\");\n");
	const r = execFileResult(msc, ["build", `${at}/prog.ms`, "--emit=c", "--output=prog"].concat(flags), at);
	if (r.exitCode != 0) return "error: " + r.errorOutput;
	for (const mode of readDir(`${at}/out`)) {
		for (const file of readDir(`${at}/out/${mode}`)) {
			if (file.endsWith("ZheapZpagesOcms.c")) {
				const text = readFile(`${at}/out/${mode}/${file}`);
				return text.ok ? text.value : "error: unreadable " + file;
			}
		}
	}
	return "error: no C unit ending ZheapZpagesOcms.c";
}

test "allocatorPagesAreStd: the host's page source is defined by the std module's C" {
	const c = pagesC("host", []);
	assert !c.startsWith("error:"), c;
	for (const name of HEAP_THREADS) assert definesIn(c, name), `${name} is not defined by std/core/system/heap/pages.cms`;
}

test "allocatorPagesAreStd: Windows threads take VirtualAlloc, a hosted POSIX target takes mmap" {
	const windows = pagesC("windows", ["--os=windows"]);
	assert !windows.startsWith("error:"), windows;
	for (const name of HEAP_THREADS) assert definesIn(windows, name), `${name} is not defined for --os=windows`;
	assert windows.contains("VirtualAlloc(") && !windows.contains("mmap("), "the Windows page source is not VirtualAlloc";
	const linux = pagesC("linux", ["--os=linux"]);
	assert !linux.startsWith("error:"), linux;
	for (const name of HEAP_THREADS) assert definesIn(linux, name), `${name} is not defined for --os=linux`;
	assert linux.contains("mmap(") && linux.contains("MADV_DONTNEED") && !linux.contains("MADV_FREE_REUSABLE"), "the Linux page source is not mmap and MADV_DONTNEED";
}

test "allocatorPagesAreStd: a bare wasm32 target takes the wasm page source, a bare native one the arena of the kept C" {
	const wasm = pagesC("bareWasm", ["--os=bare", "--cpu=wasm32"]);
	assert !wasm.startsWith("error:"), wasm;
	for (const name of HEAP_BARE) assert definesIn(wasm, name), `${name} is not defined for bare wasm32`;
	for (const name of BARE_ONLY_ABSENT) assert !definesIn(wasm, name), `${name} is defined for bare wasm32`;
	assert wasm.contains("__builtin_wasm_memory_grow(") && wasm.contains("__heap_base"), "the bare wasm32 page source is not memory.grow over __heap_base";
	const native = pagesC("bareNative", ["--os=bare", "--cpu=amd64"]);
	assert !native.startsWith("error:"), native;
	for (const name of ["msHeapOutOfMemory", "msHeapFreedTwice"]) assert definesIn(native, name), `${name} is not defined for bare amd64`;
	for (const name of ["msHeapTryAllocPages", "msHeapDeallocPages", "msHeapResetPages"]) {
		assert !definesIn(native, name), `${name} is defined by the std module for bare amd64: the arena is the kept C's`;
	}
	assert !native.contains("MS_ARENA_SIZE"), "the std module holds the arena of bare amd64";
}

test "allocatorPagesAreStd: the kept C file of the page layer holds only the arena" {
	const kept = readFile(`${cwd()}/runtime/allocatorPages.c`);
	assert kept.ok;
	const text = kept.ok ? kept.value : "";
	for (const name of ["msHeapTryAllocPages", "msHeapDeallocPages", "msHeapResetPages"]) assert definesIn(text, name), `${name} is not defined by runtime/allocatorPages.c`;
	for (const name of ["msHeapDiscardPages", "msHeapReusePages", "msHeapKeepFirstPage", "msHeapDropFirstPage", "msHeapOutOfMemory", "msHeapFreedTwice"]) {
		assert !definesIn(text, name), `${name} is still defined by runtime/allocatorPages.c`;
	}
	for (const word of ["mmap(", "VirtualAlloc", "__heap_base", "madvise(", "mprotect("]) assert !text.contains(word), `${word} is still in runtime/allocatorPages.c`;
	assert text.contains("!MS_HEAP_THREADS") && text.contains("!defined(__wasm__)"), "the arena is not selected by the bare native shape alone";
}
