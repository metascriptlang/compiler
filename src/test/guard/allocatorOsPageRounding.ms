// INVARIANT: ULTRALOCK M10. When the OS page is larger than the heap's 4 KiB page (16 KiB on Apple
//   silicon, 64 KiB on some arm64 Linux), a discard of a range covers only the whole OS pages
//   inside it and never a byte outside it, and a reuse covers every OS page the range touches,
//   because madvise and mprotect refuse a range not aligned to the OS page and a page a discard
//   could not cover was never discarded. Read through the page layer std/core/system/heap/pages.cms
//   built into a probe program whose madvise, mprotect and sysconf are the fixture's: the fixture
//   answers the simulated OS page size and records the address and length of each call. The Windows
//   page source has no such rounding and passes unchecked.
// RED MEANS: a discard reached a byte outside its range or skipped an OS page wholly inside it, or
//   a reuse left an OS page its range touches unprotected-for-use, so a page the heap then writes
//   still faults or stays discarded.
import { cwd, env, execFileResult, platform } from "std/process";
import { ensureDir } from "std/fs";

const OS_PAGES = [4096, 16384, 65536];
const SHAPES = ["plain", "strict"];

if (platform != "windows") {
	const root = cwd();
	const mscEnv = env.get("MSC");
	const compiler = mscEnv != "" ? mscEnv : `${root}/msc`;
	const dir = `${root}/out/guardOsPageRounding`;
	if (!ensureDir(dir).ok) throw new Error(`cannot create ${dir}`);
	for (const shape of SHAPES) {
		const binary = `${dir}/probe-${shape}`;
		const flags = "-Dmadvise=msProbeMadvise -Dmprotect=msProbeMprotect -Dsysconf=msProbeSysconf" + (shape == "strict" ? " -DMS_HEAP_DISCARD_STRICT=1" : "");
		const built = execFileResult(compiler, ["build", `${root}/src/test/guard/fixtures/allocatorOsPageProbe.ms`, "--danger", "--lto=off", `--passC=${flags}`, `--output=${binary}`], root);
		if (!built.started || built.exitCode != 0) throw new Error(`allocator OS page probe (${shape}) did not build: ${built.output}${built.errorOutput}`);
		for (const osPage of OS_PAGES) {
			const run = execFileResult(binary, [`${osPage}`, shape], dir);
			if (!run.started || run.exitCode != 0 || !run.output.contains("GUARD-OK")) {
				throw new Error(`allocator OS page rounding failed: ${shape} pages, OS page ${osPage}: ${run.output}${run.errorOutput}`);
			}
		}
	}
}
console.log("GUARD-OK");
