// Sync a locally built msc and its support trees to ~/.metascript/ so downstream
// projects pick them up via $PATH.
//
// Each sync is one directory, versions/<commit>/ with bin/msc, std, runtime, src and vendor, staged and renamed into
// place whole; bin/msc is a link to the current one. A build keeps the version it started with, so a sync never waits
// for one. A sync removes the versions no msc runs from, except the new one and the one it replaces.
// std, runtime and the entries of src and vendor stay reachable directly under the install, as links into the current
// version: a program that embeds msc opens its std there, and so do bare-metal builds.
//
// Run from a clean worktree of main, with the msc you just built:
//   ./msc run --target=raiser tools/syncLocalBinary.ms [check] [no-binary | web]
// check prints what would change; no-binary syncs the support trees only;
// web builds only the browser compiler (msc.js, msc.wasm, msc.data with std) into web/.
// A session whose work runs on the installed msc holds the destination meanwhile:
//   msc run --target=raiser tools/syncLocalBinary.ms hold <owner> <minutes> [pid]
//   msc run --target=raiser tools/syncLocalBinary.ms release <owner>
// A hold refuses every sync until released, expired, or its pid (bash's $$) has exited.
// Env: MSC_INSTALL_DIR overrides the destination; MSC_SYNC_BREAK_HOLD=<owner> breaks a hold.
import { argv, cwd, env, execFileResult, exit, platform } from "std/process";
import { chmod, copyFile, ensureDir, exists, isDir, modifiedTime, readDir, readFile, realpath, removeAll, rename, symlink, writeFile } from "std/fs";

const windows = platform == "windows";

function slashes(p: string): string {
	return p.replaceAll("\\", "/");
}

function die(msg: string): never {
	console.log(`error: ${msg}`);
	exit(1);
}

function scriptRoot(): string {
	for (const a of argv) {
		const s = slashes(a);
		if (s.endsWith("tools/syncLocalBinary.ms")) {
			const abs = s.startsWith("/") || s.indexOf(":") >= 0 ? s : `${slashes(cwd())}/${s}`;
			const tools = abs.slice(0, abs.length - "/syncLocalBinary.ms".length);
			return tools.slice(0, tools.length - "/tools".length);
		}
	}
	return slashes(cwd());
}

let check = false;
let syncBinary = true;
let web = false;
for (const a of argv) {
	if (a == "check") check = true;
	if (a == "no-binary") syncBinary = false;
	if (a == "web") web = true;
}

const SRC = scriptRoot();
const home = env.get("HOME") != "" ? env.get("HOME") : env.get("USERPROFILE");
const DEST = slashes(env.get("MSC_INSTALL_DIR") != "" ? env.get("MSC_INSTALL_DIR") : `${home}/.metascript`);
const EXE = windows ? ".exe" : "";
const VERSIONS = `${DEST}/versions`;
const INSTALLED = `${DEST}/bin/msc${EXE}`;

const VENDOR_LIBS = ["miniz"];

const HOLD = `${DEST}/HOLD`;
const BREAK_HOLD = env.get("MSC_SYNC_BREAK_HOLD");

interface Hold {
	owner: string;
	pid: string;
	until: number;
}

function argAfter(word: string, n: number): string {
	const i = argv.indexOf(word);
	const k = i + n;
	return i >= 0 && k < argv.length ? argv[k] : "";
}

function nowFromFileMtime(): number {
	const probe = `${DEST}/.clock`;
	ensureDir(DEST);
	if (!writeFile(probe, "").ok) die(`cannot write ${probe}`);
	const now = modifiedTime(probe);
	removeAll(probe);
	return now;
}

function isPid(p: string): boolean {
	return p == "" || `${Math.floor(p.parseFloat())}` == p;
}

function readHold(): Hold | null {
	if (!exists(HOLD)) return null;
	const text = readFile(HOLD);
	if (!text.ok) die(`cannot read ${HOLD}`);
	let owner = "";
	let pid = "";
	let until: number = 0;
	for (const line of text.value.split("\n")) {
		const sp = line.indexOf(" ");
		if (sp < 0) continue;
		const key = line.slice(0, sp);
		const value = line.slice(sp + 1).trim();
		if (key == "owner") owner = value;
		if (key == "pid") pid = value;
		if (key == "until") until = value.parseFloat();
	}
	if (owner == "" || until == 0 || !isPid(pid)) {
		die(`${HOLD} is malformed (needs owner and until lines, pid a number):\n${text.value}`);
	}
	return { owner, pid, until };
}

