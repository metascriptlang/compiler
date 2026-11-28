// MetaScript Compiler — managed C toolchain provisioning (locate + install Zig).

import { stopBuild, setRecoverableBuild, atomicWriteFile } from "./io";
import { exec, execFileCapture, env, platform, arch, exit, cwd, cmdExists } from "std/process";
import { exists, ensureDir, remove, readFile, readDir, realpath, isDir, isExecutable, rmdir, rename, changeStamp, changedTime, modifiedTime, writeFile, removeAll, symlink, readFileBytes } from "std/fs";
import { quoteCcArg } from "../utils/commandLine";
import { sha256, toHex } from "std/crypto/sha256";
import { sha256Sync, toHex as cryptoHex } from "std/crypto";
import { nowSeconds, markUsed } from "../utils/stampDirs";
import { metascriptHome, resolveRuntimeDir } from "../utils/path";
import { join } from "std/fs/path";
import { readLine, writeStderr } from "std/io";
import { CliOptions, CC_PREPARED, MODE_DEBUG, MODE_RELEASE, MODE_DANGER, buildCpu, debugUbChecks, namesTarget, newCliOptions, isCompilerToolCommand } from "./options";

@include("runtime/core/hostCpu.h");

extern function msHostCpuSignature(): string;

function eprintln(msg: string): void {
	writeStderr(msg + "\n");
}

const ZIG_VERSION = "0.16.0";
const ZIG_BASE = "https://ziglang.org/download/0.16.0/";

function managedZigDir(): string {
	const home = metascriptHome();
	if (home == "") return "";
	return join(home, "zig");
}

function zigBinaryIn(dir: string): string {
	return join(dir, platform == "windows" ? "zig.exe" : "zig");
}

function managedZigBinary(): string {
	const dir = managedZigDir();
	if (dir == "") return "";
	return zigBinaryIn(dir);
}

function hasManagedZig(): boolean {
	const b = managedZigBinary();
	return b != "" && exists(b);
}

function hostArch(): string {
	return arch == "arm64" ? "aarch64" : "x86_64";
}

function hostOs(): string {
	return match (platform) {
		"darwin" => "macos",
		"linux" => "linux",
		"windows" => "windows",
		_ => "",
	};
}

function hostKey(): string {
	const os = hostOs();
	if (os == "") return "";
	return `${hostArch()}-${os}`;
}

function zigTarball(key: string): string {
	return match (key) {
		"aarch64-macos" => "zig-aarch64-macos-0.16.0.tar.xz",
		"x86_64-macos" => "zig-x86_64-macos-0.16.0.tar.xz",
		"x86_64-linux" => "zig-x86_64-linux-0.16.0.tar.xz",
		"aarch64-linux" => "zig-aarch64-linux-0.16.0.tar.xz",
		"x86_64-windows" => "zig-x86_64-windows-0.16.0.zip",
		"aarch64-windows" => "zig-aarch64-windows-0.16.0.zip",
		_ => "",
	};
}

function zigSha256(key: string): string {
	return match (key) {
		"aarch64-macos" => "b23d70deaa879b5c2d486ed3316f7eaa53e84acf6fc9cc747de152450d401489",
		"x86_64-macos" => "0387557ed1877bc6a2e1802c8391953baddba76081876301c522f52977b52ba7",
		"x86_64-linux" => "70e49664a74374b48b51e6f3fdfbf437f6395d42509050588bd49abe52ba3d00",
		"aarch64-linux" => "ea4b09bfb22ec6f6c6ceac57ab63efb6b46e17ab08d21f69f3a48b38e1534f17",
		"x86_64-windows" => "68659eb5f1e4eb1437a722f1dd889c5a322c9954607f5edcf337bc3684a75a7e",
		"aarch64-windows" => "aee38316ee4111717900f45dd3130145c39289e105541d737eb8c5ed653c78ef",
		_ => "",
	};
}

function verifySha256(file: string, want: string): boolean {
	if (want == "") return true;
	let out = "";
	if (platform == "windows") {
		const r = exec(`certutil -hashfile "${file}" SHA256`);
		out = r.ok ? r.value.toLowerCase() : "";
	} else {
		let r = exec(`shasum -a 256 "${file}"`);
		if (!r.ok) r = exec(`sha256sum "${file}"`);
		out = r.ok ? r.value.toLowerCase() : "";
	}
	if (out == "") return false;
	return out.indexOf(want.toLowerCase()) >= 0;
}

function autoInstallAllowed(assumeYes: boolean): boolean {
	if (assumeYes) return true;
	return env.get("MSC_AUTO_INSTALL_CC") == "1";
}

function promptInstall(question: string): boolean {
	writeStderr(question);
	const ans = readLine();
	return ans == "y" || ans == "Y" || ans == "yes";
}

function ensureZig(assumeYes: boolean): string {
	if (hasManagedZig()) return managedZigBinary();

	const key = hostKey();
	const tarball = zigTarball(key);
	if (tarball == "") {
		eprintln(`error: no managed Zig build for host '${key}'.`);
		eprintln(`  → install a C compiler and pass --cc=clang.`);
		return "";
	}

	const dir = managedZigDir();
	if (!autoInstallAllowed(assumeYes) && !promptInstall(`--cc=zig needs Zig ${ZIG_VERSION}. Download it to ${dir}? ` +
		`(--cc=clang uses your own) [y/N] `)) {
		eprintln(`error: no C compiler available.`);
		eprintln(`  → install one, re-run and accept the Zig download, or set MSC_AUTO_INSTALL_CC=1.`);
		return "";
	}

	ensureDir(metascriptHome());
	const url = `${ZIG_BASE}${tarball}`;
	const stage = `${dir}.install.${performance.now()}`;
	const archive = `${stage}.${tarball}`;

	eprintln(`Downloading Zig ${ZIG_VERSION} (${key})…`);
	const dl = exec(`curl -fL --retry 3 -o "${archive}" "${url}"`);
	if (!dl.ok) {
		remove(archive);
		eprintln(`error: failed to download Zig from ${url}`);
		return "";
	}
	if (!verifySha256(archive, zigSha256(key))) {
		eprintln(`error: Zig download checksum mismatch (corrupt or tampered) — aborting.`);
		remove(archive);
		return "";
	}
	if (!ensureDir(stage).ok) {
		remove(archive);
		eprintln(`error: cannot create ${stage}.`);
		return "";
	}
	const ex = exec(`tar xf "${archive}" -C "${stage}" --strip-components=1`);
	remove(archive);
	if (!ex.ok || !exists(zigBinaryIn(stage))) {
		removeAll(stage);
		eprintln(`error: failed to extract Zig archive.`);
		return "";
	}
	if (!publishStaged(stage, dir) && !hasManagedZig()) {
		eprintln(`error: cannot install Zig at ${dir}; it exists without a zig binary.`);
		eprintln(`  → remove ${dir} and re-run.`);
		return "";
	}
	return managedZigBinary();
}

// Moving a directory onto a non-empty one fails on every OS, so a published
// install is never replaced; an empty leftover from an earlier failed run goes.
function publishStaged(staged: string, dir: string): boolean {
	rmdir(dir);
	if (rename(staged, dir).ok) return true;
	removeAll(staged);
	return false;
}

function zigProbe(): string {
	const root = join(cwd(), `out/zigPublishProbe-${performance.now()}`);
	return ensureDir(root).ok ? root : "";
}

function zigStage(root: string, name: string, tag: string): string {
	const stage = join(root, name);
	if (!ensureDir(join(stage, "lib")).ok) return "";
	if (!writeFile(zigBinaryIn(stage), tag).ok || !writeFile(join(stage, "lib/std"), tag).ok) return "";
	return stage;
}

test "two zig installs publish one winner and the loser discards its copy" {
	const root = zigProbe();
	assert root != "";
	const final = join(root, "zig");
	const first = zigStage(root, "zig.install.1", "first");
	const second = zigStage(root, "zig.install.2", "second");
	assert first != "" && second != "";
	assert !exists(zigBinaryIn(final));
	assert publishStaged(first, final);
	assert !exists(first);
	assert !publishStaged(second, final);
	assert !exists(second);
	assert (try readFile(zigBinaryIn(final)) catch "") == "first";
	assert (try readFile(join(final, "lib/std")) catch "") == "first";
	assert removeAll(root).ok;
}

test "an empty leftover zig directory gives way to a published install" {
	const root = zigProbe();
	assert root != "";
	const final = join(root, "zig");
	assert ensureDir(final).ok;
	const staged = zigStage(root, "zig.install.1", "only");
	assert staged != "";
	assert publishStaged(staged, final);
	assert (try readFile(zigBinaryIn(final)) catch "") == "only";
	assert removeAll(root).ok;
}

export struct NativeToolchain {
	root: string;
	version: string;
	identity: string;
}

function isSha256(value: string): boolean {
	if (value.length != 64) return false;
	for (let i = 0; i < value.length; i++) {
		if ("0123456789abcdef".indexOf(value.charAt(i)) < 0) return false;
	}
	return true;
}

function bundlePathSafe(path: string): boolean {
	if (path == "" || path.indexOf(":") >= 0 || path.indexOf("\\") >= 0) return false;
	for (let i = 0; i < path.length; i++) {
		if (path.charCodeAt(i) < 32 || path.charCodeAt(i) == 127) return false;
	}
	for (const part of path.split("/")) {
		if (part == "" || part == "." || part == "..") return false;
	}
	return true;
}

function bundleText(root: string, name: string): Result<string, string> {
	const path = join(root, name);
	if (realpath(path).replaceAll("\\", "/") != path) return Result.err(`native toolchain: missing or symlinked metadata ${name}`);
	const text = readFile(path);
	if (!text.ok) return Result.err(`native toolchain: cannot read ${path}`);
	return Result.ok(text.value);
}

function fileSha256(path: string): Result<string, string> {
	const bytes = readFileBytes(path);
	if (!bytes.ok) return Result.err(`native toolchain: cannot hash ${path}: ${bytes.error.message}`);
	const digest = sha256Sync(bytes.value);
	if (!digest.ok) return Result.err(`native toolchain: cannot hash ${path}: ${digest.error.message}`);
	return Result.ok(cryptoHex(digest.value));
}

let containmentChecks = 0;

const FULL_SCOPE = [""];
const ENGINE_SCOPE = ["bin", "lib"];

function scopeCovers(scope: string[], relative: string): boolean {
	for (const prefix of scope) {
		if (prefix == "" || relative == prefix || relative.startsWith(`${prefix}/`)) return true;
	}
	return false;
}

function scopeLeadsTo(scope: string[], relative: string): boolean {
	for (const prefix of scope) {
		if (prefix.startsWith(`${relative}/`)) return true;
	}
	return false;
}

function validateBundleTree(root: string, directory: string, names: HashSet<string>, scope: string[]): Result<void, string> {
	for (const entry of readDir(join(root, directory))) {
		const name = entry.endsWith("/") ? entry.slice(0, entry.length - 1) : entry;
		const relative = directory == "" ? name : `${directory}/${name}`;
		const covered = scopeCovers(scope, relative);
		if (!covered && !scopeLeadsTo(scope, relative)) continue;
		if (!bundlePathSafe(relative)) return Result.err(`native toolchain: unsafe payload path ${relative}`);
		const full = join(root, relative);
		if (isDir(full)) {
			containmentChecks++;
			if (realpath(full).replaceAll("\\", "/") != full) return Result.err(`native toolchain: directory symlink ${relative}`);
			const children = try validateBundleTree(root, relative, names, scope);
		} else if (covered && relative != "FILES.sha256" && relative != "IDENTITY" && !names.has(relative)) {
			return Result.err(`native toolchain: unlisted payload ${relative}`);
		}
	}
	return Result.ok(null);
}

function resolveBundlePath(base: string, relative: string): string {
	const parts = base == "" ? [] : base.split("/");
	for (const part of relative.split("/")) {
		if (part == "..") {
			if (parts.length == 0) return "";
			parts.pop();
		} else if (part != "" && part != ".") {
			parts.push(part);
		}
	}
	return parts.join("/");
}

// What a build with this target config reads from the runtime: the config and its
// .cxx/.dll/.so variants, and every path they name relative to their own folder.
function runtimeScope(root: string, config: string, listed: string[]): Result<string[], string> {
	const scope = ENGINE_SCOPE.slice(0);
	if (config == "") return Result.ok(scope);
	const slash = config.lastIndexOf("/");
	const folder = slash < 0 ? "" : config.slice(0, slash);
	const stem = config.slice(0, config.length - 4);
	if (!listed.includes(config)) return Result.err(`native toolchain: runtime config ${config} is not listed in FILES.sha256`);
	const marker = "<CFGDIR>/";
	for (const name of listed) {
		if (name != config && !(name.startsWith(`${stem}.`) && name.endsWith(".cfg"))) continue;
		scope.push(name);
		const text = try bundleText(root, name);
		let at = text.indexOf(marker, 0);
		while (at >= 0) {
			const start = at + marker.length;
			let end = start;
			while (end < text.length && " \t\r\n\"'".indexOf(text.charAt(end)) < 0) end++;
			const resolved = resolveBundlePath(folder, text.slice(start, end));
			if (resolved == "") return Result.err(`native toolchain: ${name} names a path outside the bundle: ${text.slice(start, end)}`);
			scope.push(resolved);
			at = text.indexOf(marker, end);
		}
	}
	return Result.ok(scope);
}

