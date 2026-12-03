// A build-graph step output `build/o/<digest>/` is named by the tree hash of its files. A hit that
// finds the directory changed after it was published (a flipped byte, a truncation, a missing or an
// extra file) is a counted, named miss: the step runs again and publishes over it. Each test builds
// a project through one fresh global store with the compiler under test ($MSC, else `./msc`).
import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readDir, readFile, remove, exists } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
const BASE = `${root}/out/stepSeal`;

const BUILD_MS = [
	'import { systemCommand } from "std/build";',
	'export const gen = systemCommand(["sh", "-c", "echo made; echo noted >&2"]);',
	"gen.captureStdOut();",
	"gen.captureStdErr();",
	"",
].join("\n");

function build(dir: string): string {
	env.set("MSC_GLOBAL_CACHE_DIR", `${dir}/global`);
	const r = execFileResult(msc, ["build", "--colors=off", "gen"], dir);
	if (r.exitCode != 0) throw new Error(`${r.output}${r.errorOutput}`.slice(0, 800));
	return `${r.output}${r.errorOutput}`;
}

function outputDir(dir: string): string {
	const base = `${dir}/global/build/o`;
	const found = exists(base) ? readDir(base).filter((e: string): boolean => e.endsWith("/")) : [];
	if (found.length != 1) throw new Error(`${found.length} stored outputs`);
	return `${base}/${found[0].slice(0, found[0].length - 1)}`;
}

const DAMAGE = ["flip a byte", "truncate", "delete a file", "add a file"];

test "a stored step output damaged under its digest name is a counted miss and runs again" {
	for (const kind of DAMAGE) {
		const dir = `${BASE}/${kind.replaceAll(" ", "")}`;
		removeAll(dir);
		ensureDir(dir);
		writeFile(`${dir}/build.ms`, BUILD_MS);
		build(dir);
		const stored = outputDir(dir);
		const stdout = `${stored}/stdout`;
		if (kind == "flip a byte") writeFile(stdout, "mbde\n");
		else if (kind == "truncate") writeFile(stdout, "ma");
		else if (kind == "delete a file") assert remove(`${stored}/stderr`).ok;
		else writeFile(`${stored}/extra`, "x");
		const second = build(dir);
		assert second.includes("does not match its digest"), `${kind}: no counted miss:\n${second}`.slice(0, 800);
		assert !second.includes("reused: gen"), `${kind}: the damaged output was served`;
		const again = outputDir(dir);
		assert (try readFile(`${again}/stdout`) catch "").includes("made") && (try readFile(`${again}/stderr`) catch "").includes("noted") && !exists(`${again}/extra`), `${kind}: the output was not published again`;
		const third = build(dir);
		assert third.includes("reused: gen") && !third.includes("does not match"), `${kind}: the store was not repaired:\n${third}`.slice(0, 800);
	}
}