function pidAlive(pid: string): boolean {
	if (pid == "") return true;
	const r = execFileResult("bash", ["-c", `kill -0 ${pid}`]);
	return !r.started || r.exitCode == 0;
}

function staleReason(h: Hold, now: number): string {
	if (now >= h.until) return `expired ${Math.floor((now - h.until) / 60)} min ago`;
	if (!pidAlive(h.pid)) return `pid ${h.pid} is gone`;
	return "";
}

function describe(h: Hold, now: number): string {
	const pid = h.pid == "" ? "" : `, pid ${h.pid}`;
	return `held by ${h.owner}${pid}, ${Math.ceil((h.until - now) / 60)} min left`;
}

if (argv.includes("hold")) {
	const owner = argAfter("hold", 1);
	const minutes = argAfter("hold", 2).parseFloat();
	const pid = argAfter("hold", 3);
	if (owner == "" || !(minutes > 0) || !isPid(pid)) die("usage: syncLocalBinary.ms hold <owner> <minutes> [pid]");
	const now = nowFromFileMtime();
	const held = readHold();
	if (held != null && held.owner != owner && staleReason(held, now) == "" && BREAK_HOLD != held.owner) {
		die(`${DEST} is ${describe(held, now)}; ask ${held.owner} to release it`);
	}
	if (!writeFile(HOLD, `owner ${owner}\npid ${pid}\nuntil ${now + minutes * 60}\n`).ok) die(`cannot write ${HOLD}`);
	console.log(`${DEST} ${describe(readHold()!, now)}; release: syncLocalBinary.ms release ${owner}`);
	exit(0);
}

if (argv.includes("release")) {
	const owner = argAfter("release", 1);
	if (owner == "") die("usage: syncLocalBinary.ms release <owner>");
	const held = readHold();
	if (held == null) {
		console.log(`${DEST} holds no HOLD`);
		exit(0);
	}
	if (held.owner != owner && BREAK_HOLD != held.owner) die(`${HOLD} belongs to ${held.owner}, not ${owner}`);
	if (!removeAll(HOLD).ok) die(`cannot remove ${HOLD}`);
	console.log(`released ${DEST} (was held by ${held.owner})`);
	exit(0);
}

const held = readHold();
if (held != null) {
	const now = nowFromFileMtime();
	const stale = staleReason(held, now);
	if (stale != "") {
		console.log(`warning: ignoring the stale ${HOLD} of ${held.owner}: ${stale}`);
		if (!check) removeAll(HOLD);
	} else if (BREAK_HOLD == held.owner) {
		console.log(`warning: breaking the hold of ${held.owner} (MSC_SYNC_BREAK_HOLD); ${describe(held, now)}`);
		if (!check) removeAll(HOLD);
	} else if (check) {
		console.log(`note: ${DEST} is ${describe(held, now)}; a sync now would refuse`);
	} else {
		die(`${DEST} is ${describe(held, now)}.\nwait for its release, or ask ${held.owner}; only the person may set MSC_SYNC_BREAK_HOLD=${held.owner} to break it`);
	}
}

const RUNNING_MSC = `for p in $(pgrep -x msc); do
  if [ -r /proc/$p/exe ]; then readlink /proc/$p/exe; else lsof -a -p $p -d txt -Fn 2>/dev/null | sed -n 's/^n//p' | head -1; fi
done; true`;

function runningMsc(): string[] {
	const r = windows
		? execFileResult("powershell", ["-NoProfile", "-Command", "(Get-Process msc -ErrorAction SilentlyContinue).Path; exit 0"])
		: execFileResult("bash", ["-c", RUNNING_MSC]);
	if (!r.started || r.exitCode != 0) die(`cannot list the running msc processes: ${r.errorOutput}`);
	return r.output.split("\n").map((line: string): string => slashes(line.trim())).filter((line: string): boolean => line != "");
}