function readNativeToolchain(path: string): Result<NativeToolchain, string> {
	const root = realpath(path).replaceAll("\\", "/");
	if (root == "") return Result.err(`native toolchain: missing bundle ${path}`);
	const hostText = try bundleText(root, "HOST");
	const versionText = try bundleText(root, "VERSION");
	const identityText = try bundleText(root, "IDENTITY");
	if (arch != "arm64" && arch != "amd64" && arch != "aarch64" && arch != "x86_64") {
		return Result.err(`native toolchain: unsupported host architecture ${arch}`);
	}
	if (hostText != `${hostKey()}\n`) return Result.err(`native toolchain: bundle host ${hostText.trim()} does not match ${hostKey()}`);
	const version = versionText.trim();
	const components = version.split(".");
	if (components.length != 3 || versionText != `${version}\n`) return Result.err("native toolchain: invalid VERSION");
	for (const component of components) {
		if (component == "") return Result.err("native toolchain: invalid VERSION");
		for (let i = 0; i < component.length; i++) {
			if ("0123456789".indexOf(component.charAt(i)) < 0) return Result.err("native toolchain: invalid VERSION");
		}
	}
	const identity = identityText.trim();
	if (!isSha256(identity) || identityText != `${identity}\n`) return Result.err("native toolchain: invalid IDENTITY");
	return Result.ok({ root, version, identity });
}

// The seal answers for payload bytes only. Containment is never skipped: it covers the
// whole payload when the payload is verified, and on a seal hit every file this build can
// read or execute, the engine and the runtime its target config names.
function validateNativeToolchain(path: string, stampRoot: string, config: string): Result<NativeToolchain, string> {
	const bundle = try readNativeToolchain(path);
	const root = bundle.root;
	const identity = bundle.identity;
	const version = bundle.version;
	const components = version.split(".");
	const manifest = try bundleText(root, "FILES.sha256");
	if (!manifest.endsWith("\n")) return Result.err("native toolchain: unterminated FILES.sha256");
	const names = new HashSet<string>();
	const listed: string[] = [];
	const lines = manifest.split("\n");
	for (let i = 0; i < lines.length - 1; i++) {
		const line = lines[i];
		const name = line.slice(66);
		if (line.length < 67 || line.slice(64, 66) != "  " || !isSha256(line.slice(0, 64)) || !bundlePathSafe(name)) {
			return Result.err(`native toolchain: invalid manifest entry ${line}`);
		}
		if (name == "FILES.sha256" || name == "IDENTITY" || names.has(name)) return Result.err(`native toolchain: duplicate or reserved manifest entry ${name}`);
		names.add(name);
		listed.push(name);
	}
	const memo = stampRoot == "" ? "" : `${stampRoot}/${bundleDigest(root)}.bundle`;
	let scope = FULL_SCOPE;
	let sealed = false;
	let scopedMemo = "";
	let scopedSeal = "";
	let narrow = ENGINE_SCOPE;
	if (memo != "") {
		narrow = try runtimeScope(root, config, listed);
		scopedMemo = `${stampRoot}/${bundleDigest(root)}-${bundleDigest(config).slice(0, 16)}.bundle`;
		scopedSeal = sealOf(root, identity, sealNames(listed, narrow));
		sealed = bundleMemoHit(scopedMemo, scopedSeal);
	}
	const seal = sealed ? "" : bundleSeal(root, identity, lines);
	const fullHit = !sealed && bundleMemoHit(memo, seal);
	if (sealed || fullHit) scope = narrow;
	for (const name of listed) {
		if (!scopeCovers(scope, name)) continue;
		containmentChecks++;
		const resolved = realpath(join(root, name)).replaceAll("\\", "/");
		if (!resolved.startsWith(`${root}/`)) return Result.err(`native toolchain: missing or escaping payload ${name}`);
	}
	const tree = try validateBundleTree(root, "", names, scope);
	const suffix = platform == "windows" ? ".exe" : "";
	for (const name of ["HOST", "VERSION", `bin/clang${suffix}`, `bin/clang++${suffix}`, `bin/llvm-ar${suffix}`, `lib/clang/${components[0]}/include/stddef.h`]) {
		if (!names.has(name)) return Result.err(`native toolchain: unlisted required payload ${name}`);
	}
	for (const tool of ["clang", "clang++", "llvm-ar", platform == "darwin" ? "ld64.lld" : platform == "windows" ? "lld-link" : "ld.lld"]) {
		const name = `bin/${tool}${suffix}`;
		if (!names.has(name) || !isExecutable(join(root, name))) return Result.err(`native toolchain: missing executable ${name}`);
	}
	if (!sealed) {
		if (!fullHit) {
			const verified = try verifyBundlePayload(root, identity, version, lines);
			if (seal != "" && memo != "" && ensureDir(stampRoot).ok) atomicWriteFile(memo, seal);
		}
		if (scopedSeal != "" && ensureDir(stampRoot).ok) atomicWriteFile(scopedMemo, scopedSeal);
	}
	return Result.ok({ root, version, identity });
}

function bundleMemoHit(memo: string, seal: string): boolean {
	if (seal == "" || memo == "" || (try readFile(memo) catch "") != seal) return false;
	markUsed(memo, nowSeconds());
	return true;
}

function bundleDigest(text: string): string {
	return sha256(text.asBytes()).toHex();
}

// Taken before verification, so a file that changes while it is hashed fails
// the next comparison instead of sealing content nobody checked. A file written
// within the settle window of its change time seals nothing: a coarse-clock
// filesystem can give a second same-size write in that window the same change
// stamp, and only the change time is out of a writer's reach (mtime is settable).
function bundleSeal(root: string, identity: string, lines: string[]): string {
	const names = ["IDENTITY", "FILES.sha256"];
	for (let i = 0; i < lines.length - 1; i++) names.push(lines[i].slice(66));
	return sealOf(root, identity, names);
}

// The seal of the files one build reads: a warm resolve stats these and not the whole payload.
function sealNames(listed: string[], scope: string[]): string[] {
	const names = ["HOST", "VERSION", "IDENTITY", "FILES.sha256"];
	for (const name of listed) {
		if (scopeCovers(scope, name)) names.push(name);
	}
	return names;
}

test "a scoped seal covers selection metadata without other runtimes" {
	const names = sealNames(
		["HOST", "VERSION", "bin/clang", "runtime/other.cfg"],
		ENGINE_SCOPE,
	);
	for (const name of ["HOST", "VERSION", "IDENTITY", "FILES.sha256"]) {
		assert names.includes(name);
	}
	assert names.includes("bin/clang");
	assert !names.includes("runtime/other.cfg");
}

function sealOf(root: string, identity: string, names: string[]): string {
	const settledBefore = nowSeconds() - BUNDLE_SETTLED_SECONDS;
	const stamps: string[] = [identity];
	for (const name of names) {
		const path = join(root, name);
		const stamp = changeStamp(path);
		const changed = changedTime(path);
		if (stamp == "" || changed < 0 || changed > settledBefore) return "";
		stamps.push(`${name}\t${stamp}`);
	}
	return bundleDigest(stamps.join("\n"));
}

const BUNDLE_SETTLED_SECONDS = 2;

const SEAL_PAYLOAD = ["IDENTITY", "FILES.sha256", "bin/clang"];

function sealProbe(): string {
	const root = join(cwd(), `out/bundleSealProbe-${performance.now()}`);
	if (!ensureDir(join(root, "bin")).ok) return "";
	for (const name of SEAL_PAYLOAD) {
		if (!writeFile(join(root, name), "first").ok) return "";
	}
	return root;
}

function backdate(root: string, names: string[]): boolean {
	for (const name of names) {
		if (!execFileCapture("touch", ["-t", "202001010000", join(root, name)]).ok) return false;
	}
	return true;
}

const SEAL_LINES = ["0000000000000000000000000000000000000000000000000000000000000000  bin/clang", ""];

function settle(root: string, names: string[]): void {
	const deadline = nowSeconds() + 10;
	for (const name of names) {
		const path = join(root, name);
		while (changedTime(path) > nowSeconds() - BUNDLE_SETTLED_SECONDS) {
			if (nowSeconds() > deadline) throw new Error(`${path} did not settle`);
			execFileCapture("sleep", ["0.2"]);
		}
	}
}

function scopeBundle(notices: boolean = false): string {
	const root = join(cwd(), `out/bundleScopeProbe-${performance.now()}`);
	if (!ensureDir(root).ok) return "";
	const real = realpath(root).replaceAll("\\", "/");
	if (!writeFile(`${real}-outside`, "outside").ok) return "";
	const linker = platform == "darwin" ? "ld64.lld" : "ld.lld";
	const names: string[] = [];
	const texts: string[] = [];
	const add = (name: string, text: string): void => {
		names.push(name);
		texts.push(text);
	};
	add("HOST", `${hostKey()}\n`);
	add("VERSION", "1.2.3\n");
	for (const tool of ["clang", "clang++", "llvm-ar", linker]) add(`bin/${tool}`, "#!/bin/sh\necho 'clang version 1.2.3'\n");
	add("lib/clang/1/include/stddef.h", "");
	if (notices) add("notices/provenance.json", "{}");
	for (const target of ["t1", "t2"]) {
		add(`runtime/${target}.cfg`, `--sysroot=<CFGDIR>/${target}\n-isystem <CFGDIR>/include/${target}\n-isystem <CFGDIR>/../lib/clang/1/include\n`);
		add(`runtime/include/${target}/h.h`, "");
		add(`runtime/${target}/a.o`, "a");
		add(`runtime/${target}/b.o`, "b");
	}
	for (let i = 0; i < 28; i++) add(`runtime/t2/x${i}.o`, `${i}`);
	let manifest = "";
	for (let i = 0; i < names.length; i++) {
		const slash = names[i].lastIndexOf("/");
		if (slash >= 0 && !ensureDir(join(real, names[i].slice(0, slash))).ok) return "";
		if (!writeFile(join(real, names[i]), texts[i]).ok) return "";
		manifest = `${manifest}${bundleDigest(texts[i])}  ${names[i]}\n`;
	}
	for (const tool of ["clang", "clang++", "llvm-ar", linker]) {
		if (!execFileCapture("chmod", ["+x", join(real, `bin/${tool}`)]).ok) return "";
	}
	if (!writeFile(join(real, "FILES.sha256"), manifest).ok || !writeFile(join(real, "IDENTITY"), `${bundleDigest(manifest)}\n`).ok) return "";
	names.push("FILES.sha256");
	names.push("IDENTITY");
	settle(real, names);
	return real;
}

function replaySeal(real: string, stamps: string): boolean {
	const manifest = try readFile(join(real, "FILES.sha256")) catch "";
	const seal = bundleSeal(real, bundleDigest(manifest), manifest.split("\n"));
	return seal != "" && writeFile(`${stamps}/${bundleDigest(real)}.bundle`, seal).ok;
}

function alias(real: string, name: string): boolean {
	if (!remove(join(real, name)).ok || !symlink(`${real}-outside`, join(real, name)).ok) return false;
	settle(real, [name]);
	return true;
}

function warmVisits(real: string, stamps: string, config: string): number {
	containmentChecks = 0;
	return validateNativeToolchain(real, stamps, config).ok ? containmentChecks : -1;
}

test "a warm bundle resolve checks containment of the engine and the selected runtime, and the full payload when the seal misses" {
	if (platform == "windows") return;
	const real = scopeBundle();
	assert real != "";
	const stamps = `${real}-stamps`;
	assert ensureDir(stamps).ok;
	const full = warmVisits(real, stamps, "runtime/t1.cfg");
	assert full > 50;
	const one = warmVisits(real, stamps, "runtime/t1.cfg");
	const two = warmVisits(real, stamps, "runtime/t2.cfg");
	assert one > 0 && one * 2 < full;
	assert two - one == 28;
	assert warmVisits(real, stamps, "") > 0 && warmVisits(real, stamps, "") < one;

	assert alias(real, "runtime/t2/a.o");
	assert replaySeal(real, stamps);
	assert warmVisits(real, stamps, "runtime/t1.cfg") == one;
	const other = validateNativeToolchain(real, stamps, "runtime/t2.cfg");
	assert !other.ok && other.error.contains("escaping payload runtime/t2/a.o");

	assert alias(real, "runtime/t1/a.o");
	assert replaySeal(real, stamps);
	const selected = validateNativeToolchain(real, stamps, "runtime/t1.cfg");
	assert !selected.ok && selected.error.contains("escaping payload runtime/t1/a.o");

	assert removeAll(stamps).ok;
	const cold = validateNativeToolchain(real, stamps, "runtime/t1.cfg");
	assert !cold.ok && cold.error.contains("escaping payload");
	assert removeAll(real).ok;
	assert remove(`${real}-outside`).ok;
}

