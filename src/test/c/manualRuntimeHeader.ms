import { cwd, execFileCapture } from "std/process";
import { writeFile, mkdirExclusive, removeAll } from "std/fs";
import { tmpDir } from "std/os";

const SHARED_NAMES = `
static msClosure sameClosure(msClosure a, msClosure b) { return msClosureSame(a, b) ? a : b; }
static bool tookError(void) { return msErrTake(); }
static void movedOut(msClosure* c, int64_t* plain) { msClosureWasMoved(*c); msPlainWasMoved(*plain); }
static bool holds(uint64_t mask, int64_t tag) { return msVariantHolds(mask, tag); }
static void* cell(void) { void* p = msAllocTyped(8, NULL); msIncref(p); msDecref(p); return msHeader(p); }
`;

function compile(source: string, defines: string[]): string {
	const dir = tmpDir() + "/ms-manualRuntimeHeader-" + String(Math.floor(Math.random() * 1000000000));
	if (!mkdirExclusive(dir).ok) return `internal: cannot create ${dir}`;
	const file = dir + "/unit.c";
	if (!writeFile(file, source).ok) {
		removeAll(dir);
		return `internal: cannot write ${file}`;
	}
	const args = ["-std=gnu11", "-fsyntax-only", "-Werror=implicit-function-declaration", "-I", cwd()];
	for (const d of defines) args.push(d);
	args.push(file);
	const r = execFileCapture("cc", args);
	removeAll(dir);
	return r.ok ? "" : r.error.errorOutput + r.error.output + r.error.message;
}

test "a manual build's runtime header declares what the counting header declares for every memory manager" {
	assert compile("#include \"runtime/manual.h\"\n" + SHARED_NAMES, ["-DMSOS_BARE"]) == "";
	assert compile("#include \"runtime/core/system.h\"\n" + SHARED_NAMES, []) == "";
}

test "each memory manager refuses the other's build by name" {
	const counting = compile("#include \"runtime/manual.h\"\n#include \"runtime/drc.h\"\n", ["-DMSOS_BARE"]);
	assert counting.contains("runtime/drc.h is the counting memory manager");
	const manual = compile("#include \"runtime/manualMm.h\"\n", ["-DMSOS_BARE"]);
	assert manual.contains("runtime/manualMm.h is the manual memory manager");
}

test "the manual runtime is the runtime of a target with no OS: a hosted build is refused by name" {
	const hosted = compile("#include \"runtime/manual.h\"\n", []);
	assert hosted.contains("a hosted --mm=manual build takes the runtime of --mm=none");
}