function gitIn(dir: string, args: string[]): string {
	const r = execFileResult("git", args, dir);
	if (!r.started || r.exitCode != 0) die(`git ${args.join(" ")} failed in ${dir}: ${r.errorOutput}`);
	return r.output.trim();
}

function git(args: string[]): string {
	return gitIn(SRC, args);
}

// Deployed trees must match a commit: BUILD records which one.
const dirty = git(["status", "--porcelain", "--", "src", "std", "runtime"]);
if (dirty != "") {
	die(`${SRC} holds uncommitted work under: src std runtime\n${dirty}\nsync from a clean worktree of main: tools/wt.sh new <name>`);
}

let vendorDirt = "";
for (const lib of VENDOR_LIBS) {
	if (git(["status", "--porcelain", "--", `vendor/${lib}`]) == "") continue;
	vendorDirt = `${vendorDirt}vendor/${lib}:\n${gitIn(`${SRC}/vendor/${lib}`, ["status", "--porcelain"])}\n`;
}
if (vendorDirt != "") {
	die(`${SRC} holds vendor files their pinned submodule commits do not track:\n${vendorDirt}deploy only the pinned commits: remove these files, or pin a commit that tracks them. A header the build needs lives under runtime/ (miniz_export.h: runtime/compress/).`);
}

function builder(): string {
	const built = exists(`${SRC}/msc${EXE}`) ? `${SRC}/msc${EXE}` : `${SRC}/msc`;
	if (!exists(built)) die(`${SRC}/msc not found. Build it first:\n  msc build src/index.ms --danger --output=msc`);
	const srcCommitTime = git(["log", "-1", "--format=%ct", "--", "src"]).parseFloat();
	if (modifiedTime(built) < srcCommitTime) die(`${built} is older than the last commit under src/. Rebuild it first.`);
	return built;
}

const LINK_WINDOW_SECONDS = 900;

function unquote(arg: string): string {
	return arg.length >= 2 && arg.startsWith("\"") && arg.endsWith("\"") ? arg.slice(1, arg.length - 1) : arg;
}

function samePath(a: string, b: string): boolean {
	return windows ? a.toLowerCase() == b.toLowerCase() : a == b;
}

function keyedToHead(built: string): boolean {
	const keyFile = `${SRC}/msc.key`;
	if (!exists(keyFile) || modifiedTime(keyFile) < modifiedTime(built)) return false;
	const key = readFile(keyFile);
	const head = treeKeyAt("HEAD");
	return key.ok && key.value.trim() != "" && head != "" && head == key.value.trim();
}

function treeKeyAt(rev: string): string {
	const rows = gitIn(SRC, ["ls-tree", rev, "src/"]).split("\n").filter((row: string): boolean => row != "" && !row.endsWith("\tsrc/test"))
		.concat(gitIn(SRC, ["ls-tree", rev, "std", "runtime"]).split("\n").filter((row: string): boolean => row != ""));
	if (rows.length == 0) return "";
	const held = `${SRC}/out/sync-tree.rows`;
	ensureDir(`${SRC}/out`);
	if (!writeFile(held, `${rows.join("\n")}\n`).ok) return "";
	const key = gitIn(SRC, ["hash-object", held]);
	removeAll(held);
	return key;
}

function foreignBuildRoot(built: string): string {
	if (keyedToHead(built)) return "";
	const rsp = `${built}_link.rsp`;
	if (!exists(rsp)) return `${rsp} is missing, so nothing shows which std/ and runtime/ ${built} was compiled against`;
	const age = modifiedTime(built) - modifiedTime(rsp);
	if (age < 0) return `${rsp} was written ${Math.round(-age)} s after ${built}, by a later build that did not produce this binary`;
	if (age > LINK_WINDOW_SECONDS) {
		return `${rsp} was written ${Math.round(age)} s before ${built}, longer than the ${LINK_WINDOW_SECONDS} s a link takes, so it describes another build`;
	}
	const text = readFile(rsp);
	if (!text.ok) return `cannot read ${rsp}`;
	const own = slashes(realpath(SRC));
	const roots: string[] = [];
	for (const line of text.value.split("\n")) {
		const arg = slashes(unquote(line.trim()));
		if (!arg.startsWith("-iquote")) continue;
		const at = arg.indexOf("/std/");
		if (at < 0) continue;
		const root = arg.slice("-iquote".length, at);
		if (!roots.includes(root)) roots.push(root);
	}
	if (roots.length == 0) return `${rsp} names no -iquote <root>/std/ flag, so nothing shows which std/ and runtime/ ${built} was compiled against`;
	for (const root of roots) {
		if (!samePath(root, own)) return `${built} was compiled against the std/ and runtime/ of ${root}, not of ${own} that this sync publishes`;
	}
	return "";
}