test "a warm bundle resolve catches a changed file of the selected runtime and leaves the others to the next build that reads them" {
	if (platform == "windows") return;
	const real = scopeBundle();
	assert real != "";
	const stamps = `${real}-stamps`;
	assert ensureDir(stamps).ok;
	const first = warmVisits(real, stamps, "runtime/t1.cfg");
	assert first > 0;
	const warm = warmVisits(real, stamps, "runtime/t1.cfg");
	assert warm > 0 && warm < first;

	assert writeFile(join(real, "runtime/t2/b.o"), "changed").ok;
	settle(real, ["runtime/t2/b.o"]);
	assert warmVisits(real, stamps, "runtime/t1.cfg") == warm;
	const other = validateNativeToolchain(real, stamps, "runtime/t2.cfg");
	assert !other.ok && other.error.contains("checksum");

	assert writeFile(join(real, "runtime/t1/b.o"), "changed").ok;
	settle(real, ["runtime/t1/b.o"]);
	const selected = validateNativeToolchain(real, stamps, "runtime/t1.cfg");
	assert !selected.ok && selected.error.contains("checksum");
	assert removeAll(stamps).ok;
	assert removeAll(real).ok;
	assert remove(`${real}-outside`).ok;
}

test "a runtime config names its paths relative to its own folder and none may leave the bundle" {
	assert resolveBundlePath("runtime", "../lib/clang/23/include") == "lib/clang/23/include";
	assert resolveBundlePath("runtime/windows", "../../bin/ld.lld") == "bin/ld.lld";
	assert resolveBundlePath("runtime", "x86_64-linux-gnu.2.31/crt1.o") == "runtime/x86_64-linux-gnu.2.31/crt1.o";
	assert resolveBundlePath("runtime", "../../outside") == "";
}

test "a bundle seal is withheld for a payload changed within the settle window, whatever its mtime says" {
	if (platform == "windows") return;
	const root = sealProbe();
	assert root != "";
	assert backdate(root, SEAL_PAYLOAD);
	assert bundleSeal(root, "id", SEAL_LINES) == "";
	assert removeAll(root).ok;
}

test "a bundle seal moves when a payload is rewritten to the same size under a preserved mtime" {
	if (platform == "windows") return;
	const root = sealProbe();
	assert root != "";
	assert backdate(root, SEAL_PAYLOAD);
	settle(root, SEAL_PAYLOAD);
	const before = bundleSeal(root, "id", SEAL_LINES);
	assert before != "";
	assert bundleSeal(root, "id", SEAL_LINES) == before;
	assert bundleSeal(root, "other", SEAL_LINES) != before;
	assert writeFile(join(root, "bin/clang"), "other").ok;
	assert backdate(root, ["bin/clang"]);
	assert bundleSeal(root, "id", SEAL_LINES) == "";
	assert removeAll(root).ok;
}

test "a matching bundle seal never skips payload containment" {
	if (platform == "windows") return;
	const root = sealProbe();
	assert root != "";
	const real = realpath(root).replaceAll("\\", "/");
	const identity = SEAL_LINES[0].slice(0, 64);
	const outside = `${root}-outside`;
	const stamps = `${root}-stamps`;
	assert writeFile(join(root, "HOST"), `${hostKey()}\n`).ok;
	assert writeFile(join(root, "VERSION"), "1.2.3\n").ok;
	assert writeFile(join(root, "IDENTITY"), `${identity}\n`).ok;
	assert writeFile(join(root, "FILES.sha256"), SEAL_LINES.join("\n")).ok;
	assert writeFile(outside, "first").ok;
	assert remove(join(root, "bin/clang")).ok;
	assert symlink(outside, join(root, "bin/clang")).ok;
	assert backdate(root, ["HOST", "VERSION", "IDENTITY", "FILES.sha256", "bin/clang"]);
	settle(root, SEAL_PAYLOAD);
	const seal = bundleSeal(real, identity, SEAL_LINES);
	assert seal != "";
	assert ensureDir(stamps).ok;
	assert writeFile(`${stamps}/${bundleDigest(real)}.bundle`, seal).ok;
	const validated = validateNativeToolchain(root, stamps, "");
	assert !validated.ok;
	assert validated.error.contains("escaping payload bin/clang");
	assert removeAll(root).ok;
	assert removeAll(stamps).ok;
	assert remove(outside).ok;
}

test "a bundle memo that answers is refreshed, so the stale-entry collector keeps a memo used every day" {
	if (platform == "windows") return;
	const stamps = join(cwd(), `out/bundleMemoProbe-${performance.now()}`);
	assert ensureDir(stamps).ok;
	const memo = join(stamps, "digest.bundle");
	assert writeFile(memo, "seal").ok;
	assert backdate(stamps, ["digest.bundle"]);
	assert !bundleMemoHit(memo, "other");
	assert modifiedTime(memo) < nowSeconds() - 3600;
	assert bundleMemoHit(memo, "seal");
	assert modifiedTime(memo) > nowSeconds() - 60;
	assert (try readFile(memo) catch "") == "seal";
	assert removeAll(stamps).ok;
}

test "a bundle with a missing or freshly written payload seals nothing" {
	if (platform == "windows") return;
	const root = sealProbe();
	assert root != "";
	assert bundleSeal(root, "id", SEAL_LINES) == "";
	assert backdate(root, SEAL_PAYLOAD);
	settle(root, SEAL_PAYLOAD);
	assert bundleSeal(root, "id", SEAL_LINES) != "";
	assert remove(join(root, "bin/clang")).ok;
	assert bundleSeal(root, "id", SEAL_LINES) == "";
	assert removeAll(root).ok;
}

// The system sha256sum of macOS 26 checks the 800 MB payload of a bundle in 1.5 s where the perl shasum takes 9 s.
const MACOS_SHA256SUM = "/sbin/sha256sum";

function payloadChecksumArgv(os: string, hasSha256sum: boolean): string[] {
	if (os == "darwin") return hasSha256sum ? [MACOS_SHA256SUM, "-c", "FILES.sha256"] : ["shasum", "-a", "256", "-c", "FILES.sha256"];
	return ["sha256sum", "-c", "FILES.sha256"];
}

test "a macOS bundle payload is checked with the system sha256sum when it exists" {
	assert payloadChecksumArgv("darwin", true)[0] == "/sbin/sha256sum";
	assert payloadChecksumArgv("darwin", false)[0] == "shasum";
	assert payloadChecksumArgv("linux", false)[0] == "sha256sum";
}

function verifyBundlePayload(root: string, identity: string, version: string, lines: string[]): Result<void, string> {
	const actualIdentity = try fileSha256(join(root, "FILES.sha256"));
	if (actualIdentity != identity) return Result.err("native toolchain: FILES.sha256 identity mismatch");
	if (platform == "windows") {
		for (let i = 0; i < lines.length - 1; i++) {
			const name = lines[i].slice(66);
			const digest = try fileSha256(join(root, name));
			if (digest != lines[i].slice(0, 64)) return Result.err(`native toolchain: checksum mismatch for ${name}`);
		}
	} else {
		const argv = payloadChecksumArgv(platform, exists(MACOS_SHA256SUM));
		const checked = execFileCapture(argv[0], argv.slice(1), root);
		if (!checked.ok) return Result.err(`native toolchain: payload checksum verification failed: ${checked.error.output}${checked.error.errorOutput}`);
	}
	const suffix = platform == "windows" ? ".exe" : "";
	const compiler = execFileCapture(join(root, `bin/clang${suffix}`), ["--version"]);
	if (!compiler.ok) return Result.err("native toolchain: cannot execute bundled clang");
	const firstLine = compiler.value.split("\n")[0];
	if (!firstLine.endsWith(`clang version ${version}`) && !firstLine.contains(`clang version ${version} `)) {
		return Result.err(`native toolchain: compiler version does not match ${version}`);
	}
	return Result.ok(null);
}

function nativeRuntimeConfig(targetOs: string, cpu: string, abi: string): string {
	if (targetOs == "linux" && abi == "musl") {
		if (cpu == "amd64" || cpu == "x86_64") return "x86_64-linux-musl.cfg";
		if (cpu == "arm64" || cpu == "aarch64") return "aarch64-linux-musl.cfg";
		return "";
	}
	if (targetOs == "wasm" && cpu == "wasm32") return "wasm32-wasi.cfg";
	if (targetOs == "bare" && cpu == "wasm32") return "wasm32-bare.cfg";
	if (targetOs == "linux" && (cpu == "amd64" || cpu == "x86_64")) return "x86_64-linux-gnu.2.31.cfg";
	if (targetOs == "linux" && (cpu == "arm64" || cpu == "aarch64")) return "aarch64-linux-gnu.2.31.cfg";
	if (targetOs == "windows" && (cpu == "amd64" || cpu == "x86_64")) return "windows/x86_64-windows-gnu.cfg";
	if (targetOs == "windows" && (cpu == "arm64" || cpu == "aarch64")) return "windows/aarch64-windows-gnu.cfg";
	if ((targetOs == "darwin" || targetOs == "macos") && (cpu == "amd64" || cpu == "x86_64")) return "darwin/x86_64-macos.cfg";
	if ((targetOs == "darwin" || targetOs == "macos") && (cpu == "arm64" || cpu == "aarch64")) return "darwin/aarch64-macos.cfg";
	return "";
}

// The newest ld64 whose features this LLVM's ld64.lld has, as clang's driver gates them: objc_msgSend selector
// stubs from 811.2, which it links, and class selector stubs from 1250, which it leaves undefined. Unstated,
// the driver assumes the Apple linker of the machine that built the engine.
const BUNDLE_LD64_VERSION = "811.2";

let pendingBundle: NativeToolchain | null = null;
let pendingPath = "";
let pendingStampRoot = "";
let pendingConfig = "";
let selectedBundle: NativeToolchain | null = null;

export function selectedNativeToolchain(): NativeToolchain | null {
	return selectedBundle;
}

function verifySelectedToolchain(): string {
	const selected = pendingBundle;
	if (selected == null) return "";
	pendingBundle = null;
	const verified = validateNativeToolchain(pendingPath, pendingStampRoot, pendingConfig);
	if (!verified.ok) return verified.error;
	if (verified.value.root != selected.root || verified.value.identity != selected.identity) return `native toolchain: ${pendingPath} changed after the build selected it`;
	return "";
}

export function requirePreparedToolchain(): void {
	const error = verifySelectedToolchain();
	if (error != "") {
		eprintln(`error: ${error}`);
		stopBuild();
	}
}

function macosSdkPath(stampRoot: string): string {
	const key = `${env.get("DEVELOPER_DIR")}\n${realpath("/var/db/xcode_select_link")}\n`;
	const memo = stampRoot == "" ? "" : `${stampRoot}/macos-sdk`;
	if (memo != "") {
		const text = readFile(memo);
		if (text.ok && text.value.startsWith(key)) {
			const sdk = text.value.slice(key.length);
			if (sdk != "" && isDir(sdk)) return sdk;
		}
	}
	const found = execFileCapture("xcrun", ["--sdk", "macosx", "--show-sdk-path"]);
	if (!found.ok) return "";
	const sdk = found.value.trim();
	if (sdk != "" && memo != "" && ensureDir(stampRoot).ok) atomicWriteFile(memo, `${key}${sdk}`);
	return sdk;
}

// The define carries the machine into every cache key the flags reach: "native" is the same text on two CPUs.
function hostCpuFlags(cpu: string, signature: string): Result<string, string> {
	if (signature == "") return Result.err(`native toolchain: the CPU of this ${hostKey()} host cannot be identified, so a build for it has no cache key\n  → name the target CPU with --cpu=${cpu}`);
	const native = cpu == "arm64" || cpu == "aarch64" ? "-mcpu=native" : "-march=native";
	return Result.ok(`${native} -DMSC_HOST_CPU_${bundleDigest(signature).slice(0, 16)}=1`);
}

// A release build's bytes must not depend on when it ran, as under zig cc.
const REPRODUCIBLE_RELEASE = "-Werror=date-time";
// A debug build keeps its frame chain for debuggers and profilers on every target, Windows x64 included, where
// clang omits it by default; zig cc keeps it too.
const DEBUG_FRAMES = "-fno-omit-frame-pointer";

// msc cc, msc c++ and msc ar take no --cc: what their author can do is another bundle, or msc build.
function missingRuntimeHint(opts: CliOptions, root: string): string {
	if (isCompilerToolCommand(opts.command)) return `msc ${opts.command} builds only the targets its bundle carries (the configs under ${join(root, "runtime")}); use msc build --cc=zig or --cc=<path> for another target`;
	return "install a bundle that carries it, or select another compiler with --cc=zig or --cc=<path>";
}

