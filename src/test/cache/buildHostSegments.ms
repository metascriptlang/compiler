// A module that build.ms imports and whose fold reads the command line (option, systemIntegrationOption) is never stored
// across processes, whatever the order the modules are checked in; a plain fold module checked after it still is.
// Run: msc run --target=raiser src/test/cache/buildHostSegments.ms <msc>
import { argv, cwd, env, execFileCapture, exit } from "std/process";
import { ensureDir, readDir, readFile, modifiedTime, removeAll, writeFile } from "std/fs";

function absolute(path: string): string {
	return path.startsWith("/") || (path.length > 1 && path.charAt(1) == ":") ? path : `${cwd()}/${path}`;
}

const params = argv.slice(1).filter((a: string): boolean => !a.startsWith("--"));
const compiler = absolute(params.length > 0 ? params[0] : "msc");
const base = `${cwd()}/out/buildHostSegments`;
const global = `${base}/global`;
const project = `${base}/project`;
let failures = 0;

function put(path: string, content: string): void {
	if (!writeFile(path, content).ok) throw new Error(`internal: buildHostSegments cannot write ${path}`);
}

function check(what: string, expected: string, actual: string): void {
	console.log(`${expected == actual ? "ok  " : "FAIL"} ${what}${expected == actual ? "" : `: expected '${expected}', got '${actual}'`}`);
	if (expected != actual) failures += 1;
}

function build(step: string, flags: string[]): string {
	env.set("NO_COLOR", "1");
	env.set("MSC_SEGMENTS", "1");
	env.set("MSC_GLOBAL_CACHE_DIR", global);
	env.set("MSC_CACHE_DIR", `${base}/cache${step}`);
	const r = execFileCapture(compiler, ["build", "t", ...flags], project);
	const text = r.ok ? r.value : r.error.output + r.error.errorOutput;
	const line = text.split("\n").filter((l: string): boolean => l.startsWith("p="));
	return line.length == 1 ? line[0].trim() : `no result line: ${text.slice(0, 300)}`;
}

// A module's own segment names its path and not build.ms; the importer's segment and the unit name every module they hold.
function segmentFor(module: string): string {
	const dir = `${global}/segments`;
	let found = "";
	for (const kind of readDir(dir)) {
		for (const name of readDir(`${dir}/${kind}`)) {
			const text = readFile(`${dir}/${kind}/${name}`);
			if (!text.ok) throw new Error(`internal: buildHostSegments cannot read segment ${name}`);
			if (text.value.includes(`${project}/${module}`) && !text.value.includes(`${project}/build.ms`)) found = `${dir}/${kind}/${name}`;
		}
	}
	return found;
}

removeAll(base);
ensureDir(project);
put(`${project}/h0.ms`, 'export const first: string = @comptime { return "first".toUpperCase(); };\n');
put(`${project}/hp.ms`, 'export const plain: string = @comptime { return "plain".toUpperCase(); };\n');
put(`${project}/ho.ms`, 'import { option } from "std/build";\nexport const o: string = @comptime { return option("x", "d", "none"); };\n');
put(`${project}/hs.ms`, 'import { systemIntegrationOption } from "std/build";\nexport const s: string = @comptime { return systemIntegrationOption("zlib") ? "y" : "n"; };\n');
put(`${project}/build.ms`, [
	'import { step } from "std/build";',
	'import { first } from "./h0";',
	'import { plain } from "./hp";',
	'import { o } from "./ho";',
	'import { s } from "./hs";',
	"console.log(`p=${first}${plain} opt=${o} sys=${s}`);",
	'export const t = step({ description: "t" });',
	"",
].join("\n"));

check("seed", "p=FIRSTPLAIN opt=1 sys=n", build("1", ["-Dx=1"]));
const plainSegment = segmentFor("hp.ms");
check("the plain fold module is stored", "true", `${plainSegment != ""}`);
const plainStamp = plainSegment == "" ? 0 : modifiedTime(plainSegment);
check("the option fold module is not stored", "", segmentFor("ho.ms"));
check("the system integration fold module is not stored", "", segmentFor("hs.ms"));
check("option changed", "p=FIRSTPLAIN opt=2 sys=n", build("2", ["-Dx=2"]));
check("system integration changed", "p=FIRSTPLAIN opt=2 sys=y", build("3", ["-Dx=2", "-fsys=zlib"]));
check("the plain fold module was restored, not written again", `${plainStamp}`, `${plainSegment == "" ? 0 : modifiedTime(plainSegment)}`);
if (failures > 0) exit(1);