function wanted(roots: string[], path: string): boolean {
	for (const root of roots) {
		if (path == root || path.startsWith(`${root}/`) || root.startsWith(`${path}/`)) return true;
	}
	return false;
}

function copyWanted(from: string, to: string, roots: string[]): void {
	if (!ensureDir(to).ok) die(`cannot create ${to}`);
	for (const e of readDir(from)) {
		const name = e.endsWith("/") ? e.slice(0, e.length - 1) : e;
		if (name == ".git" || !wanted(roots, `${from}/${name}`)) continue;
		if (isDir(`${from}/${name}`)) copyWanted(`${from}/${name}`, `${to}/${name}`, roots);
		else if (!copyFile(`${from}/${name}`, `${to}/${name}`).ok) die(`cannot copy ${from}/${name} -> ${to}/${name}`);
	}
}

function embedImportClosure(): string[] {
	const work = `${SRC}/out/syncEmbed`;
	removeAll(work);
	ensureDir(work);
	const r = execFileResult(builder(), ["build", `${SRC}/src/embed/index.ms`, "--emit=c", "--gendeps", "--no-color"], work);
	const deps = readFile(`${work}/out/debug/index.deps`);
	removeAll(work);
	if (!r.started || r.exitCode != 0 || !deps.ok) die(`cannot list the modules src/embed imports:\n${r.output}${r.errorOutput}`);
	const root = slashes(realpath(SRC));
	const files: string[] = [];
	for (const line of deps.value.split("\n")) {
		const path = slashes(line.trim());
		if (path == "" || path.startsWith(`${root}/std/`)) continue;
		if (!path.startsWith(`${root}/src/`)) die(`src/embed imports ${path}, outside the src and std trees the sync installs`);
		files.push(`${SRC}/${path.slice(root.length + 1)}`);
	}
	return files;
}

if (web) {
	const out = `${DEST}/web`;
	if (check) {
		console.log(`would: build the browser compiler → ${out}/`);
		exit(0);
	}
	const next = `${out}.next`;
	removeAll(next);
	ensureDir(next);
	const link = `-sSTACK_SIZE=8MB -sMODULARIZE=1 -sEXPORT_NAME=createMsc -sINVOKE_RUN=0 -sEXPORTED_RUNTIME_METHODS=FS,callMain --preload-file ${SRC}/std@/std --exclude-file=*.md`;
	const r = execFileResult(builder(), ["build", "src/index.ms", "--os=emcc", "--release", `--passL=${link}`, `--output=${next}/msc.js`, "--no-color"], SRC);
	if (!r.started || r.exitCode != 0) die(`the browser compiler did not build:\n${r.output}${r.errorOutput}`);
	removeAll(`${next}/msc.js_link.rsp`);
	removeAll(out);
	if (!rename(next, out).ok) die(`cannot move ${next} to ${out}`);
	recordBuild("web");
	console.log(`synced browser compiler → ${out}/`);
	exit(0);
}

function commitOf(key: string): string {
	for (const line of (try readFile(`${DEST}/BUILD`) catch "").split("\n")) {
		if (line.startsWith(`${key} `)) return line.split(" ")[1];
	}
	return "";
}

const HEAD = git(["log", "-1", "--format=%h"]);
const current = exists(INSTALLED) ? slashes(realpath(INSTALLED)) : "";
if (!syncBinary && (current == "" || commitOf("binary") == "")) die(`no-binary keeps the installed msc, and ${DEST} has none with its commit in BUILD`);
const NAME = syncBinary || commitOf("binary") == HEAD ? HEAD : `${commitOf("binary")}+${HEAD}`;
const VERSION = `${VERSIONS}/${NAME}`;

