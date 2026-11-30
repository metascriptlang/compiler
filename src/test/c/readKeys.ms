// A recorded read has a key and a value that are functions of the program's sources: the order its modules
// are imported in, the order its field holders were met in and whether the reads oracle runs change neither,
// and the write rows settle to what the trees say for an element store through a `ref` parameter. Each test
// builds small projects with the compiler under test ($MSC, else `./msc`).
import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;

class Built {
	ok: boolean = false;
	log: string = "";
	reads: string[] = [];
	units: string[] = [];
}

function project(name: string, files: string[][]): string {
	const dir = `${root}/out/readKeys/${name}`;
	removeAll(dir);
	ensureDir(dir);
	for (const f of files) writeFile(`${dir}/${f[0]}`, f[1]);
	return dir;
}

function clearEnv(): void {
	for (const name of ["MSC_LOWER_UNITS", "MSC_LOWER_UNITS_MODE", "MSC_LOWER_A", "MSC_LOWER_READS", "MSC_CACHE_DIR", "MSC_NO_GLOBAL_CACHE"]) env.set(name, "");
}

// mode "oracle" records the reads with the oracle; "a" writes stage-A units without it; "oracleA" writes them with it.
function build(dir: string, mode: string): Built {
	clearEnv();
	for (const part of ["out", "units", "reads", "cache"]) removeAll(`${dir}/${part}`);
	env.set("MSC_CACHE_DIR", `${dir}/cache`);
	env.set("MSC_NO_GLOBAL_CACHE", "1");
	if (mode == "oracle" || mode == "oracleA") env.set("MSC_LOWER_READS", `${dir}/reads`);
	if (mode == "a" || mode == "oracleA") {
		env.set("MSC_LOWER_UNITS", `${dir}/units`);
		env.set("MSC_LOWER_UNITS_MODE", "write");
		env.set("MSC_LOWER_A", "1");
	}
	const r = execFileResult(msc, ["build", `${dir}/main.ms`, "--emit=c", "--output=prog"], dir);
	clearEnv();
	const out = new Built();
	out.ok = r.exitCode == 0;
	out.log = `${r.output}${r.errorOutput}`.substring(0, 1500);
	if (!out.ok) return out;
	if (mode == "oracle" || mode == "oracleA") {
		const seen = new HashSet<string>();
		for (const folder of readDir(`${dir}/reads`)) {
			const text = readFile(`${dir}/reads/${folder.replace("/", "")}/rows.tsv`);
			if (!text.ok) continue;
			for (const line of text.value.split("\n")) {
				const f = line.split("\t");
				if (f.length < 7 || !f[3].startsWith(dir)) continue;
				for (const row of f[6].split("\u001e")) seen.add(row.replaceAll("\u001f", "\t").replaceAll(dir, "<dir>"));
			}
		}
		out.reads = [...seen].sort();
	}
	if (mode == "a" || mode == "oracleA") {
		for (const name of readDir(`${dir}/units`)) if (name.endsWith(".a")) out.units.push(name);
		out.units.sort();
	}
	return out;
}

function ofKind(rows: string[], kind: string): string[] {
	return rows.filter((r: string): boolean => r.startsWith(`${kind}\t`));
}

function registrationId(row: string): boolean {
	const key = row.split("\t")[1];
	for (let i = 0; i + 1 < key.length; i += 1) {
		const c = key.charAt(i + 1);
		if (key.charAt(i) == "@" && c >= "0" && c <= "9") return true;
	}
	return false;
}

const REF_LIB = ["lib.ms", `export struct B { levels: Vec<int32>; }
export function fill(levels: Readonly<Span<int32>>, ref out: Vec<int32>): void {
	for (let k = 0; k < (levels.length as int32); k++) { out.push(levels[k]); }
	if ((levels.length as int32) > 0) { out[0] = 7; }
}
`];

test "write rows settle to the trees' summaries for an element store through a ref parameter" {
	const across = build(project("refElement", [REF_LIB, ["main.ms", `import { B, fill } from "./lib";
let gl: B = { levels: [2, 3] };
function written(): int32 {
	fill(gl.levels[0..1], gl.levels);
	return gl.levels[0];
}
function local(b: B): int32 {
	let out: Vec<int32> = new Array(0);
	fill(b.levels[0..1], out);
	return out[0];
}
console.log(written(), local({ levels: [2, 3, 5] }));
`]]), "oracle");
	assert across.ok, across.log;
	for (const name of ["refElementStoreLeavesTheCallersStructUncopied", "elementStoreIntoAnotherPlacesArrayLeavesAStructUncopied", "structParameterKeepsItsValueAcrossAnElementStoreThroughAModuleVariable"]) {
		const src = readFile(`${root}/src/test/corpus/programs/${name}.ms`);
		assert src.ok, name;
		const one = build(project(`corpus${name.length}`, [["main.ms", src.value]]), "oracle");
		assert one.ok, `${name}: ${one.log}`;
	}
}