function selectNativeToolchain(opts: CliOptions, path: string, stampRoot: string): Result<void, string> {
	selectedBundle = null;
	const bundle = try readNativeToolchain(path);
	selectedBundle = bundle;
	pendingBundle = bundle;
	pendingPath = path;
	pendingStampRoot = stampRoot;
	pendingConfig = "";
	opts.ccBinary = `${quoteCcArg(join(bundle.root, "bin/clang"))} --no-default-config`;
	if (!isCompilerToolCommand(opts.command)) {
		opts.passC = `-DMSC_NATIVE_TOOLCHAIN_${bundle.identity}=1 ${opts.passC}`;
		opts.passC = `${opts.mode == MODE_DEBUG ? DEBUG_FRAMES : REPRODUCIBLE_RELEASE} ${opts.passC}`;
	}
	if (opts.targetOs == "bare" && opts.cpuTarget != "wasm32") {
		return Result.ok(null);
	}
	if (!namesTarget(opts)) {
		const native = try hostCpuFlags(arch, msHostCpuSignature());
		opts.passC = `${native} ${opts.passC}`;
	}
	const darwin = opts.targetOs == "darwin" || opts.targetOs == "macos";
	const sdk = darwin ? macosSdkPath(stampRoot) : "";
	const cpu = buildCpu(opts.targetOs, opts.cpuTarget);
	const name = nativeRuntimeConfig(opts.targetOs, cpu, opts.abi);
	const config = join(bundle.root, `runtime/${name}`);
	const target = opts.abi == "musl" ? `${opts.targetOs}-musl/${cpu}` : `${opts.targetOs}/${cpu}`;
	if (sdk == "" && (name == "" || !exists(config))) return Result.err(`native toolchain: prepared runtime for ${target} is not installed in ${bundle.root}\n  → ${missingRuntimeHint(opts, bundle.root)}`);
	if (darwin && debugUbChecks(opts)) {
		// clang links a macOS sanitizer runtime as a dylib found through an rpath into the bundle, so the program
		// would start only on a machine with this bundle at this path; the minimal runtime is an archive instead.
		const archive = `lib/clang/${bundle.version.split(".")[0]}/lib/darwin/libclang_rt.ubsan_minimal_osx.a`;
		if (!exists(join(bundle.root, archive))) return Result.err(`native toolchain: a debug build for macOS links ${archive}, and ${bundle.root} does not ship it\n  → use a bundle that ships it, or build with --release`);
		opts.passL = `-fno-sanitize-link-runtime ${quoteCcArg(join(bundle.root, archive))} ${opts.passL}`;
	}
	if (darwin) {
		const missing = try darwinSanitizerGap(opts, bundle, hostKey());
	}
	if (sdk != "") {
		const triple = try darwinConfigTarget(config);
		opts.ccConfigOwnsTarget = true;
		opts.passC = `${triple} -isysroot ${quoteCcArg(sdk)} -resource-dir ${quoteCcArg(join(bundle.root, `lib/clang/${bundle.version.split(".")[0]}`))} -mlinker-version=${BUNDLE_LD64_VERSION} ${opts.passC}`;
		opts.passL = `--ld-path=${quoteCcArg(join(bundle.root, "bin/ld64.lld"))} ${opts.passL}`;
		return Result.ok(null);
	}
	if (opts.targetOs == "windows") {
		const missing = try windowsSanitizerGap(opts, bundle.root, name);
	}
	if (opts.targetOs == "linux" && opts.abi == "musl") {
		const missing = try muslSanitizerGap(opts);
	}
	const sanitizing = opts.sanitize != "" || debugUbChecks(opts);
	if (opts.targetOs == "linux" && sanitizing) {
		const cxxConfig = `runtime/${name.slice(0, name.length - 4)}.cxx.cfg`;
		if (!exists(join(bundle.root, cxxConfig))) return Result.err(`native toolchain: UBSan or a sanitizer on ${target} links its runtime against the C++ runtime, and ${bundle.root} has no ${cxxConfig}\n  → use a bundle that ships it, or build with --release`);
	}
	if (opts.targetOs == "linux" && opts.abi != "musl") {
		const missing = try glibcSanitizerGap(opts, bundle, name);
	}
	if (opts.isHcr && opts.targetOs != "linux" && opts.targetOs != "windows") return Result.err(`native toolchain: ${name} does not supply HCR startup`);
	if (opts.targetOs == "linux" && opts.abi != "musl" && !namesTarget(opts)) {
		const host = hostPackageFlags(name.slice(0, name.indexOf(".")), exists);
		opts.passC = `${opts.passC}${host.compile}`;
		opts.passL = `${opts.passL}${host.link}`;
	}
	pendingConfig = `runtime/${name}`;
	opts.ccBinary = `${opts.ccBinary} --config=${quoteCcArg(config)}`;
	if (opts.targetOs == "linux" && sanitizing) opts.ccBinary = `${opts.ccBinary} --target=${name.slice(0, name.indexOf("-"))}-unknown-linux-${opts.abi == "musl" ? "musl" : "gnu"}`;
	opts.ccConfigOwnsTarget = true;
	return Result.ok(null);
}

export struct HostPackageFlags {
	compile: string;
	link: string;
}

function glibcLoader(triple: string): string {
	return triple.startsWith("x86_64-") ? "/lib64/ld-linux-x86-64.so.2" : "/lib/ld-linux-aarch64.so.1";
}

// The directories stay behind the bundle's own (-idirafter, -L after the config's), so libc, libm and the C++
// runtime are never the host's and the program keeps its glibc floor. A host library built against a newer glibc
// names symbols the bundle's stubs lack; lld refuses them unless told the loader resolves them, as it does here.
function hostPackageFlags(triple: string, present: (path: string) => boolean): HostPackageFlags {
	let compile = "";
	let link = "";
	if (!present(glibcLoader(triple))) return { compile, link };
	for (const dir of ["/usr/local/include", `/usr/include/${triple}`, "/usr/include"]) {
		if (present(dir)) compile += ` -idirafter${dir}`;
	}
	for (const dir of ["/usr/local/lib64", "/usr/local/lib", `/usr/lib/${triple}`, "/lib64", "/lib", "/usr/lib64", "/usr/lib", `/lib/${triple}`]) {
		if (present(dir)) link += ` -Wl,-L${dir}`;
	}
	if (link != "") link += " -Wl,--allow-shlib-undefined";
	return { compile, link };
}

test "a host build on a glibc machine searches its package directories after the bundle's" {
	const debian = ["/lib64/ld-linux-x86-64.so.2", "/usr/include/x86_64-linux-gnu", "/usr/include", "/usr/lib/x86_64-linux-gnu", "/usr/lib", "/lib/x86_64-linux-gnu"];
	const flags = hostPackageFlags("x86_64-linux-gnu", (path) => debian.includes(path));
	assert flags.compile == " -idirafter/usr/include/x86_64-linux-gnu -idirafter/usr/include";
	assert flags.link == " -Wl,-L/usr/lib/x86_64-linux-gnu -Wl,-L/usr/lib -Wl,-L/lib/x86_64-linux-gnu -Wl,--allow-shlib-undefined";
	const arm = hostPackageFlags("aarch64-linux-gnu", (path) => path == "/lib/ld-linux-aarch64.so.1" || path == "/usr/lib64");
	assert arm.compile == "" && arm.link == " -Wl,-L/usr/lib64 -Wl,--allow-shlib-undefined";
}

test "a machine without the glibc loader gets no host package directory" {
	const musl = hostPackageFlags("x86_64-linux-gnu", (path) => path == "/usr/include" || path == "/usr/lib");
	assert musl.compile == "" && musl.link == "";
}

// A build against the Mac's own SDK keeps the bundle's deployment floor: without it clang takes the SDK's version,
// and the same build would refuse to start on older Macs only where Xcode is installed.
function darwinConfigTarget(config: string): Result<string, string> {
	const text = readFile(config);
	const triple = text.ok ? text.value.split("\n").find((line) => line.startsWith("--target=")) : undefined;
	if (triple == undefined) return Result.err(`native toolchain: ${config} names no --target, so a build against the macOS SDK would take the SDK's deployment version\n  → install a bundle whose macOS config names its target`);
	return Result.ok(triple.trim());
}

// clang links a glibc sanitizer runtime from the engine's resource directory; without the archive the build
// would stop at the linker with a path and no way forward.
function glibcSanitizerGap(opts: CliOptions, bundle: NativeToolchain, name: string): Result<void, string> {
	const folder = `lib/clang/${bundle.version.split(".")[0]}/lib/${name.slice(0, name.indexOf("-"))}-unknown-linux-gnu`;
	for (const sanitizer of opts.sanitize == "" ? [] : opts.sanitize.split(",")) {
		const library = sanitizer == "address" ? "libclang_rt.asan.a" : sanitizer == "thread" ? "libclang_rt.tsan.a" : sanitizer == "undefined" ? "libclang_rt.ubsan_standalone.a" : "";
		if (library != "" && !exists(join(bundle.root, `${folder}/${library}`))) {
			return Result.err(`native toolchain: --sanitize=${sanitizer} on linux needs ${folder}/${library}, and ${bundle.root} does not ship it\n  → use a bundle that ships it, or a compiler that has the runtime: --cc=clang`);
		}
	}
	const standalone = `${folder}/libclang_rt.ubsan_standalone.a`;
	if (opts.sanitize == "" && debugUbChecks(opts) && !exists(join(bundle.root, standalone))) {
		return Result.err(`native toolchain: a debug build on linux reports undefined behaviour through ${standalone}, and ${bundle.root} does not ship it\n  → use a bundle that ships it, or build with --release`);
	}
	return Result.ok(null);
}

// A macOS sanitizer runtime is a dylib the engine of a Mac builds for that Mac's CPU, and the program finds it through
// an rpath into the bundle: built elsewhere or for the other CPU, it would link nothing or load nothing.
function darwinSanitizerGap(opts: CliOptions, bundle: NativeToolchain, host: string): Result<void, string> {
	const cpu = buildCpu(opts.targetOs, opts.cpuTarget);
	const target = cpu == "arm64" || cpu == "aarch64" ? "aarch64-macos" : "x86_64-macos";
	const folder = `lib/clang/${bundle.version.split(".")[0]}/lib/darwin`;
	for (const sanitizer of opts.sanitize == "" ? [] : opts.sanitize.split(",")) {
		const name = sanitizer == "address" ? "asan" : sanitizer == "thread" ? "tsan" : sanitizer == "undefined" ? "ubsan" : "";
		if (name == "") continue;
		const library = `${folder}/libclang_rt.${name}_osx_dynamic.dylib`;
		if (host != target || !exists(join(bundle.root, library))) {
			return Result.err(`native toolchain: --sanitize=${sanitizer} for ${target} needs ${library} built for that CPU, which only the bundle of such a Mac carries (this host is ${host})\n  → build on that Mac, or drop --sanitize`);
		}
	}
	return Result.ok(null);
}

// compiler-rt builds ASan and TSan for musl, and both run only in a dynamically linked executable: a static
// link fails on `_DYNAMIC` and a static-pie one stops at startup (LLVM 23.1.4, musl 1.2.5, x86_64).
function muslSanitizerGap(opts: CliOptions): Result<void, string> {
	for (const sanitizer of opts.sanitize == "" ? [] : opts.sanitize.split(",")) {
		if (sanitizer != "undefined") return Result.err(`native toolchain: --sanitize=${sanitizer} is not available on linux-musl: its runtime needs a dynamically linked executable and a musl build is static, zig cc fails it as well\n  → use --sanitize=undefined, or build for glibc without --abi=musl`);
	}
	return Result.ok(null);
}

// A Windows sanitizer link needs the standalone UBSan runtime beside the target's libraries; mingw has
// no ASan or TSan runtime, so those are refused whatever the bundle holds.
function windowsSanitizerGap(opts: CliOptions, root: string, name: string): Result<void, string> {
	for (const sanitizer of opts.sanitize == "" ? [] : opts.sanitize.split(",")) {
		if (sanitizer != "undefined") return Result.err(`native toolchain: --sanitize=${sanitizer} is not available on windows: mingw has no ${sanitizer} runtime, zig cc fails it as well\n  → use --sanitize=undefined, or drop --sanitize`);
	}
	if (opts.sanitize == "" && !debugUbChecks(opts)) return Result.ok(null);
	const folder = `runtime/${name.slice(0, name.length - 4)}`;
	for (const library of ["libclang_rt.ubsan_standalone.a", "libclang_rt.ubsan_standalone_cxx.a"]) {
		if (!exists(join(join(root, folder), library))) return Result.err(`native toolchain: UBSan on windows needs ${folder}/${library}, and ${root} does not ship it\n  → use a bundle that ships it, or build with --release`);
	}
	return Result.ok(null);
}

function selectionProbe(manifest: boolean): string {
	const root = sealProbe();
	if (root == "") return "";
	const identity = SEAL_LINES[0].slice(0, 64);
	if (!writeFile(join(root, "HOST"), `${hostKey()}\n`).ok) return "";
	if (!writeFile(join(root, "VERSION"), "1.2.3\n").ok) return "";
	if (!writeFile(join(root, "IDENTITY"), `${identity}\n`).ok) return "";
	if (manifest && !writeFile(join(root, "FILES.sha256"), "not a manifest\n").ok) return "";
	if (!ensureDir(join(root, "runtime")).ok || !writeFile(join(root, "runtime/x86_64-linux-gnu.2.31.cfg"), "").ok) return "";
	if (!writeFile(join(root, "runtime/x86_64-linux-gnu.2.31.cxx.cfg"), "").ok) return "";
	const resources = join(root, "lib/clang/1/lib/x86_64-unknown-linux-gnu");
	if (!ensureDir(resources).ok || !writeFile(join(resources, "libclang_rt.ubsan_standalone.a"), "").ok) return "";
	return root;
}

function linuxOptions(): CliOptions {
	const opts = newCliOptions();
	opts.targetOs = "linux";
	opts.cpuTarget = "x86_64";
	return opts;
}

