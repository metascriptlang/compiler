// A module's lowering mints every hook it uses, so it reads no hook another module made and none's absence;
// the merge picks one owner per hook afterwards. The lowering read sink (MSC_LOWER_READS) lists every foreign
// hook a module's lowering looked up: a hook of its own is no read, one held by the shared table is "#name#state".
import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;

const LIB = `export class Node { next: Node | null = null; name: string = ""; }
export struct Pair { a: string; b: string[]; }
export function make(n: string): Node { const x = new Node(); x.name = n; return x; }
`;

const MID = `import { Node, Pair, make } from "./lib";
export function nodes(): Node[] { return [make("a"), make("b")]; }
export function table(): HashMap<string, Pair> { const m = new HashMap<string, Pair>(); m.set("k", { a: "x", b: ["y"] }); return m; }
export function pairs(): [string, Pair][] { return [["p", { a: "q", b: [] }]]; }
`;

const MAIN = `import { nodes, table, pairs } from "./mid";
import { Node, make } from "./lib";
const own: Node[] = [make("c")];
console.log(nodes().length, table().size, pairs().length, own.length);
`;

function hookReads(): string[] {
	const dir = `${root}/out/emitEverywhere`;
	removeAll(dir);
	ensureDir(dir);
	writeFile(`${dir}/lib.ms`, LIB);
	writeFile(`${dir}/mid.ms`, MID);
	writeFile(`${dir}/main.ms`, MAIN);
	env.set("MSC_LOWER_READS", `${dir}/reads`);
	env.set("MSC_LOWER_UNITS", `${dir}/units`);
	env.set("MSC_LOWER_UNITS_MODE", "rw");
	const built = execFileResult(msc, ["build", `${dir}/main.ms`, "--emit=c", "--output=prog"], dir);
	env.set("MSC_LOWER_READS", "");
	env.set("MSC_LOWER_UNITS", "");
	env.set("MSC_LOWER_UNITS_MODE", "");
	if (built.exitCode != 0) throw new Error(`${built.output}${built.errorOutput}`);
	const reads: string[] = [];
	for (const folder of readDir(`${dir}/reads`)) {
		const text = readFile(`${dir}/reads/${folder.replace("/", "")}/rows.tsv`);
		if (!text.ok) continue;
		for (const line of text.value.split("\n")) {
			const f = line.split("\t");
			if (f.length < 7) continue;
			for (const row of f[6].split("\u001e")) {
				const cells = row.replaceAll("\u001f", "\t").split("\t");
				if (cells[0] == "hookOp") reads.push(`${f[3]} ${cells[1]} ${cells[2]}`);
			}
		}
	}
	return reads;
}

test "no module's lowering reads another module's hook or a hook's absence" {
	const reads = hookReads();
	const absent = reads.filter((r: string): boolean => r.endsWith(" none"));
	const foreign = reads.filter((r: string): boolean => !r.endsWith(" none") && !r.split(" ")[2].startsWith("#"));
	assert absent.length == 0, `${absent.length} reads of an absent hook, first: ${absent.slice(0, 3).join(" | ")}`;
	assert foreign.length == 0, `${foreign.length} reads of another module's hook, first: ${foreign.slice(0, 3).join(" | ")}`;
}
