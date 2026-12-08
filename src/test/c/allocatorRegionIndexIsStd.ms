// The heap region's trunk set, free-chunk index, metadata slab, split, big-chunk path, clock, receive side, batches, remote send's slow path, small-chunk relist and emptied note, thread-local region and
// its take and free paths are std/core/system/heap/regionIndex.cms, not runtime/allocator.c: the std module's C defines the names the kept allocator calls, and no function of it
// calls an allocation, string or raise routine, because the allocator runs before any of those can be reached
// and a check left on would raise, which allocates.
// Runtime behaviour: guards allocatorReturnsIdlePages, allocatorThreadRegions, allocatorCoreContracts.

import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const EXPORTS = ["msHeapRound", "msHeapContains", "msHeapInclude", "msHeapExclude", "msHeapSearchMapping", "msHeapInsertBig",
	"msHeapRemoveBigHead", "msHeapRemoveBig", "msHeapFindBig", "msHeapSetNextPrevSize", "msHeapUpdateNext", "msHeapSplit",
	"msHeapGetBig", "msHeapGetBigShelving", "msHeapReleaseBigSince", "msHeapReleaseBig", "msHeapDeallocBig", "msHeapRelistSmall", "msHeapNoteEmptied",
	"msHeapRemoveSmall", "msHeapShelveSmall", "msHeapShelveEmptied", "msHeapCheckFree", "msHeapRegionAlloc", "msHeapRegionCalloc", "msHeapRegionFree", "msHeapRegionTakeTracked"];
// A null store of a pointer field still emits memset(&field, 0, sizeof pointer) until the compiler stores null as a plain store; that one form is not the libc dependence this list is about.
const BARE_FORBIDDEN = ["memset(", "memcpy("];
const THREADED_EXPORTS = ["msHeapReadClock", "msHeapUnusedNow", "msHeapReturnable", "msHeapFreeDiscarded", "msHeapInsertUnused", "msHeapRearmDiscarded"];
const RECEIVE_EXPORTS = ["msHeapReceive", "msHeapPostBatches", "msHeapDropBatches", "msHeapSendFreeSlow", "msHeapRegionAlloc0", "msHeapReleaseRegion"];
const FORBIDDEN = ["msMemAlloc", "msAlloc", "msString", "msRealloc", "malloc(", "calloc(", "msRaise", "msErrorf", "msThrow", "printf("];

function definesIn(text: string, name: string): boolean {
	for (const line of text.split("\n")) {
		if (line.contains(` ${name}(`) && line.endsWith(") {") && !line.startsWith(" ") && !line.startsWith("\t")) return true;
	}
	return false;
}

function moduleC(suffix: string, flags: string[]): string {
	const root = cwd();
	const mscEnv = env.get("MSC");
	const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
	const at = `${root}/out/allocatorRegionIndexIsStd/${suffix}`;
	removeAll(at);
	ensureDir(at);
	writeFile(`${at}/prog.ms`, "console.log(\"region\");\n");
	const r = execFileResult(msc, ["build", `${at}/prog.ms`, "--emit=c", "--output=prog"].concat(flags), at);
	if (r.exitCode != 0) return "error: " + r.errorOutput;
	for (const mode of readDir(`${at}/out`)) {
		for (const file of readDir(`${at}/out/${mode}`)) {
			if (file.endsWith("ZheapZregionU49ndexOcms.c")) {
				const text = readFile(`${at}/out/${mode}/${file}`);
				return text.ok ? text.value : "error: unreadable " + file;
			}
		}
	}
	return "error: no C unit ending ZheapZregionU49ndexOcms.c";
}

function unitFault(c: string, label: string, threaded: boolean = true): string {
	if (c.startsWith("error:")) return c;
	if (threaded) for (const name of THREADED_EXPORTS.concat(RECEIVE_EXPORTS)) if (!definesIn(c, name)) return `${name} is not defined by std/core/system/heap/regionIndex.cms for ${label}`;
	for (const name of EXPORTS) if (!definesIn(c, name)) return `${name} is not defined by std/core/system/heap/regionIndex.cms for ${label}`;
	if (!threaded) for (const line of c.split("\n")) {
		if (line.contains("memset(&((*") && line.contains(", 0, sizeof(msHeap")) continue;
		for (const word of BARE_FORBIDDEN) if (line.contains(word)) return `the region index C for ${label} calls ${word}`;
	}
	for (const word of FORBIDDEN) if (c.contains(word)) return `the region index C for ${label} calls ${word}`;
	return "";
}

test "allocatorRegionIndexIsStd: the host's region index is defined by the std module's C and calls no allocation, string or raise routine" {
	assert unitFault(moduleC("host", []), "the host") == "", "the host";
	assert unitFault(moduleC("release", ["--release"]), "--release") == "", "--release";
}

test "allocatorRegionIndexIsStd: Windows, Linux and bare wasm32 have the module too" {
	assert unitFault(moduleC("windows", ["--os=windows"]), "--os=windows") == "", "--os=windows";
	assert unitFault(moduleC("linux", ["--os=linux"]), "--os=linux") == "", "--os=linux";
	assert unitFault(moduleC("bareWasm", ["--os=bare", "--cpu=wasm32"]), "bare wasm32", false) == "", "bare wasm32";
}

test "allocatorRegionIndexIsStd: the kept allocator calls the module and defines none of it" {
	const kept = readFile(`${cwd()}/runtime/allocator.c`);
	assert kept.ok;
	const text = kept.ok ? kept.value : "";
	for (const name of EXPORTS.concat(THREADED_EXPORTS).concat(RECEIVE_EXPORTS)) assert !definesIn(text, name), `${name} is still defined by runtime/allocator.c`;
	for (const name of ["msHeapRemoveSmall", "msHeapShelveSmall", "msHeapShelveEmptied", "msHeapCheckFree"]) assert !definesIn(text, name), `${name} is still defined by runtime/allocator.c`;
	for (const name of ["msHeapAcquire", "msHeapUnattached", "msHeapTakeBigAt", "msHeapTakeBig", "msHeapTakeCell", "msHeapTakeSlow", "msHeapTakeSmall", "msHeapOpenSmall", "msHeapLinkHome", "msHeapPutHome",
		"msHeapFreeRemote", "msHeapFreeSlow", "msHeapCallocSlow", "msHeapTakeZeroed", "msHeapLinkPrevIfChanged"]) assert !text.contains(name), `${name} is still in runtime/allocator.c`;
	for (const name of ["msHeapMetadata", "msHeapFindTrunk", "msHeapMapping", "msHeapRemoveBigFrom", "msHeapRequest", "msHeapNowMs", "msHeapClockOfBigOp", "msHeapJoinedSince", "msHeapGetBigShelvingBody", "msHeapReleaseBigSinceBody",
		"msHeapInsertSmall", "msHeapPushBatch", "msHeapTakeBatches", "msHeapReuseBatch", "msHeapOpenBatch", "msHeapPostBatch", "msHeapNewBatch", "msHeapEndRun", "msHeapFreeOwnedBig"]) assert !text.contains(`${name}(`), `${name} is still in runtime/allocator.c`;
}