test "selecting a bundle reads its identity and leaves payload verification to the first compile" {
	for (const manifest of [true, false]) {
		const root = selectionProbe(manifest);
		assert root != "";
		const opts = linuxOptions();
		assert selectNativeToolchain(opts, root, "").ok;
		assert opts.passC.contains(`-DMSC_NATIVE_TOOLCHAIN_${SEAL_LINES[0].slice(0, 64)}=1`);
		const error = verifySelectedToolchain();
		assert error.contains(manifest ? "invalid manifest entry not a manifest" : "FILES.sha256");
		assert verifySelectedToolchain() == "";
		const selected = selectedNativeToolchain();
		assert selected != null && selected.root == root && selected.identity == SEAL_LINES[0].slice(0, 64);
		assert removeAll(root).ok;
	}
}

test "a prepared release or danger build refuses __DATE__ and __TIME__, a debug build keeps its frame pointer" {
	const root = selectionProbe(true);
	assert root != "";
	for (const mode of [MODE_DEBUG, MODE_RELEASE, MODE_DANGER]) {
		const opts = linuxOptions();
		opts.mode = mode;
		assert selectNativeToolchain(opts, root, "").ok;
		assert opts.passC.contains("-Werror=date-time") == (mode != MODE_DEBUG);
		assert opts.passC.contains("-fno-omit-frame-pointer") == (mode == MODE_DEBUG);
	}
	verifySelectedToolchain();
	assert removeAll(root).ok;
}

test "a wasm bundle build keeps the console startup for every app mode and refuses only HCR" {
	const root = selectionProbe(true);
	assert root != "";
	assert writeFile(join(root, "runtime/wasm32-wasi.cfg"), "").ok;
	for (const appMode of ["console", "lib", "staticlib"]) {
		const opts = newCliOptions();
		opts.targetOs = "wasm";
		opts.appMode = appMode;
		assert selectNativeToolchain(opts, root, "").ok;
		assert opts.ccBinary.contains("--config=");
	}
	const hcr = newCliOptions();
	hcr.targetOs = "wasm";
	hcr.isHcr = true;
	const refused = selectNativeToolchain(hcr, root, "");
	assert !refused.ok;
	assert refused.error.contains("wasm32-wasi.cfg does not supply HCR startup");
	verifySelectedToolchain();
	assert removeAll(root).ok;
}

test "bare Wasm uses its own prepared config, not a WASI runtime" {
	const root = selectionProbe(true);
	assert root != "";
	const opts = newCliOptions();
	opts.targetOs = "bare";
	opts.cpuTarget = "wasm32";
	assert writeFile(join(root, "runtime/wasm32-wasi.cfg"), "").ok;
	assert !selectNativeToolchain(opts, root, "").ok;
	assert writeFile(join(root, "runtime/wasm32-bare.cfg"), "").ok;
	assert selectNativeToolchain(opts, root, "").ok;
	assert opts.ccConfigOwnsTarget;
	assert opts.ccBinary.contains("runtime/wasm32-bare.cfg");
	verifySelectedToolchain();
	assert removeAll(root).ok;
}

test "a build that names no target compiles for this machine's CPU ahead of --passC, keyed by the CPU's signature" {
	const x86 = hostCpuFlags("amd64", "x86 d 68747541");
	assert x86.ok && x86.value.startsWith("-march=native -DMSC_HOST_CPU_") && x86.value.endsWith("=1");
	const arm = hostCpuFlags("arm64", "apple 8765edea");
	assert arm.ok && arm.value.startsWith("-mcpu=native -DMSC_HOST_CPU_");
	assert x86.value.slice(14) != arm.value.slice(13);
	assert (try hostCpuFlags("amd64", "x86 d 68747541") catch "") == x86.value;
	const unknown = hostCpuFlags("arm64", "");
	assert !unknown.ok && unknown.error.contains("cannot be identified") && unknown.error.contains("--cpu=arm64");

	const root = selectionProbe(true);
	assert root != "";
	const config = join(root, `runtime/${nativeRuntimeConfig(platform, arch, "")}`);
	assert ensureDir(config.slice(0, config.lastIndexOf("/"))).ok && writeFile(config, `--target=${hostArch()}-apple-macos11.0\n`).ok;
	const host = newCliOptions();
	host.mode = MODE_RELEASE;
	host.passC = "-march=x86-64-v3";
	const selected = selectNativeToolchain(host, root, "");
	const signature = msHostCpuSignature();
	assert signature == msHostCpuSignature();
	if (platform == "linux" && arch == "arm64") assert signature.contains("CPU part") && signature.contains("Features");
	if (signature == "") {
		assert !selected.ok && selected.error.contains("cannot be identified");
	} else {
		assert selected.ok;
		const native = try hostCpuFlags(arch, signature) catch "";
		assert host.passC.contains(native) && host.passC.indexOf(native, 0) < host.passC.indexOf("-march=x86-64-v3", 0);
	}
	const named = linuxOptions();
	assert selectNativeToolchain(named, root, "").ok;
	assert !named.passC.contains("=native") && !named.passC.contains("MSC_HOST_CPU");
	verifySelectedToolchain();
	assert removeAll(root).ok;
}

test "a bundle with an unreadable identity is refused at selection" {
	const root = selectionProbe(true);
	assert root != "";
	assert writeFile(join(root, "IDENTITY"), "short\n").ok;
	const selected = selectNativeToolchain(linuxOptions(), root, "");
	assert !selected.ok;
	assert selected.error.contains("invalid IDENTITY");
	assert selectedNativeToolchain() == null;
	assert removeAll(root).ok;
}

test "the macOS SDK memo answers only for the developer directory it was taken under" {
	if (platform != "darwin") return;
	const stamps = join(cwd(), `out/sdkMemoProbe-${performance.now()}`);
	const sdk = join(stamps, "Fake.sdk");
	assert ensureDir(sdk).ok;
	const key = `${env.get("DEVELOPER_DIR")}\n${realpath("/var/db/xcode_select_link")}\n`;
	assert writeFile(join(stamps, "macos-sdk"), `${key}${sdk}`).ok;
	assert macosSdkPath(stamps) == sdk;
	assert writeFile(join(stamps, "macos-sdk"), `other\n${key}${sdk}`).ok;
	const real = macosSdkPath(stamps);
	assert real != sdk && isDir(real);
	assert (try readFile(join(stamps, "macos-sdk")) catch "") == `${key}${real}`;
	assert removeAll(stamps).ok;
}

test "a macOS build against the Mac's SDK keeps the bundle's deployment target and tells the driver its linker" {
	if (platform != "darwin") return;
	const root = selectionProbe(true);
	assert root != "";
	const config = join(root, `runtime/darwin/${hostArch()}-macos.cfg`);
	assert ensureDir(join(root, "runtime/darwin")).ok && writeFile(config, "-isysroot <CFGDIR>/sysroot\n").ok;
	const untargeted = newCliOptions();
	untargeted.mode = MODE_RELEASE;
	const refused = selectNativeToolchain(untargeted, root, "");
	assert !refused.ok && refused.error.contains("names no --target");
	assert writeFile(config, `--target=${hostArch()}-apple-macos11.0\n-isysroot <CFGDIR>/sysroot\n`).ok;
	const host = newCliOptions();
	host.mode = MODE_RELEASE;
	assert selectNativeToolchain(host, root, "").ok;
	assert host.passC.contains("-mlinker-version=811.2") && host.passL.contains("ld64.lld");
	assert host.passC.startsWith(`--target=${hostArch()}-apple-macos11.0 -isysroot `) && host.ccConfigOwnsTarget;
	verifySelectedToolchain();
	assert removeAll(root).ok;
}

test "a macOS debug build links the bundle's minimal UBSan archive itself and refuses a bundle without it" {
	const root = selectionProbe(true);
	assert root != "";
	assert ensureDir(join(root, "runtime/darwin")).ok && writeFile(join(root, "runtime/darwin/aarch64-macos.cfg"), "--target=aarch64-apple-macos11.0\n").ok;
	const options = (mode: number): CliOptions => {
		const opts = newCliOptions();
		opts.targetOs = "macos";
		opts.cpuTarget = "arm64";
		opts.mode = mode;
		return opts;
	};
	const gap = selectNativeToolchain(options(MODE_DEBUG), root, "");
	assert !gap.ok && gap.error.contains("lib/clang/1/lib/darwin/libclang_rt.ubsan_minimal_osx.a") && gap.error.contains("--release");
	const release = options(MODE_RELEASE);
	assert selectNativeToolchain(release, root, "").ok && !release.passL.contains("sanitize");
	assert ensureDir(join(root, "lib/clang/1/lib/darwin")).ok && writeFile(join(root, "lib/clang/1/lib/darwin/libclang_rt.ubsan_minimal_osx.a"), "").ok;
	const debug = options(MODE_DEBUG);
	assert selectNativeToolchain(debug, root, "").ok;
	assert debug.passL.contains("-fno-sanitize-link-runtime") && debug.passL.contains("lib/clang/1/lib/darwin/libclang_rt.ubsan_minimal_osx.a");
	const bundle: NativeToolchain = { root, version: "1.2.3", identity: "" };
	const sanitized = options(MODE_DEBUG);
	sanitized.sanitize = "thread";
	const elsewhere = darwinSanitizerGap(sanitized, bundle, "x86_64-linux");
	assert !elsewhere.ok && elsewhere.error.contains("--sanitize=thread for aarch64-macos") && elsewhere.error.contains("libclang_rt.tsan_osx_dynamic.dylib") && elsewhere.error.contains("this host is x86_64-linux");
	assert !darwinSanitizerGap(sanitized, bundle, "aarch64-macos").ok;
	assert writeFile(join(root, "lib/clang/1/lib/darwin/libclang_rt.tsan_osx_dynamic.dylib"), "").ok;
	assert darwinSanitizerGap(sanitized, bundle, "aarch64-macos").ok;
	assert !darwinSanitizerGap(sanitized, bundle, "x86_64-macos").ok;
	verifySelectedToolchain();
	assert removeAll(root).ok;
}

test "prepared runtimes are selected by both OS and CPU" {
	assert nativeRuntimeConfig("wasm", "wasm32", "") == "wasm32-wasi.cfg";
	assert nativeRuntimeConfig("linux", "amd64", "") == "x86_64-linux-gnu.2.31.cfg";
	assert nativeRuntimeConfig("linux", "x86_64", "") == "x86_64-linux-gnu.2.31.cfg";
	assert nativeRuntimeConfig("linux", "arm64", "") == "aarch64-linux-gnu.2.31.cfg";
	assert nativeRuntimeConfig("darwin", "arm64", "") == "darwin/aarch64-macos.cfg";
	assert nativeRuntimeConfig("macos", "x86_64", "") == "darwin/x86_64-macos.cfg";
	assert nativeRuntimeConfig("linux", "aarch64", "") == "aarch64-linux-gnu.2.31.cfg";
	assert nativeRuntimeConfig("linux", "arm", "") == "";
	assert nativeRuntimeConfig("windows", "amd64", "") == "windows/x86_64-windows-gnu.cfg";
	assert nativeRuntimeConfig("windows", "arm64", "") == "windows/aarch64-windows-gnu.cfg";
	assert nativeRuntimeConfig("windows", "arm", "") == "";
	assert nativeRuntimeConfig("wasm", "arm64", "") == "";
	assert nativeRuntimeConfig("linux", "amd64", "gnu") == "x86_64-linux-gnu.2.31.cfg";
	assert nativeRuntimeConfig("linux", "x86_64", "musl") == "x86_64-linux-musl.cfg";
	assert nativeRuntimeConfig("linux", "arm64", "musl") == "aarch64-linux-musl.cfg";
	assert nativeRuntimeConfig("linux", "arm", "musl") == "";
}

test "a bundle without the musl runtime refuses --abi=musl naming it, and with it selects it" {
	const root = selectionProbe(true);
	assert root != "";
	const opts = linuxOptions();
	opts.abi = "musl";
	const refused = selectNativeToolchain(opts, root, "");
	assert !refused.ok && refused.error.contains("prepared runtime for linux-musl/x86_64 is not installed");
	assert writeFile(join(root, "runtime/x86_64-linux-musl.cfg"), "").ok;
	assert writeFile(join(root, "runtime/x86_64-linux-musl.cxx.cfg"), "").ok;
	const chosen = linuxOptions();
	chosen.abi = "musl";
	assert selectNativeToolchain(chosen, root, "").ok;
	assert chosen.ccBinary.contains("x86_64-linux-musl.cfg") && !chosen.ccBinary.contains("gnu.2.31");
	verifySelectedToolchain();
	assert removeAll(root).ok;
}

function windowsOptions(cpu: string, sanitize: string, mode: number): CliOptions {
	const opts = newCliOptions();
	opts.targetOs = "windows";
	opts.cpuTarget = cpu;
	opts.sanitize = sanitize;
	opts.mode = mode;
	return opts;
}