function builtHere(): string {
	const built = builder();
	const foreign = foreignBuildRoot(built);
	if (foreign == "") return built;
	const fix = `rebuild it from this checkout: cd ${SRC} && ./msc build src/index.ms --danger --cc=clang --output=msc`;
	if (!check) die(`${foreign}\n${fix}`);
	console.log(`note: a sync now would refuse: ${foreign}\n${fix}`);
	return built;
}

function publishVersion(): void {
	const binary = syncBinary ? builtHere() : current;
	if (exists(VERSION)) {
		console.log(`versions/${NAME}: already installed and kept as it is; to install another build of it, remove ${VERSION} first`);
		return;
	}
	if (check) {
		console.log(`would: install ${binary} with std, runtime, src and vendor → ${VERSION}`);
		return;
	}
	const stage = `${VERSIONS}/.stage-${NAME}`;
	removeAll(stage);
	if (!ensureDir(`${stage}/bin`).ok) die(`cannot create ${stage}/bin`);
	if (!copyFile(binary, `${stage}/bin/msc${EXE}`).ok) die(`cannot copy ${binary} to ${stage}/bin`);
	if (!windows) chmod(`${stage}/bin/msc${EXE}`, 493);
	copyWanted(`${SRC}/src`, `${stage}/src`, embedImportClosure().concat([`${SRC}/src/module/cparse/include`]));
	for (const tree of ["std", "runtime"]) copyWanted(`${SRC}/${tree}`, `${stage}/${tree}`, [`${SRC}/${tree}`]);
	for (const lib of VENDOR_LIBS) {
		const dir = `${SRC}/vendor/${lib}`;
		if (!isDir(dir) || readDir(dir).length == 0) die(`${dir} is missing or empty; a version without it cannot build what includes it`);
		copyWanted(dir, `${stage}/vendor/${lib}`, [dir]);
	}
	const refused = publishOntoAbsent(stage, VERSION);
	if (refused != "") die(`cannot publish ${stage} as ${VERSION}: ${refused}`);
	console.log(`installed ${VERSION}`);
}

function switchTo(version: string): void {
	const next = `${DEST}/bin/.msc.next${EXE}`;
	ensureDir(`${DEST}/bin`);
	removeAll(next);
	const linked = symlink(`../versions/${version}/bin/msc${EXE}`, next);
	if (!linked.ok) die(`cannot link ${next}: ${linked.error.message}`);
	const moved = rename(next, INSTALLED);
	if (!moved.ok) die(`cannot point ${INSTALLED} at versions/${version}: ${moved.error.message}`);
	console.log(`${INSTALLED} → versions/${version}`);
}

function entryNames(dir: string): string[] {
	return isDir(dir) ? readDir(dir).map((e: string): string => e.endsWith("/") ? e.slice(0, e.length - 1) : e) : [];
}

function linkTrees(version: string): void {
	const parts = ["std", "runtime"];
	for (const tree of ["src", "vendor"]) {
		if (!ensureDir(`${DEST}/${tree}`).ok) die(`cannot create ${DEST}/${tree}`);
		for (const name of entryNames(`${VERSIONS}/${version}/${tree}`).concat(entryNames(`${DEST}/${tree}`))) {
			if (!parts.includes(`${tree}/${name}`)) parts.push(`${tree}/${name}`);
		}
	}
	for (const part of parts) {
		const at = `${DEST}/${part}`;
		if (!removeAll(at).ok) die(`cannot replace ${at}`);
		if (!exists(`${VERSIONS}/${version}/${part}`)) continue;
		// Windows reads a relative target from the working directory when it decides file or directory.
		const target = windows ? `${VERSIONS}/${version}/${part}` : `${part.includes("/") ? "../" : ""}versions/${version}/${part}`;
		const linked = symlink(target, at);
		if (!linked.ok) die(`cannot link ${at}: ${linked.error.message}`);
	}
}

