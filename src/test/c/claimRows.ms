// The module that defines a C name several modules would define is a function of the set of claimants, not of the order
// the build reaches them, and a build under MSC_LOWER_READS settles every owner from each unit's claim rows alone and throws
// when that differs from the owner the prepare loop elected. Each test builds a small project with the compiler under test
// ($MSC, else `./msc`) and reads the C of each module and the unit rows the oracle writes.
import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
const dir = `${root}/out/claimRows/p`;

const LIB = `export class Box<T> { v: T; constructor(v: T) { this.v = v; } get(): T { return this.v; } }
`;

class Built {
	ok: boolean = false;
	log: string = "";
	definesInit: string[] = [];
	definesGet: string[] = [];
	rows: HashMap<string, string[]> = new HashMap<string, string[]>();
}

function unitRows(kind: string, file: string): string[] {
	for (const folder of readDir(`${dir}/reads`)) {
		const facts = readFile(`${dir}/reads/${folder.replace("/", "")}/rows.tsv.facts`);
		if (!facts.ok) continue;
		for (const line of facts.value.split("\n")) {
			const f = line.split("\t");
			if (f.length != 4 || f[0] != kind || !f[1].endsWith(file)) continue;
			const rows = readFile(`${dir}/reads/${folder.replace("/", "")}/rows.tsv.${kind}.${f[3]}.txt`);
			return rows.ok ? rows.value.split("\n") : [];
		}
	}
	return [];
}

function emittedText(module: string): string {
	for (const name of readDir(`${dir}/out/debug`)) {
		if (!name.endsWith(`${module}Oms.c`) || name.startsWith("S")) continue;
		const text = readFile(`${dir}/out/debug/${name}`);
		if (text.ok) return text.value;
	}
	for (const folder of readDir(`${dir}/reads`)) {
		const base = `${dir}/reads/${folder.replace("/", "")}/rows.tsv.emit`;
		const rows = readFile(base);
		if (!rows.ok) continue;
		for (const line of rows.value.split("\n")) {
			const f = line.split("\t");
			if (f.length < 3 || !f[0].endsWith(`/${module}.ms`)) continue;
			const text = readFile(`${base}.${f[2]}.txt`);
			if (text.ok) return text.value;
		}
	}
	return "";
}

function definedIn(module: string, stem: string): boolean {
	for (const line of emittedText(module).split("\n")) {
		if (line.contains(stem) && line.endsWith(") {")) return true;
	}
	return false;
}

// `users` use Box<int32> and `imports` is the order main imports them in. Every build runs under the oracle, which settles the owners from the claim rows and throws on a difference.
function build(users: string[], imports: string[]): Built {
	removeAll(dir);
	ensureDir(dir);
	writeFile(`${dir}/lib.ms`, LIB);
	let main = "";
	for (const user of users) {
		writeFile(`${dir}/${user}.ms`, `import { Box } from "./lib";\nexport function f${user}(): int32 { const b = new Box<int32>(1); return b.get(); }\n`);
	}
	for (const user of imports) main += `import { f${user} } from "./${user}";\n`;
	main += `console.log(${imports.map((user: string): string => `f${user}()`).join(" + ")});\n`;
	writeFile(`${dir}/main.ms`, main);
	env.set("MSC_LOWER_READS", `${dir}/reads`);
	env.set("MSC_LOWER_READS_TREES", "/claimRows/");
	env.set("MSC_LOWER_READS_CODE", "/claimRows/");
	env.set("MSC_NO_GLOBAL_CACHE", "1");
	env.set("MSC_CACHE_DIR", `${dir}/cache`);
	const built = execFileResult(msc, ["build", "--force", `${dir}/main.ms`, "--emit=c", "--output=prog"], dir);
	env.set("MSC_LOWER_READS", "");
	env.set("MSC_LOWER_READS_TREES", "");
	env.set("MSC_LOWER_READS_CODE", "");
	env.set("MSC_NO_GLOBAL_CACHE", "");
	env.set("MSC_CACHE_DIR", "");
	const result = new Built();
	result.ok = built.exitCode == 0;
	result.log = `${built.output}${built.errorOutput}`;
	if (!result.ok) return result;
	for (const user of users) {
		if (definedIn(user, "_init(")) result.definesInit.push(user);
		if (definedIn(user, "Box_get_")) result.definesGet.push(user);
		result.rows.set(user, unitRows("claims", `/${user}.ms`));
	}
	return result;
}

test "a constructor two importers both use is defined by the smaller module whichever the build reaches first" {
	const forward = build(["m1", "m2"], ["m1", "m2"]);
	const backward = build(["m1", "m2"], ["m2", "m1"]);
	assert forward.ok && backward.ok, `both builds link: ${forward.log.substring(0, 300)} ## ${backward.log.substring(0, 300)}`;
	assert forward.definesInit.join(",") == "m1", `defined by m1 when m1 is imported first: ${forward.definesInit.join(",")}`;
	assert backward.definesInit.join(",") == "m1", `defined by m1 when m2 is imported first: ${backward.definesInit.join(",")}`;
}

test "a method each importer mints for itself stays with its minter in either order" {
	const forward = build(["m1", "m2"], ["m1", "m2"]);
	const backward = build(["m1", "m2"], ["m2", "m1"]);
	assert forward.ok && backward.ok, `both builds link: ${forward.log.substring(0, 300)} ## ${backward.log.substring(0, 300)}`;
	assert forward.definesGet.join(",") == "m1" && backward.definesGet.join(",") == "m1", `the smaller home defines it: ${forward.definesGet.join(",")} ## ${backward.definesGet.join(",")}`;
}

test "a unit's claim rows are the same in both import orders and name the constructor it only uses" {
	const forward = build(["m1", "m2"], ["m1", "m2"]);
	const backward = build(["m1", "m2"], ["m2", "m1"]);
	assert forward.ok && backward.ok, `both builds settle every owner from their rows: ${forward.log.substring(0, 300)} ## ${backward.log.substring(0, 300)}`;
	const m1 = forward.rows.get("m1")!;
	assert m1.some((r: string): boolean => r.startsWith("q\t") && r.contains("_init\t") && r.split("\t")[3] == "n"), `a claim of a constructor it does not mint: ${m1.join("|")}`;
	assert m1.join("|") == backward.rows.get("m1")!.join("|"), `m1's rows do not move with the import order: ${m1.join("|")} ## ${backward.rows.get("m1")!.join("|")}`;
	assert forward.rows.get("m2")!.join("|") == backward.rows.get("m2")!.join("|"), "m2's rows do not move with the import order either";
}

test "a claimant added to the set moves the owner and leaves the others' rows, and the rows settle the move" {
	const two = build(["m1", "m2"], ["m1", "m2"]);
	const three = build(["m0", "m1", "m2"], ["m1", "m2", "m0"]);
	assert two.ok && three.ok, `both builds settle every owner from their rows: ${two.log.substring(0, 300)} ## ${three.log.substring(0, 300)}`;
	assert two.definesInit.join(",") == "m1", `two claimants: ${two.definesInit.join(",")}`;
	assert three.definesInit.join(",") == "m0", `the smallest of three claimants, imported last: ${three.definesInit.join(",")}`;
	assert two.rows.get("m1")!.length > 0 && two.rows.get("m1")!.join("|") == three.rows.get("m1")!.join("|"), "m1's rows stay when another module starts to claim";
}