test "a prepared Windows build takes UBSan only where the bundle ships the standalone runtime, and refuses ASan and TSan" {
	const root = selectionProbe(true);
	assert root != "";
	for (const cpu of ["x86_64", "arm64"]) {
		const stem = cpu == "x86_64" ? "x86_64" : "aarch64";
		const folder = join(root, `runtime/windows/${stem}-windows-gnu`);
		assert ensureDir(folder).ok;
		assert writeFile(join(root, `runtime/windows/${stem}-windows-gnu.cfg`), "").ok;
		for (const mode of [0, MODE_RELEASE]) {
			for (const san of ["address", "thread", "undefined,address"]) {
				const refused = selectNativeToolchain(windowsOptions(cpu, san, mode), root, "");
				assert !refused.ok && refused.error.contains("is not available on windows") && refused.error.contains("zig cc fails it as well");
			}
		}
		const gap = selectNativeToolchain(windowsOptions(cpu, "undefined", MODE_RELEASE), root, "");
		assert !gap.ok && gap.error.contains(`runtime/windows/${stem}-windows-gnu/libclang_rt.ubsan_standalone.a`);
		assert selectNativeToolchain(windowsOptions(cpu, "", MODE_RELEASE), root, "").ok;
		const debugGap = selectNativeToolchain(windowsOptions(cpu, "", 0), root, "");
		assert !debugGap.ok && debugGap.error.contains("libclang_rt.ubsan_standalone.a");
		assert writeFile(join(folder, "libclang_rt.ubsan_standalone.a"), "").ok;
		const cxxGap = selectNativeToolchain(windowsOptions(cpu, "undefined", MODE_RELEASE), root, "");
		assert !cxxGap.ok && cxxGap.error.contains("libclang_rt.ubsan_standalone_cxx.a");
		assert writeFile(join(folder, "libclang_rt.ubsan_standalone_cxx.a"), "").ok;
		assert selectNativeToolchain(windowsOptions(cpu, "undefined", MODE_RELEASE), root, "").ok;
		assert selectNativeToolchain(windowsOptions(cpu, "", 0), root, "").ok;
		const dll = windowsOptions(cpu, "undefined", 0);
		dll.appMode = "lib";
		assert selectNativeToolchain(dll, root, "").ok;
	}
	verifySelectedToolchain();
	assert removeAll(root).ok;
}

test "a prepared Linux sanitizer link names its target after the config and needs the C++ config, a debug one included" {
	const root = selectionProbe(true);
	assert root != "";
	assert remove(join(root, "runtime/x86_64-linux-gnu.2.31.cxx.cfg")).ok;
	assert remove(join(root, "lib/clang/1/lib/x86_64-unknown-linux-gnu/libclang_rt.ubsan_standalone.a")).ok;
	for (const abi of ["gnu", "musl"]) {
		const stem = abi == "gnu" ? "x86_64-linux-gnu.2.31" : "x86_64-linux-musl";
		assert writeFile(join(root, `runtime/${stem}.cfg`), "").ok;
		const triple = `--target=x86_64-unknown-linux-${abi}`;
		const plain = linuxOptions();
		plain.abi = abi;
		plain.mode = MODE_RELEASE;
		assert selectNativeToolchain(plain, root, "").ok;
		assert !plain.ccBinary.contains("--target=");
		const cxxGap = linuxOptions();
		cxxGap.abi = abi;
		const noCxx = selectNativeToolchain(cxxGap, root, "");
		assert !noCxx.ok && noCxx.error.contains(`runtime/${stem}.cxx.cfg`);
		assert writeFile(join(root, `runtime/${stem}.cxx.cfg`), "").ok;
		if (abi == "gnu") {
			const resources = join(root, "lib/clang/1/lib/x86_64-unknown-linux-gnu");
			assert ensureDir(resources).ok;
			for (const pair of [["address", "libclang_rt.asan.a"], ["thread", "libclang_rt.tsan.a"], ["undefined", "libclang_rt.ubsan_standalone.a"]]) {
				const wanted = linuxOptions();
				wanted.sanitize = pair[0];
				const gap = selectNativeToolchain(wanted, root, "");
				assert !gap.ok && gap.error.contains(`--sanitize=${pair[0]} on linux needs lib/clang/1/lib/x86_64-unknown-linux-gnu/${pair[1]}`) && gap.error.contains("--cc=clang");
				if (pair[0] == "undefined") {
					const debugGap = selectNativeToolchain(linuxOptions(), root, "");
					assert !debugGap.ok && debugGap.error.contains("a debug build on linux reports undefined behaviour through lib/clang/1/lib/x86_64-unknown-linux-gnu/libclang_rt.ubsan_standalone.a") && debugGap.error.contains("--release");
				}
				assert writeFile(join(resources, pair[1]), "").ok;
				assert selectNativeToolchain(wanted, root, "").ok;
			}
		}
		const debug = linuxOptions();
		debug.abi = abi;
		assert selectNativeToolchain(debug, root, "").ok;
		assert debug.ccBinary.endsWith(triple) && debug.ccBinary.indexOf(".cfg") < debug.ccBinary.indexOf(triple);
		const explicit = linuxOptions();
		explicit.abi = abi;
		explicit.sanitize = abi == "gnu" ? "address" : "undefined";
		assert selectNativeToolchain(explicit, root, "").ok;
		assert explicit.ccBinary.endsWith(triple);
	}
	verifySelectedToolchain();
	assert removeAll(root).ok;
}

test "a prepared musl build refuses ASan and TSan by name, as an executable and as a library" {
	const root = selectionProbe(true);
	assert root != "";
	for (const stem of ["x86_64-linux-musl", "aarch64-linux-musl"]) {
		assert writeFile(join(root, `runtime/${stem}.cfg`), "").ok;
		assert writeFile(join(root, `runtime/${stem}.cxx.cfg`), "").ok;
		for (const san of ["address", "thread", "undefined,thread"]) {
			for (const appMode of ["console", "lib"]) {
				const opts = linuxOptions();
				opts.abi = "musl";
				opts.cpuTarget = stem.slice(0, stem.indexOf("-"));
				opts.sanitize = san;
				opts.appMode = appMode;
				const refused = selectNativeToolchain(opts, root, "");
				assert !refused.ok && refused.error.contains(`--sanitize=${san.endsWith("thread") ? "thread" : "address"} is not available on linux-musl`);
				assert refused.error.contains("dynamically linked");
			}
		}
		const undefinedOnly = linuxOptions();
		undefinedOnly.abi = "musl";
		undefinedOnly.cpuTarget = stem.slice(0, stem.indexOf("-"));
		undefinedOnly.sanitize = "undefined";
		assert selectNativeToolchain(undefinedOnly, root, "").ok;
	}
	verifySelectedToolchain();
	assert removeAll(root).ok;
}

test "bundle checksums require a complete lowercase SHA256" {
	assert isSha256("0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef");
	assert !isSha256("");
	assert !isSha256("0123456789abcdef");
	assert !isSha256("G123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef");
}

test "bundle manifest paths cannot escape or inject checksum records" {
	assert bundlePathSafe("bin/clang++");
	assert bundlePathSafe("notices/source provenance.json");
	for (const path of ["", "/bin/clang", "../clang", "bin/../clang", "bin//clang", "./bin/clang", "C:/clang", "bin\\clang", "bin/clang\nextra", "bin/clang\t"]) {
		assert !bundlePathSafe(path);
	}
}

export struct BundleSource {
	host: string;
	url: string;
	sha256: string;
	identity: string;
}

// One row per host whose prepared bundle is published.
const PUBLISHED_BUNDLES: BundleSource[] = [
	{ host: "x86_64-linux", url: "https://github.com/metascriptlang/msc-toolchain/releases/download/llvm-23.1.4-1/msc-toolchain-x86_64-linux-23.1.4-1b0b6b3a925b.tar.xz", sha256: "4840e05982e7cd4ce67b8be5a54355a3c65bb6b74960523709e84774fa51b63a", identity: "1b0b6b3a925b99a61a78260fbaaa9927a3a4a06c6ea88a36e83f87de254beb1f" },
	{ host: "aarch64-macos", url: "https://github.com/metascriptlang/msc-toolchain/releases/download/llvm-23.1.4-1/msc-toolchain-aarch64-macos-23.1.4-3c9cb34b9acc.tar.xz", sha256: "1213c12d7192a4c9a837654f7ca39e8866bbfcf4041dffa1c2ee78c63357ca57", identity: "3c9cb34b9acc149a1615b2419449d20c97bab23f5d36bd724f30521730249817" },
	{ host: "x86_64-windows", url: "https://github.com/metascriptlang/msc-toolchain/releases/download/llvm-23.1.4-1/msc-toolchain-x86_64-windows-23.1.4-c3e8078fad04.tar.xz", sha256: "37a397ad378945966b1fd7d58859f537ca68400b8ece72e57c150000a65151de", identity: "c3e8078fad0475be01f4d1bb608277deb9324b7c00a50542a551d9c6e42d026d" },
	{ host: "aarch64-linux", url: "https://github.com/metascriptlang/msc-toolchain/releases/download/llvm-23.1.4-1/msc-toolchain-aarch64-linux-23.1.4-d50f364b60bd.tar.xz", sha256: "b974279eee23de3c8dec75d97211762f173678f24b584270dbe67e95794924d9", identity: "d50f364b60bdb38251e3333b95a7cc541d74b30e33eec0977df5cefb4634ccdb" },
	{ host: "x86_64-macos", url: "https://github.com/metascriptlang/msc-toolchain/releases/download/llvm-23.1.4-1/msc-toolchain-x86_64-macos-23.1.4-d5f98a43102a.tar.xz", sha256: "9edd6ed82f40299ef7180ebed25255bb25a50627d304d6cc20b7f19350244214", identity: "d5f98a43102a0d2b24ee60026b87d1051e50078f23ee2f9362b402023a483a56" },
];

const INSTALL_LEFTOVER_SECONDS = 3600;

// MSC_TOOLCHAIN_ARCHIVE=<archive path or file:// url>,<archive sha256>,<bundle IDENTITY> stands in for the table.
function bundleSourceFor(host: string): Result<BundleSource, string> {
	const override = env.get("MSC_TOOLCHAIN_ARCHIVE");
	if (override != "") {
		const parts = override.split(",");
		if (parts.length != 3 || !isSha256(parts[1]) || !isSha256(parts[2])) {
			return Result.err("MSC_TOOLCHAIN_ARCHIVE must be <archive>,<archive sha256>,<bundle IDENTITY>");
		}
		return Result.ok({ host, url: parts[0], sha256: parts[1], identity: parts[2] });
	}
	for (const row of PUBLISHED_BUNDLES) {
		if (row.host == host) return Result.ok(row);
	}
	return Result.err(`no prepared toolchain bundle is published for host '${host}'`);
}

function localArchivePath(url: string): string {
	if (url.startsWith("http://") || url.startsWith("https://")) return "";
	if (!url.startsWith("file://")) return url;
	const path = url.slice(7);
	return platform == "windows" && path.length > 2 && path.charAt(0) == "/" && path.charAt(2) == ":" ? path.slice(1) : path;
}

function tarProgram(): string {
	const system = env.get("SystemRoot");
	return platform == "windows" && system != "" ? join(system, "System32/tar.exe") : "tar";
}

// An archive holds exactly one top-level directory, which extraction strips.
function archiveTopLevel(archive: string): Result<void, string> {
	const listed = execFileCapture(tarProgram(), ["tf", archive]);
	if (!listed.ok) return Result.err(`native toolchain: cannot list ${archive}: ${listed.error.message}`);
	let top = "";
	for (const raw of listed.value.split("\n")) {
		let path = raw.endsWith("\r") ? raw.slice(0, raw.length - 1) : raw;
		if (path.startsWith("./")) path = path.slice(2);
		if (path == "") continue;
		const first = path.split("/")[0];
		if (first == "" || first == "." || first == ".." || first.indexOf(":") >= 0) return Result.err(`native toolchain: archive entry ${path} is not under a top-level directory`);
		if (top == "") top = first;
		else if (first != top) return Result.err(`native toolchain: archive has more than one top-level entry (${top}, ${first})`);
	}
	if (top == "") return Result.err(`native toolchain: ${archive} is empty`);
	return Result.ok(null);
}

// The payload is checked in full, with the manifest, identity and compiler version, before the directory is visible.
function verifyStagedBundle(stage: string, source: BundleSource): Result<void, string> {
	const notices = readDir(join(stage, "notices"));
	if (notices.length == 0) return Result.err("native toolchain: the bundle ships no notices/");
	const bundle = try validateNativeToolchain(stage, "", "");
	if (bundle.identity != source.identity) return Result.err(`native toolchain: bundle identity ${bundle.identity} does not match the expected ${source.identity}`);
	return Result.ok(null);
}

function installFromArchive(archive: string, source: BundleSource, stage: string, final: string): Result<string, string> {
	const digest = try fileSha256(archive);
	if (digest != source.sha256) return Result.err(`native toolchain: archive sha256 ${digest} does not match the expected ${source.sha256}`);
	try archiveTopLevel(archive);
	if (!ensureDir(stage).ok) return Result.err(`native toolchain: cannot create ${stage}`);
	const extracted = execFileCapture(tarProgram(), ["xf", archive, "-C", stage, "--strip-components=1"]);
	const checked: Result<void, string> = extracted.ok ? verifyStagedBundle(stage, source) : Result.err(`native toolchain: cannot extract ${archive}: ${extracted.error.message}`);
	if (!checked.ok) {
		removeAll(stage);
		return Result.err(checked.error);
	}
	if (!publishStaged(stage, final) && !exists(join(final, "IDENTITY"))) {
		return Result.err(`native toolchain: cannot install the bundle at ${final}; it exists without a verified payload\n  → remove ${final} and re-run`);
	}
	return Result.ok(final);
}

