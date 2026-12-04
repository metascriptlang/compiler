// The prelude pack is keyed by what its content is read from: the msc binary and the std tree.
// It runs a real `msc check` against a private install whose runtime/ and std/ it edits.
// Run: msc run --target=raiser src/test/preludePackKey.ms <msc>
import { argv, cwd, env, execFileCapture, exit } from "std/process";
import { appendFile, chmod, copyFile, ensureDir, exists, isDir, readDir, readFile, removeAll, writeFile } from "std/fs";

interface CaseResult {
	name: string;
	expected: string;
	actual: string;
}

const params = argv.slice(1).filter((a: string): boolean => !a.startsWith("--"));
const named = params.length > 0 ? params[0] : "msc";
const given = named.startsWith("/") || (named.length > 1 && named.charAt(1) == ":") ? named : `${cwd()}/${named}`;
const compiler = !exists(given) && exists(`${given}.exe`) ? `${given}.exe` : given;
const installedName = compiler.endsWith(".exe") ? "msc.exe" : "msc";
const repo = cwd();

function makeRoot(): string {
	let n = performance.now() as int64;
	while (exists(`/tmp/msc-prelude-key-${n}`)) n = n + 1;
	const dir = `/tmp/msc-prelude-key-${n}`;
	ensureDir(dir);
	return dir;
}

const root = makeRoot();
const install = `${root}/install`;
const home = `${root}/home`;
const project = `${root}/project`;
const results: CaseResult[] = [];

function need(ok: boolean, what: string): void {
	if (ok) return;
	console.log(`prelude-key: setup step failed: ${what} (root ${root})`);
	exit(1);
}

function copy(from: string, to: string): void {
	if (!isDir(from)) {
		const copied = copyFile(from, to);
		need(copied.ok, `copy ${from}: ${copied.ok ? "" : copied.error.message}`);
		return;
	}
	ensureDir(to);
	for (const name of readDir(from)) copy(`${from}/${name}`, `${to}/${name}`);
}

ensureDir(install);
ensureDir(home);
ensureDir(project);
copy(compiler, `${install}/${installedName}`);
need(chmod(`${install}/${installedName}`, 493).ok, "make the installed msc executable");
copy(`${repo}/std`, `${install}/std`);
copy(`${repo}/runtime`, `${install}/runtime`);
need(writeFile(`${project}/main.ms`, "console.log(JSON.stringify([1]));\n").ok, "write main.ms");

function check(): void {
	const saved = env.get("HOME");
	env.set("HOME", home);
	const r = execFileCapture(`${install}/${installedName}`, ["check", "main.ms", "--colors=off"], project);
	env.set("HOME", saved);
	need(r.ok, `check: ${r.ok ? "" : r.error.output + r.error.errorOutput}`);
}

// Each pack file with the stamp line it was written under.
function packs(): string {
	const base = `${home}/.metascript/cache/prelude`;
	const rows: string[] = [];
	for (const format of readDir(base)) {
		if (format.startsWith(".")) continue;
		for (const name of readDir(`${base}/${format}`)) {
			if (!name.endsWith(".pk")) continue;
			const text = readFile(`${base}/${format}/${name}`);
			rows.push(`${format}/${name} ${text.ok ? text.value.split("\n")[1] : "unreadable"}`);
		}
	}
	rows.sort();
	return rows.join(" | ");
}

function sameOrChanged(before: string, after: string): string {
	return before == after ? "same" : "changed";
}

check();
const cold = packs();
results.push({ name: "a cold check writes a prelude pack", expected: "written", actual: cold != "" ? "written" : "none" });

const comptimeStore = `${root}/comptimeStore`;
const comptimeProject = `${root}/comptimeProject`;
ensureDir(comptimeStore);
ensureDir(comptimeProject);
need(writeFile(`${comptimeProject}/main.ms`, "import { Map } from \"std/core/struct\";\nfunction storedThree(k: string): int32 { const m = new Map<string, int32>(); m.set(k, 3); return m.get(k) ?? -1; }\nconst V: int32 = @comptime { return storedThree(\"a\") + 30; };\nconsole.log(V);\n").ok, "write comptime main.ms");

function checkComptime(): string {
	const r = execFileCapture(`${install}/${installedName}`, ["check", "main.ms", "--colors=off", `--global-cache-dir=${comptimeStore}`], comptimeProject);
	if (r.ok) return "checked";
	const lines = (r.error.output + r.error.errorOutput).split("\n").filter((l: string): boolean => l.startsWith("error"));
	return lines.length > 0 ? lines[0] : `exit ${r.error.exitCode}`;
}

results.push({ name: "a comptime helper using Map checks with a cold prelude pack", expected: "checked", actual: checkComptime() });
results.push({ name: "the same check with the pack it wrote checks alike", expected: "checked", actual: checkComptime() });

need(appendFile(`${install}/runtime/core/string.h`, "\n/* prelude-key probe */\n").ok, "append probe");
check();
const afterRuntime = packs();
results.push({ name: "a runtime header edit keeps the pack key and stamp", expected: "same", actual: sameOrChanged(cold, afterRuntime) });

need(appendFile(`${install}/std/core/system/index.ms`, "\n// prelude-key probe\n").ok, "append probe");
check();
results.push({ name: "an edit of a std module the prelude reads changes the pack", expected: "changed", actual: sameOrChanged(afterRuntime, packs()) });

let failures = 0;
console.log(`root ${root}`);
for (const r of results) {
	const pass = r.expected == r.actual;
	if (!pass) failures = failures + 1;
	console.log(`${pass ? "pass" : "FAIL"}  ${r.name}  expected=${r.expected} actual=${r.actual}`);
}
if (failures == 0) removeAll(root);
exit(failures == 0 ? 0 : 1);
