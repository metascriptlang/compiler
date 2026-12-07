// MetaScript Compiler CLI — File I/O and shared error helpers

import { env, exit, platform } from "std/process";
import { readFile, writeFile, ensureDir as fsEnsureDir, rename, remove, isExecutable, chmod } from "std/fs";
import { writeTmp, copyTmp } from "../utils/stampDirs";
import { error, dim } from "../utils/color";
import { tmpDir } from "../utils/path";
import { msModuleExtensions, stripMsModuleExtension } from "../module/resolver";


export function printTiming(label: string, t0: float64): void {
	const elapsed = performance.now() - t0;
	const ms = "" + elapsed;
	const display = ms.slice(0, ms.length < 6 ? ms.length : 6);
	console.log(dim("  " + label + " in " + display + "ms"));
}

export function verboseLog(msg: string): void {
	console.log(dim("  " + msg));
}

// -- Path utilities --

// Replaces a MetaScript source extension with newExt, appending when there is none.
export function replaceExt(inputFile: string, newExt: string): string {
	const stem = stripMsModuleExtension(inputFile);
	return (stem != "" ? stem : inputFile) + newExt;
}

export function ensureDir(dir: string): void {
	fsEnsureDir(dir);
}

// -- Atomic file publish (concurrent-build safety) --

const PUBLISH_PAUSE_VARIABLE = "MSC_TEST_PUBLISH_PAUSE_MS";

export function testOnlyPublishPause(): void {
	const text = env.get(PUBLISH_PAUSE_VARIABLE);
	if (text == "") return;
	const ms = text.parseInt() as number;
	if (!(ms >= 0)) throw new Error(`internal: ${PUBLISH_PAUSE_VARIABLE} is '${text}', expected a whole number of milliseconds`);
	const until = performance.now() + ms;
	while (performance.now() < until) {}
}

// POSIX-semantics rename with a bounded retry. The swap itself is atomic
// (msFsRename replaces an existing target on every OS); the retry only
// covers the Windows window where a concurrent reader — e.g. a linker
// reading this very .o — holds the target open without FILE_SHARE_DELETE,
// making MoveFileExW fail until the reader closes. std has no sync sleep,
// so the backoff is a short bounded busy pause; the common case succeeds
// on the first attempt and never pauses.
export function renameReplace(src: string, dst: string): boolean {
	testOnlyPublishPause();
	const deadline = performance.now() + 250;
	while (true) {
		const r = rename(src, dst);
		if (r.ok) return true;
		if (performance.now() >= deadline) return false;
		const until = performance.now() + 20;
		while (performance.now() < until) {}
	}
}

// Write a file by publishing atomically: content goes to a per-invocation
// tmp sibling, then renames over the final path. Concurrent readers never
// observe a torn or missing file — the previous content stays intact until
// the swap. Returns false only if the rename never landed (tmp is removed).
export function atomicWriteFile(path: string, content: string): boolean {
	const tmp = writeTmp(path, content);
	if (tmp == "") return false;
	if (renameReplace(tmp, path)) return true;
	remove(tmp);
	return false;
}

const EXECUTABLE_MODE: int32 = 493;

// Copy a file the way atomicWriteFile writes one, keeping its exec bit.
export function atomicCopyFile(from: string, to: string): boolean {
	const tmp = copyTmp(from, to);
	if (tmp == "") return false;
	if (isExecutable(from)) chmod(tmp, EXECUTABLE_MODE);
	if (renameReplace(tmp, to)) return true;
	remove(tmp);
	return false;
}

// -- Platform-dependent file suffixes --

export function exeSuffix(): string {
	return platform == "windows" ? ".exe" : "";
}

export function soSuffix(): string {
	return match (platform) {
		"windows" => ".dll",
		"darwin" => ".dylib",
		_ => ".so",
	};
}

export const BUILD_STOPPED = "msc: build stopped";
let _recoverableBuild = false;

export function setRecoverableBuild(on: boolean): void {
	_recoverableBuild = on;
}

export function stopBuild(): void {
	if (_recoverableBuild) throw new Error(BUILD_STOPPED);
	exit(1);
}

export function outDirForMode(mode: number): string {
	if (mode > 0) return "out/release";
	return "out/debug";
}

// -- File I/O --

export function readSource(filePath: string): string {
	const result = readFile(filePath);
	if (!result.ok) {
		console.log(error("error") + ": " + result.error.message);
		exit(1);
	}
	return result.value;
}

export function writeOutput(filePath: string, content: string): void {
	const result = writeFile(filePath, content);
	if (!result.ok) {
		console.log(error("error") + ": " + result.error.message);
		stopBuild();
	}
}

// ===== Tests =====
test "replaceExt .ms to .js" { assert replaceExt("foo.ms", ".js") == "foo.js"; }

test "replaceExt .ms to empty" { assert replaceExt("foo.ms", "") == "foo"; }

test "replaceExt no .ms" { assert replaceExt("foo", ".js") == "foo.js"; }

test "replaceExt strips every MetaScript source extension" {
	for (const ext of msModuleExtensions) {
		assert replaceExt("dir/foo" + ext, ".c") == "dir/foo.c";
		assert replaceExt("dir/foo" + ext, "") == "dir/foo";
	}
}

test "replaceExt appends to a non-MetaScript name" {
	assert replaceExt("foo.ts", ".c") == "foo.ts.c";
	assert replaceExt("foo.rs", "") == "foo.rs";
}

test "a publish pause holds atomicWriteFile before its rename and an unset variable holds nothing" {
	const path = `${tmpDir()}/msc-io-pause-${performance.now()}`;
	const unsetAt = performance.now();
	assert atomicWriteFile(path, "one");
	const unset = performance.now() - unsetAt;
	env.set(PUBLISH_PAUSE_VARIABLE, "80");
	const pausedAt = performance.now();
	assert atomicWriteFile(path, "two");
	const paused = performance.now() - pausedAt;
	env.delete(PUBLISH_PAUSE_VARIABLE);
	remove(path);
	assert paused >= 80;
	assert unset < 80;
}