// A leftover of a killed install is never selected (it is no directory a lookup names); one that has not
// moved for an hour belongs to no running install and goes.
function sweepInstallLeftovers(toolchains: string): void {
	for (const entry of readDir(toolchains)) {
		const name = entry.endsWith("/") ? entry.slice(0, entry.length - 1) : entry;
		if (!name.startsWith("msc-toolchain.install.")) continue;
		const path = join(toolchains, name);
		if (nowSeconds() - modifiedTime(path) > INSTALL_LEFTOVER_SECONDS) removeAll(path);
	}
}

function installBundle(base: string, source: BundleSource, assumeYes: boolean): Result<string, string> {
	const toolchains = join(base, "toolchains");
	sweepInstallLeftovers(toolchains);
	const final = installedBundleDir(base, source.identity);
	const stage = join(toolchains, `msc-toolchain.install.${Date.now()}.${Math.floor(Math.random() * 1000000000)}`);
	const local = localArchivePath(source.url);
	if (local != "") return installFromArchive(local, source, stage, final);
	if (!autoInstallAllowed(assumeYes) && !promptInstall(`Download the prepared toolchain bundle from ${source.url} to ${final}? [y/N] `)) {
		return Result.err("native toolchain: not installed\n  → accept the download, or set MSC_AUTO_INSTALL_CC=1");
	}
	if (!ensureDir(toolchains).ok) return Result.err(`native toolchain: cannot create ${toolchains}`);
	const archive = `${stage}.archive`;
	eprintln(`Downloading the prepared toolchain bundle (${source.host})…`);
	const fetched = exec(`curl -fL --retry 3 -o "${archive}" "${source.url}"`);
	const installed: Result<string, string> = fetched.ok ? installFromArchive(archive, source, stage, final) : Result.err(`native toolchain: failed to download ${source.url}`);
	remove(archive);
	return installed;
}

function bundleIdentityAt(dir: string): string {
	return (try readFile(join(dir, "IDENTITY")) catch "").trim();
}

function installedBundleDir(base: string, identity: string): string {
	return join(join(base, "toolchains"), identity);
}

function installBase(compilerRoot: string, home: string): string {
	return home != "" ? home : compilerRoot;
}

// An implicit bundle is the one this msc pins: beside the compiler's runtime root, installed under its identity
// in the MetaScript home (a source-tree compiler finds it the way an installed one does), or the home's
// unversioned directory.
function pinnedBundleDirs(compilerRoot: string, home: string, identity: string): string[] {
	const dirs: string[] = [];
	if (compilerRoot != "") dirs.push(join(compilerRoot, "msc-toolchain"));
	const base = installBase(compilerRoot, home);
	if (base != "") dirs.push(installedBundleDir(base, identity));
	if (home != "") dirs.push(join(home, "msc-toolchain"));
	return dirs;
}

function unversionedBundleDirs(compilerRoot: string, home: string): string[] {
	const dirs: string[] = [];
	if (compilerRoot != "") dirs.push(join(compilerRoot, "msc-toolchain"));
	if (home != "") dirs.push(join(home, "msc-toolchain"));
	return dirs;
}

function firstExisting(dirs: string[]): string {
	for (const dir of dirs) {
		if (exists(dir)) return dir;
	}
	return "";
}

function implicitBundle(compilerRoot: string, home: string, identity: string): string {
	for (const dir of pinnedBundleDirs(compilerRoot, home, identity)) {
		if (bundleIdentityAt(dir) == identity) return dir;
	}
	return "";
}

function requestedBundle(compilerRoot: string, explicit: string, assumeYes: boolean, home: string = "", host: string = hostKey(), tool: boolean = false): Result<string, string> {
	if (explicit != "") return Result.ok(explicit);
	const hint = tool ? "\n  → msc cc, msc c++ and msc ar run the prepared bundle only; use msc build --cc=zig or --cc=<path> to select another compiler." : "\n  → use --cc=zig or --cc=<path> to select another compiler.";
	const source = bundleSourceFor(host);
	if (!source.ok) {
		const unversioned = firstExisting(unversionedBundleDirs(compilerRoot, home));
		if (unversioned == "") return Result.err(`${source.error}${hint}`);
		return Result.err(`native toolchain: ${unversioned} has no pinned identity to be compared with: ${source.error}\n  → select it with MSC_NATIVE_TOOLCHAIN=${unversioned}`);
	}
	const pinned = source.value.identity;
	const found = implicitBundle(compilerRoot, home, pinned);
	if (found != "") return Result.ok(found);
	const base = installBase(compilerRoot, home);
	const installed: Result<string, string> = base == "" ? Result.err("msc has no runtime directory to install a toolchain beside") : installBundle(base, source.value, assumeYes);
	if (installed.ok) return installed;
	const other = firstExisting(pinnedBundleDirs(compilerRoot, home, pinned));
	const context = other == "" ? "" : `native toolchain: ${other} holds identity ${bundleIdentityAt(other) == "" ? "<none>" : bundleIdentityAt(other)}, but this msc pins ${pinned}\n`;
	return Result.err(`${context}${installed.error}${hint}`);
}

function selectZig(opts: CliOptions): void {
	if (cmdExists("zig")) {
		opts.ccBinary = "zig cc";
		return;
	}
	const zig = ensureZig(opts.autoYes);
	if (zig == "") stopBuild();
	opts.ccBinary = `${quoteCcArg(zig)} cc`;
}

// Resolve (installing if needed) the compiler to use. Every command that emits C must call this —
// cmdBuildC and cmdTest both do; cmdRun reaches it through cmdBuildC. LTO capability checks live in
// cc.ms (ltoBroken/resolveLto) and run right after this, once the compiler is known.
export function bundledNativeTool(name: string): string {
	let root = env.get("MSC_NATIVE_TOOLCHAIN") ?? "";
	if (root == "") {
		const source = bundleSourceFor(hostKey());
		if (!source.ok) return "";
		root = implicitBundle(resolveRuntimeDir(), metascriptHome(), source.value.identity);
	}
	if (root == "") return "";
	const tool = join(join(root, "bin"), `${name}${platform == "windows" ? ".exe" : ""}`);
	return exists(tool) ? tool : "";
}

export function resolveCC(opts: CliOptions, stampRoot: string): void {
	resolveCCIn(opts, stampRoot, resolveRuntimeDir(), env.get("MSC_NATIVE_TOOLCHAIN"), metascriptHome());
}

// With no --cc the prepared bundle builds every target; a target it carries no runtime for and a host with no
// bundle both fail naming the alternatives, and Zig is used only when --cc=zig asks for it.
function resolveCCIn(opts: CliOptions, stampRoot: string, compilerRoot: string, explicit: string, home: string = ""): void {
	if (opts.ccBinary == "zig") {
		selectZig(opts);
		return;
	}
	const wantBundle = opts.ccBinary == "bundle";
	if (wantBundle) opts.ccBinary = "";
	if (opts.ccBinary != "" || opts.ccCompiler != 0) return;
	if (opts.targetOs == "solana" || opts.targetOs == "emcc") return;

	const native = requestedBundle(compilerRoot, explicit, opts.autoYes, home, hostKey(), isCompilerToolCommand(opts.command));
	const selected: Result<void, string> = native.ok ? selectNativeToolchain(opts, native.value, stampRoot) : Result.err(native.error);
	if (!selected.ok) {
		eprintln(`error: ${selected.error}`);
		stopBuild();
	}
	opts.ccCompiler = CC_PREPARED;
}

function installRoot(): string {
	const root = join(cwd(), `out/bundleInstallProbe-${performance.now()}`);
	return ensureDir(root).ok ? realpath(root).replaceAll("\\", "/") : "";
}

// Archives `source` (a directory) as <name>.tar under root, returning the archive path.
function tarOf(root: string, source: string, name: string): string {
	const slash = source.lastIndexOf("/");
	const archive = join(root, `${name}.tar`);
	return execFileCapture(tarProgram(), ["cf", archive, "-C", source.slice(0, slash), source.slice(slash + 1)]).ok ? archive : "";
}

function bundleSourceOf(archive: string, identity: string): BundleSource {
	return { host: hostKey(), url: archive, sha256: (try fileSha256(archive) catch ""), identity };
}

const OTHER_IDENTITY = "1111111111111111111111111111111111111111111111111111111111111111";

// Stands in for the pinned row of this host; the returned text restores the caller's own override.
function pinIdentity(identity: string, archive: string = "/nowhere/bundle.tar", sha256: string = SEAL_LINES[0].slice(0, 64)): string {
	const before = env.get("MSC_TOOLCHAIN_ARCHIVE");
	env.set("MSC_TOOLCHAIN_ARCHIVE", `${archive},${sha256},${identity}`);
	return before;
}

function unpin(before: string): void {
	if (before == "") env.delete("MSC_TOOLCHAIN_ARCHIVE");
	else env.set("MSC_TOOLCHAIN_ARCHIVE", before);
}

function identityDir(dir: string, identity: string): boolean {
	return ensureDir(dir).ok && writeFile(join(dir, "IDENTITY"), `${identity}\n`).ok && writeFile(join(dir, "payload"), "keep").ok;
}

function untouched(dir: string, identity: string): boolean {
	return (try readFile(join(dir, "IDENTITY")) catch "") == `${identity}\n` && (try readFile(join(dir, "payload")) catch "") == "keep";
}

function leftovers(root: string): number {
	let count = 0;
	for (const entry of readDir(root)) {
		if (entry.startsWith("msc-toolchain.install.")) count++;
	}
	return count;
}

test "an archive with the wrong sha256 is refused before anything is extracted" {
	const root = installRoot();
	assert root != "";
	const dir = join(root, "top");
	assert ensureDir(dir).ok && writeFile(join(dir, "a.txt"), "a").ok;
	const archive = tarOf(root, dir, "good");
	assert archive != "";
	const source = bundleSourceOf(archive, SEAL_LINES[0].slice(0, 64));
	const wrong = { host: source.host, url: archive, sha256: SEAL_LINES[0].slice(0, 64), identity: source.identity };
	const installed = installFromArchive(archive, wrong, join(root, "msc-toolchain.install.1"), join(root, "msc-toolchain"));
	assert !installed.ok && installed.error.contains("does not match the expected");
	assert leftovers(root) == 0 && !exists(join(root, "msc-toolchain"));
	assert removeAll(root).ok;
}

test "an archive with two top-level entries is refused before extraction" {
	const root = installRoot();
	assert root != "";
	const dir = join(root, "pack");
	assert ensureDir(join(dir, "one")).ok && ensureDir(join(dir, "two")).ok;
	assert writeFile(join(dir, "one/a.txt"), "a").ok && writeFile(join(dir, "two/b.txt"), "b").ok;
	const archive = join(root, "two.tar");
	assert execFileCapture(tarProgram(), ["cf", archive, "-C", dir, "one", "two"]).ok;
	const installed = installFromArchive(archive, bundleSourceOf(archive, SEAL_LINES[0].slice(0, 64)), join(root, "msc-toolchain.install.1"), join(root, "msc-toolchain"));
	assert !installed.ok && installed.error.contains("more than one top-level entry");
	assert leftovers(root) == 0;
	assert removeAll(root).ok;
}

test "an archive installs verified, a second install adopts the first, and the install is discovered" {
	if (platform == "windows") return;
	const root = installRoot();
	assert root != "";
	const bundle = scopeBundle(true);
	assert bundle != "";
	const identity = (try readFile(join(bundle, "IDENTITY")) catch "").trim();
	const archive = tarOf(root, bundle, "bundle");
	assert archive != "";
	const source = bundleSourceOf(archive, identity);
	const final = installedBundleDir(root, identity);
	assert implicitBundle(root, "", identity) == "";
	const first = installFromArchive(archive, source, join(root, "toolchains/msc-toolchain.install.1"), final);
	assert first.ok && first.value == final;
	const second = installFromArchive(archive, source, join(root, "toolchains/msc-toolchain.install.2"), final);
	assert second.ok && second.value == final;
	assert leftovers(join(root, "toolchains")) == 0;
	assert implicitBundle(root, "", identity) == final;
	assert implicitBundle(root, "", OTHER_IDENTITY) == "";
	assert validateNativeToolchain(final, "", "").ok;
	assert removeAll(root).ok && removeAll(bundle).ok;
}

test "a payload that fails its manifest, a wrong identity or missing notices never becomes visible" {
	if (platform == "windows") return;
	const root = installRoot();
	assert root != "";
	const bundle = scopeBundle(true);
	assert bundle != "";
	const identity = (try readFile(join(bundle, "IDENTITY")) catch "").trim();
	const final = join(root, "msc-toolchain");
	const stage = join(root, "msc-toolchain.install.1");
	const good = tarOf(root, bundle, "good");
	const wrongIdentity = installFromArchive(good, bundleSourceOf(good, SEAL_LINES[0].slice(0, 64)), stage, final);
	assert !wrongIdentity.ok && wrongIdentity.error.contains("does not match the expected");
	assert writeFile(join(bundle, "runtime/t1/a.o"), "tampered").ok;
	const tampered = tarOf(root, bundle, "tampered");
	const refused = installFromArchive(tampered, bundleSourceOf(tampered, identity), stage, final);
	assert !refused.ok && refused.error.contains("verification failed");
	assert removeAll(join(bundle, "notices")).ok;
	const bare = tarOf(root, bundle, "bare");
	const noNotices = installFromArchive(bare, bundleSourceOf(bare, identity), stage, final);
	assert !noNotices.ok;
	assert leftovers(root) == 0 && !exists(final);
	assert removeAll(root).ok && removeAll(bundle).ok;
}