function removeUnusedVersions(): void {
	const used = runningMsc().concat([current, `${VERSION}/`]);
	const root = slashes(realpath(VERSIONS));
	for (const e of readDir(VERSIONS)) {
		const name = e.endsWith("/") ? e.slice(0, e.length - 1) : e;
		if (used.some((path: string): boolean => path.startsWith(`${root}/${name}/`) || path.startsWith(`${VERSIONS}/${name}/`))) continue;
		if (!removeAll(`${VERSIONS}/${name}`).ok) die(`cannot remove ${VERSIONS}/${name}`);
		console.log(`removed versions/${name}: no msc runs from it`);
	}
}

function bundleIdentity(root: string): string {
	const text = readFile(`${root}/IDENTITY`);
	return text.ok ? text.value.trim() : "";
}

function probeBundle(bundle: string, scratch: string): string {
	const dir = `${scratch}/probe`;
	if (!ensureDir(dir).ok) die(`cannot create ${dir}`);
	if (!writeFile(`${dir}/probe.ms`, "console.log(42);\n").ok) die(`cannot write ${dir}/probe.ms`);
	const previous = env.get("MSC_NATIVE_TOOLCHAIN");
	env.set("MSC_NATIVE_TOOLCHAIN", `${bundle}/absent`);
	const absent = execFileResult(`${VERSION}/bin/msc${EXE}`, ["build", "--no-color", "probe.ms"], dir);
	env.set("MSC_NATIVE_TOOLCHAIN", bundle);
	const run = execFileResult(`${VERSION}/bin/msc${EXE}`, ["run", "--no-color", "probe.ms"], dir);
	if (previous != "") env.set("MSC_NATIVE_TOOLCHAIN", previous);
	else env.delete("MSC_NATIVE_TOOLCHAIN");
	removeAll(dir);
	if (!absent.started) return `cannot run ${VERSION}/bin/msc${EXE}`;
	if (absent.exitCode == 0 || !`${absent.output}${absent.errorOutput}`.includes(`native toolchain: missing bundle ${bundle}/absent`)) return `${VERSION}/bin/msc${EXE} does not select the prepared bundle it is given; sync a binary that does`;
	if (!run.started || run.exitCode != 0 || run.output.trim().split("\n").pop() != "42") return `${VERSION}/bin/msc${EXE} refused ${bundle}:\n${run.output}${run.errorOutput}`;
	return "";
}

function publishOntoAbsent(from: string, to: string): string {
	if (exists(to)) return `${to} appeared during the sync`;
	const moved = rename(from, to);
	return moved.ok ? "" : moved.error.message;
}

// A msc uses an implicit bundle only under the identity it pins, so the bundle belongs where that msc looks for it
// and only when it is that one. Ask the msc: it prints a bundle only when that bundle holds the identity it pins, so
// a home holding the source bundle under its own identity answers whether the source is the pinned one.
// Returns "" when it is, else the msc's own words (its install prompt names the identity it pins).
function pinMismatch(msc: string, from: string, identity: string): string {
	const made = execFileResult("mktemp", ["-d"]);
	if (!made.started || made.exitCode != 0) die(`cannot create a scratch directory: ${made.errorOutput}`);
	const scratch = made.output.trim();
	const home = `${scratch}/home`;
	if (!ensureDir(`${home}/.metascript/toolchains`).ok) die(`cannot create ${home}/.metascript/toolchains`);
	const linked = execFileResult("ln", ["-s", from, `${home}/.metascript/toolchains/${identity}`]);
	if (!linked.started || linked.exitCode != 0) die(`cannot link ${from}: ${linked.errorOutput}`);
	const asked = execFileResult("env", ["-u", "MSC_NATIVE_TOOLCHAIN", "-u", "MSC_TOOLCHAIN_ARCHIVE", "MSC_AUTO_INSTALL_CC=0", `HOME=${home}`, "sh", "-c", "exec \"$@\" </dev/null", "sh", msc, "cc", "-print-resource-dir"]);
	removeAll(scratch);
	if (!asked.started) die(`cannot run ${msc}`);
	if (asked.exitCode != 0) return `${asked.output}${asked.errorOutput}`.trim();
	const resource = slashes(asked.output.trim());
	const selected = resource.slice(0, resource.lastIndexOf("/lib/clang/"));
	const selectedIdentity = bundleIdentity(selected);
	return selectedIdentity == identity ? "" : `it selects ${selected}, which holds ${selectedIdentity == "" ? "no identity" : selectedIdentity.slice(0, 12)}`;
}

