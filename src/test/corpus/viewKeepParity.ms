// Standalone driver, not an inline test: it builds every corpus program that passes a view, once for C and once
// for JS, and compares how many view arguments each backend keeps a copy of its source for (NIM-REF AN-36).
// Siblings: src/test/drcStat/run.ms (same child-build shape). Run from the repo root: msc run src/test/corpus/viewKeepParity.ms
// (MSC=<path> names the subject; default ./msc). C counts the view temps its analyzer made, JS the snapshots
// its pass wrapped. DIFFERENCES lists each program where they still differ, the group and the step that closes it;
// a program in neither the list nor the match fails, and a listed program that now matches fails too.
import { execFileResult, ExecFileResult, exit, env, cwd } from "std/process";
import { readFile, readDir, exists, isDir, remove, ensureDir } from "std/fs";

const ROOT = cwd();
const PROGRAMS = `${ROOT}/src/test/corpus/programs/`;
const MSC = env.get("MSC") != "" ? env.get("MSC") : exists("./msc") ? `${ROOT}/msc` : "msc";
const OUT = `${ROOT}/out/viewKeepParity`;
const C_DIR = `${ROOT}/out/debug/`;

// program -> "group: the step that closes it"
const DIFFERENCES = new Map<string, string>();
DIFFERENCES.set("refElementStoreLeavesTheCallersStructUncopied", "store-only ref local: JS keeps a view whose source the callee only stores into, e-jssnapshot step 3");
DIFFERENCES.set("refArgumentElementWritesLeaveAViewOfItsTypeUncopied", "whole-array views beside a ref callee, e-jssnapshot step 5");
DIFFERENCES.set("wholeViewOfArrayTheCalleeGrows", "whole array passed as the view, e-jssnapshot step 5");
DIFFERENCES.set("viewArgumentKeepsItsSource", "whole array passed as the view, e-jssnapshot step 5");
DIFFERENCES.set("spanOfRefParamKeepsTheCalleesWrites", "forwarded Span parameter, C expands it before its analyzer, e-jssnapshot step 5");
DIFFERENCES.set("spanParameterWriteReachesTheCaller", "forwarded Span parameter, C expands it before its analyzer, e-jssnapshot step 5");
DIFFERENCES.set("spanParamAbi", "forwarded Span parameter, C expands it before its analyzer, e-jssnapshot step 5");

function ok(r: ExecFileResult): boolean {
	return r.started && r.pipeOk && r.exitCode == 0 && r.signal == 0;
}

function passesAView(text: string): boolean {
	return text.contains("Span<") || text.contains(".span(") || text.contains("Readonly<Span");
}

function countOf(text: string, needle: string): int64 {
	return text.split(needle).length - 1;
}

const HEX = "0123456789ABCDEF";

// The emitted C file of a module is named after its path: a-z and 0-9 stay, "/" is Z, "." is O, any other byte is U and two hex digits.
function mangled(path: string): string {
	let out = "";
	for (let i = 0; i < path.length; i += 1) {
		const ch = path.charCodeAt(i);
		if ((ch >= 97 && ch <= 122) || (ch >= 48 && ch <= 57)) out += path.slice(i, i + 1);
		else if (ch == 47) out += "Z";
		else if (ch == 46) out += "O";
		else out += "U" + HEX.slice(ch >> 4, (ch >> 4) + 1) + HEX.slice(ch & 15, (ch & 15) + 1);
	}
	return out;
}

function programFiles(entry: string): string[] {
	const suffix = mangled(entry.slice(ROOT.length + 1)) + ".c";
	return readDir(C_DIR).filter((f: string): boolean => f.endsWith(suffix));
}

function keepsOnC(name: string, entry: string): int64 {
	for (const f of programFiles(entry)) remove(C_DIR + f);
	const r = execFileResult(MSC, ["build", entry, "--emit=c"], ROOT);
	if (!ok(r)) {
		console.log(`FAIL emit c ${name}\n${r.output}${r.errorOutput}`);
		return -1;
	}
	let n: int64 = 0;
	for (const f of programFiles(entry)) {
		const text = (try readFile(C_DIR + f) catch "");
		for (const line of text.split("\n")) {
			if (line.startsWith("msSpan") && line.contains(" dollarview_") && !line.contains("=") && !line.contains("(")) n++;
		}
	}
	return n;
}

function keepsOnJs(name: string, entry: string): int64 {
	const out = `${OUT}/${name}.js`;
	const r = execFileResult(MSC, ["build", entry, "--target=js", `--output=${out}`], ROOT);
	if (!ok(r)) {
		console.log(`FAIL build js ${name}\n${r.output}${r.errorOutput}`);
		return -1;
	}
	const text = (try readFile(out) catch "");
	return countOf(text, "msSpanSnapshot__") - countOf(text, "function msSpanSnapshot__");
}

ensureDir(OUT);
let fails = 0;
let same = 0;
let differ = 0;
let skipped = 0;
for (const e of readDir(PROGRAMS)) {
	const full = PROGRAMS + e;
	let name = e;
	let entry = full;
	if (isDir(full)) {
		name = e.endsWith("/") ? e.slice(0, e.length - 1) : e;
		entry = full + "/main.ms";
		if (!exists(entry)) continue;
	} else if (e.endsWith(".ms")) {
		name = e.slice(0, e.length - 3);
	} else {
		continue;
	}
	const source = try readFile(entry) catch "";
	if (!passesAView(source)) continue;
	if (source.contains("// @skip-js") || source.contains("// @xfail(c)")) {
		skipped++;
		continue;
	}
	const c = keepsOnC(name, entry);
	const js = keepsOnJs(name, entry);
	if (c < 0 || js < 0) {
		fails++;
		continue;
	}
	const listed = DIFFERENCES.get(name);
	if (c == js) {
		same++;
		if (listed != null) {
			console.log(`FAIL ${name} now keeps ${c} on both, drop it from DIFFERENCES (${listed})`);
			fails++;
		}
	} else {
		differ++;
		if (listed == null) {
			console.log(`FAIL ${name} keeps ${c} on c and ${js} on js`);
			fails++;
		} else {
			console.log(`known ${name} c ${c} js ${js}: ${listed}`);
		}
	}
}
console.log(`view keeps: ${same} same, ${differ} differ, ${skipped} without both lanes, ${fails} fail`);
if (fails > 0) exit(1);