test "the leftovers of a killed install are never selected and the next install sweeps the stale ones" {
	if (platform == "windows") return;
	const root = installRoot();
	assert root != "";
	const dead = join(root, "msc-toolchain.install.1");
	const partial = join(root, "msc-toolchain.install.1.archive");
	const live = join(root, "msc-toolchain.install.2");
	assert ensureDir(join(dead, "bin")).ok && writeFile(partial, "half").ok && ensureDir(live).ok;
	assert execFileCapture("touch", ["-t", "202001010000", dead, partial]).ok;
	assert implicitBundle(root, "", SEAL_LINES[0].slice(0, 64)) == "";
	sweepInstallLeftovers(root);
	assert !exists(dead) && !exists(partial) && exists(live);
	assert removeAll(root).ok;
}

test "the bundle source is the table row of the host, or the override, and fails loud without either" {
	const absent = bundleSourceFor("nowhere-nothing");
	if (env.get("MSC_TOOLCHAIN_ARCHIVE") == "") assert !absent.ok && absent.error.contains("nowhere-nothing");
	assert localArchivePath("file:///tmp/x.tar") == "/tmp/x.tar";
	assert localArchivePath("/tmp/x.tar") == "/tmp/x.tar";
	assert localArchivePath("https://example.com/x.tar") == "";
}

test "an adjacent bundle builds by default the target it carries, and refuses a target it lacks without Zig" {
	const root = installRoot();
	assert root != "";
	const bundle = selectionProbe(true);
	assert bundle != "";
	assert rename(bundle, join(root, "msc-toolchain")).ok;
	const pinned = pinIdentity(SEAL_LINES[0].slice(0, 64));
	const opts = linuxOptions();
	resolveCCIn(opts, "", root, "");
	assert opts.ccCompiler == CC_PREPARED;
	assert opts.ccBinary.contains(join(root, "msc-toolchain"));
	verifySelectedToolchain();
	const home = env.get("HOME");
	const zigDir = join(root, ".metascript/zig");
	assert ensureDir(zigDir).ok;
	assert writeFile(zigBinaryIn(zigDir), "probe").ok;
	env.set("HOME", root);
	const wasm = linuxOptions();
	wasm.targetOs = "wasm";
	wasm.cpuTarget = "wasm32";
	setRecoverableBuild(true);
	let stopped = false;
	try {
		resolveCCIn(wasm, "", root, "");
	} catch (error) {
		stopped = true;
	}
	setRecoverableBuild(false);
	env.set("HOME", home);
	unpin(pinned);
	assert stopped;
	const refused = selectNativeToolchain(wasm, join(root, "msc-toolchain"), "");
	assert !refused.ok && refused.error.contains("is not installed in") && refused.error.contains("--cc=zig");
	assert removeAll(root).ok;
}

test "a source-tree compiler finds the bundle installed in the MetaScript home" {
	const home = installRoot();
	const tree = installRoot();
	assert home != "" && tree != "";
	const bundle = selectionProbe(true);
	assert bundle != "";
	assert rename(bundle, join(home, "msc-toolchain")).ok;
	const pinned = pinIdentity(SEAL_LINES[0].slice(0, 64));
	assert implicitBundle(tree, "", SEAL_LINES[0].slice(0, 64)) == "";
	assert implicitBundle(tree, home, SEAL_LINES[0].slice(0, 64)) == join(home, "msc-toolchain");
	const opts = linuxOptions();
	resolveCCIn(opts, "", tree, "", home);
	unpin(pinned);
	assert opts.ccCompiler == CC_PREPARED;
	assert opts.ccBinary.contains(join(home, "msc-toolchain"));
	verifySelectedToolchain();
	assert removeAll(home).ok && removeAll(tree).ok;
}

test "the bundle alias explicitly selects an adjacent prepared toolchain" {
	const root = installRoot();
	assert root != "";
	const bundle = selectionProbe(true);
	assert bundle != "";
	assert rename(bundle, join(root, "msc-toolchain")).ok;
	const pinned = pinIdentity(SEAL_LINES[0].slice(0, 64));
	const opts = linuxOptions();
	opts.ccBinary = "bundle";
	resolveCCIn(opts, "", root, "");
	unpin(pinned);
	assert opts.ccCompiler == CC_PREPARED;
	assert opts.ccBinary.contains(join(root, "msc-toolchain"));
	verifySelectedToolchain();
	assert removeAll(root).ok;
}

test "an explicit bundle path selects it without an adjacent installation" {
	const bundle = selectionProbe(true);
	assert bundle != "";
	const pinned = pinIdentity(OTHER_IDENTITY);
	const opts = linuxOptions();
	resolveCCIn(opts, "", "", bundle);
	unpin(pinned);
	assert opts.ccCompiler == CC_PREPARED;
	assert opts.ccBinary.contains(bundle);
	verifySelectedToolchain();
	assert removeAll(bundle).ok;
}

test "an unpublished requested bundle fails naming the host and explicit alternatives" {
	if (env.get("MSC_TOOLCHAIN_ARCHIVE") != "") return;
	const root = installRoot();
	assert root != "";
	const refused = requestedBundle(root, "", false, "", "riscv64-linux");
	assert !refused.ok;
	assert refused.error.contains("no prepared toolchain bundle is published for host 'riscv64-linux'");
	assert refused.error.contains("--cc=zig") && refused.error.contains("--cc=<path>");
	assert removeAll(root).ok;
}

test "msc cc refuses a target its bundle lacks without offering --cc, which it does not take, and msc build still does" {
	const bundle = selectionProbe(true);
	assert bundle != "";
	for (const command of ["cc", "c++", "ar"]) {
		const wasm = linuxOptions();
		wasm.targetOs = "wasm";
		wasm.cpuTarget = "wasm32";
		wasm.command = command;
		const refused = selectNativeToolchain(wasm, bundle, "");
		assert !refused.ok && refused.error.contains("is not installed in");
		assert refused.error.contains(`msc ${command} builds only the targets its bundle carries`) && refused.error.contains("use msc build --cc=zig or --cc=<path> for another target");
		assert !refused.error.contains("select another compiler with");
	}
	const build = linuxOptions();
	build.targetOs = "wasm";
	build.cpuTarget = "wasm32";
	build.command = "build";
	const refused = selectNativeToolchain(build, bundle, "");
	assert !refused.ok && refused.error.endsWith("→ install a bundle that carries it, or select another compiler with --cc=zig or --cc=<path>");
	assert removeAll(bundle).ok;
}

test "msc cc with no bundle for its host points at msc build for another compiler, msc build at --cc" {
	if (env.get("MSC_TOOLCHAIN_ARCHIVE") != "") return;
	const root = installRoot();
	assert root != "";
	const tool = requestedBundle(root, "", false, "", "riscv64-linux", true);
	assert !tool.ok && tool.error.endsWith("→ msc cc, msc c++ and msc ar run the prepared bundle only; use msc build --cc=zig or --cc=<path> to select another compiler.");
	const build = requestedBundle(root, "", false, "", "riscv64-linux");
	assert !build.ok && build.error.endsWith("→ use --cc=zig or --cc=<path> to select another compiler.");
	assert removeAll(root).ok;
}

test "an unversioned bundle on a host with no published row is refused, naming how to select it" {
	if (env.get("MSC_TOOLCHAIN_ARCHIVE") != "") return;
	const root = installRoot();
	const home = installRoot();
	assert root != "" && home != "";
	assert identityDir(join(home, "msc-toolchain"), OTHER_IDENTITY);
	const refused = requestedBundle(root, "", false, home, "riscv64-linux");
	assert !refused.ok;
	assert refused.error.contains(join(home, "msc-toolchain")) && refused.error.contains("MSC_NATIVE_TOOLCHAIN");
	assert refused.error.contains("no prepared toolchain bundle is published for host 'riscv64-linux'");
	assert requestedBundle(root, "/explicit/bundle", false, home, "riscv64-linux").ok;
	assert removeAll(root).ok && removeAll(home).ok;
}

test "an implicit bundle is selected only with the identity this msc pins, and the pinned one is installed beside it" {
	if (platform == "windows") return;
	for (const inHome of [false, true]) {
		const tree = installRoot();
		const home = installRoot();
		assert tree != "" && home != "";
		const bundle = scopeBundle(true);
		assert bundle != "";
		const identity = (try readFile(join(bundle, "IDENTITY")) catch "").trim();
		const archive = tarOf(tree, bundle, "bundle");
		assert archive != "";
		const implicit = join(inHome ? home : tree, "msc-toolchain");
		const installedAt = installedBundleDir(home, identity);
		const pinned = pinIdentity(identity, archive, bundleSourceOf(archive, identity).sha256);
		assert identityDir(implicit, identity);
		const same = requestedBundle(tree, "", false, home);
		assert same.ok && same.value == implicit && !exists(installedAt);
		assert identityDir(implicit, OTHER_IDENTITY);
		const moved = requestedBundle(tree, "", false, home);
		unpin(pinned);
		assert moved.ok && moved.value == installedAt;
		assert validateNativeToolchain(installedAt, "", "").ok;
		assert untouched(implicit, OTHER_IDENTITY);
		assert removeAll(tree).ok && removeAll(home).ok && removeAll(bundle).ok;
	}
}

test "a bundle installed under its identity in the home is found without an install" {
	const tree = installRoot();
	const home = installRoot();
	assert tree != "" && home != "";
	const installedAt = installedBundleDir(home, OTHER_IDENTITY);
	assert identityDir(installedAt, OTHER_IDENTITY);
	const pinned = pinIdentity(OTHER_IDENTITY);
	const found = requestedBundle(tree, "", false, home);
	unpin(pinned);
	assert found.ok && found.value == installedAt;
	assert untouched(installedAt, OTHER_IDENTITY) && leftovers(join(home, "toolchains")) == 0;
	assert removeAll(tree).ok && removeAll(home).ok;
}

test "a mismatched bundle with the pinned one not installable stops naming the path and both identities" {
	const tree = installRoot();
	const home = installRoot();
	assert tree != "" && home != "";
	const pinnedIdentity = SEAL_LINES[0].slice(0, 64);
	assert identityDir(join(tree, "msc-toolchain"), OTHER_IDENTITY);
	const pinned = pinIdentity(pinnedIdentity);
	const refused = requestedBundle(tree, "", false, home);
	unpin(pinned);
	assert !refused.ok;
	assert refused.error.contains(join(tree, "msc-toolchain")) && refused.error.contains(OTHER_IDENTITY) && refused.error.contains(pinnedIdentity);
	assert untouched(join(tree, "msc-toolchain"), OTHER_IDENTITY) && !exists(installedBundleDir(home, pinnedIdentity));
	assert removeAll(tree).ok && removeAll(home).ok;
}

test "an explicit bundle path is used whatever its identity" {
	const tree = installRoot();
	assert tree != "";
	const explicit = join(tree, "mine");
	assert identityDir(explicit, OTHER_IDENTITY);
	const pinned = pinIdentity(SEAL_LINES[0].slice(0, 64));
	const chosen = requestedBundle(tree, explicit, false, tree);
	unpin(pinned);
	assert chosen.ok && chosen.value == explicit;
	assert removeAll(tree).ok;
}

test "a published row names its archive by host and identity, with a full digest" {
	assert PUBLISHED_BUNDLES.length > 0;
	for (const row of PUBLISHED_BUNDLES) {
		assert isSha256(row.sha256) && isSha256(row.identity);
		assert row.url.startsWith("https://") && row.url.contains(`/msc-toolchain-${row.host}-`) && row.url.endsWith(`-${row.identity.slice(0, 12)}.tar.xz`);
		assert bundleSourceFor(row.host).ok && localArchivePath(row.url) == "";
	}
}

test "an explicitly requested archive is installed once under its identity beside the compiler when there is no home" {
	if (platform == "windows" || env.get("MSC_TOOLCHAIN_ARCHIVE") != "") return;
	const root = installRoot();
	assert root != "";
	const bundle = scopeBundle(true);
	assert bundle != "";
	const identity = (try readFile(join(bundle, "IDENTITY")) catch "").trim();
	const archive = tarOf(root, bundle, "bundle");
	assert archive != "";
	const pinned = pinIdentity(identity, archive, bundleSourceOf(archive, identity).sha256);
	const installed = requestedBundle(root, "", false);
	assert installed.ok && installed.value == installedBundleDir(root, identity);
	assert validateNativeToolchain(installed.value, "", "").ok;
	const again = requestedBundle(root, "", false);
	unpin(pinned);
	assert again.ok && again.value == installed.value;
	assert removeAll(root).ok && removeAll(bundle).ok;
}

test "--cc=zig selects a PATH zig, and a second resolution leaves it" {
	if (!cmdExists("zig")) return;
	const opts = linuxOptions();
	opts.ccBinary = "zig";
	resolveCCIn(opts, "", "/nowhere", "");
	assert opts.ccBinary == "zig cc" && opts.ccCompiler == 0;
	resolveCCIn(opts, "", "/nowhere", "");
	assert opts.ccBinary == "zig cc" && opts.ccCompiler == 0;
}