function syncToolchain(): void {
	const from = `${SRC}/msc-toolchain`;
	if (!isDir(from)) {
		console.log(`msc-toolchain/: none beside ${SRC}, installed bundles left as they are`);
		return;
	}
	const identity = bundleIdentity(from);
	if (identity == "") die(`${from} has no IDENTITY; assemble it with tools/managedToolchain/assembleBundle.ms`);
	const to = `${DEST}/toolchains/${identity}`;
	const msc = exists(VERSION) ? `${VERSION}/bin/msc${EXE}` : syncBinary ? builder() : current;
	if (windows) {
		if (!check) die(`publishing ${from} is not supported on Windows yet`);
		console.log(`note: publishing ${from} is not supported on Windows yet`);
		return;
	}
	if (!exists(msc)) die(`${msc} not found, so the identity it pins cannot be read`);
	const mismatch = pinMismatch(msc, from, identity);
	const refusal = `${msc} does not pin msc-toolchain ${identity.slice(0, 12)}, so it would never use ${from}; sync the msc and bundle of one release.\n${mismatch}`;
	const installed = exists(to) ? bundleIdentity(to) : "";
	if (exists(to) && installed != identity) die(`${to} holds bundle ${installed == "" ? "without IDENTITY" : installed.slice(0, 12)}, not ${identity.slice(0, 12)}; remove it by hand if it is a leftover`);
	if (check) {
		if (mismatch != "") console.log(`note: a sync now would refuse: ${refusal}`);
		else console.log(installed == identity ? `toolchains/${identity.slice(0, 12)}: installed, would verify it` : `would: publish msc-toolchain ${identity.slice(0, 12)} → ${to}`);
		return;
	}
	if (mismatch != "") die(refusal);
	const made = execFileResult("mktemp", ["-d", `${DEST}/.msc-toolchain.stage.XXXXXX`]);
	if (!made.started || made.exitCode != 0) die(`cannot create a stage under ${DEST}: ${made.errorOutput}`);
	const scratch = made.output.trim();
	if (installed == identity) {
		const refused = probeBundle(to, scratch);
		removeAll(scratch);
		if (refused != "") die(refused);
		console.log(`toolchains/${identity.slice(0, 12)}: already installed, verified by a build through it`);
		return;
	}
	const staged = `${scratch}/msc-toolchain`;
	const copied = execFileResult("cp", ["-a", from, staged]);
	if (!copied.started || copied.exitCode != 0) {
		removeAll(scratch);
		die(`cannot stage ${from} at ${staged}: ${copied.errorOutput}`);
	}
	const refused = probeBundle(staged, scratch);
	if (refused != "") {
		removeAll(scratch);
		die(refused);
	}
	if (!ensureDir(`${DEST}/toolchains`).ok) {
		removeAll(scratch);
		die(`cannot create ${DEST}/toolchains`);
	}
	const moved = publishOntoAbsent(staged, to);
	removeAll(scratch);
	if (moved != "") die(`cannot publish ${staged} as ${to}: ${moved}`);
	console.log(`synced msc-toolchain ${identity.slice(0, 12)} → ${to}`);
}

function recordBuild(key: string): void {
	const stamp = git(["log", "-1", "--format=%h %cI"]);
	const path = `${DEST}/BUILD`;
	const old = readFile(path);
	let text = "";
	if (old.ok) {
		for (const line of old.value.split("\n")) {
			if (line != "" && !line.startsWith(`${key} `)) text = text + line + "\n";
		}
	}
	writeFile(path, `${text}${key} ${stamp}\n`);
}

publishVersion();
syncToolchain();

if (check) {
	console.log(`would: point ${INSTALLED} at versions/${NAME}`);
} else {
	switchTo(NAME);
	linkTrees(NAME);
	if (syncBinary) recordBuild("binary");
	recordBuild("support");
	removeUnusedVersions();
	const version = execFileResult(INSTALLED, ["--version"]);
	console.log("");
	console.log(version.output.trim());
	const build = readFile(`${DEST}/BUILD`);
	if (build.ok) console.log(build.value.trim());
}
