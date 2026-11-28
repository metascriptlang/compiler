// The C emission of a module records every fact of another module, or of the whole program, its text
// depends on, so that a module whose tree is equal and whose emission reads are equal has one C text.
// Each test builds small projects with the compiler under test ($MSC, else `./msc`) and MSC_LOWER_READS
// set, and compares the emission row the build wrote for one module (`rows.tsv.emit`: path, analysed
// tree digest, C text digest, reads).
import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;

class EmitRow {
	tree: string = "";
	code: string = "";
	reads: string[] = [];
	found: boolean = false;
	built: boolean = false;
}

// Every project lives in one directory, so module paths and the texts that name them are equal across builds.
function emitRowOf(files: string[][], file: string): EmitRow {
	const dir = `${root}/out/emitReads/p`;
	removeAll(dir);
	ensureDir(dir);
	for (const entry of files) writeFile(`${dir}/${entry[0]}`, entry[1]);
	env.set("MSC_LOWER_READS", `${dir}/reads`);
	const built = execFileResult(msc, ["build", `${dir}/main.ms`, "--emit=c", "--output=prog"], dir);
	env.set("MSC_LOWER_READS", "");
	const row = new EmitRow();
	row.built = built.exitCode == 0;
	for (const folder of readDir(`${dir}/reads`)) {
		const text = readFile(`${dir}/reads/${folder.replace("/", "")}/rows.tsv.emit`);
		if (!text.ok) continue;
		for (const line of text.value.split("\n")) {
			const f = line.split("\t");
			if (f.length < 4 || !f[0].endsWith(file)) continue;
			row.tree = f[1];
			row.code = f[2];
			row.reads = f[3].split("\u001e").map((r: string): string => r.replaceAll("\u001f", "\t"));
			row.found = true;
		}
	}
	return row;
}

function onlyIn(a: EmitRow, b: EmitRow): string[] {
	return a.reads.filter((r: string): boolean => !b.reads.includes(r));
}

const LIB = `export function used(): int32 { return 1; }
export function spare(): int32 { return 2; }
`;

const USES_ONE = `import { used } from "./lib";
console.log(used());
`;

const USES_BOTH = `import { used, spare } from "./lib";
console.log(used() + spare());
`;

test "an importer that makes a library routine alive changes that routine's alive read and the library's C text" {
	const one = emitRowOf([["lib.ms", LIB], ["main.ms", USES_ONE]], "/lib.ms");
	const both = emitRowOf([["lib.ms", LIB], ["main.ms", USES_BOTH]], "/lib.ms");
	assert one.built && both.built && one.found && both.found, "lib.ms has an emission row in both builds";
	assert one.tree == both.tree, "the library's analysed tree is the same";
	const a = onlyIn(one, both);
	const b = onlyIn(both, one);
	assert a.length == 1 && a[0].startsWith("alive\tspare.") && a[0].endsWith("\t0"), `${a.join("|")} ## ${b.join("|")}`;
	assert b.length == 1 && b[0].startsWith("alive\tspare.") && b[0].endsWith("\t1"), `${a.join("|")} ## ${b.join("|")}`;
	assert one.code != both.code, "a routine that stays dead leaves no C text";
}

test "an importer that changes nothing the library's text reads leaves its emission reads and C text equal" {
	const first = emitRowOf([["lib.ms", LIB], ["main.ms", USES_BOTH]], "/lib.ms");
	const second = emitRowOf([["lib.ms", LIB], ["main.ms", USES_BOTH + "console.log(used(), 2);\n"]], "/lib.ms");
	assert first.built && second.built && first.found && second.found, "lib.ms has an emission row in both builds";
	assert first.tree == second.tree, "the library's analysed tree is the same";
	assert first.reads.join("\n") == second.reads.join("\n"), `${onlyIn(first, second).join("|")} ## ${onlyIn(second, first).join("|")}`;
	assert first.code == second.code, "equal tree, equal reads, equal C text";
	assert first.reads.length > 0, "the emission recorded something";
}

const MID = `import { bump } from "./inl";
export function twice(x: int32): int32 { return bump(bump(x)); }
`;

const INLINE_MAIN = `import { twice } from "./mid";
console.log(twice(1));
`;

function inlineLib(step: string): string {
	return `@inline\nexport function bump(x: int32): int32 { return x + ${step}; }\n`;
}

test "an @inline body another module declares is read by the module that copies it" {
	const one = emitRowOf([["inl.ms", inlineLib("1")], ["mid.ms", MID], ["main.ms", INLINE_MAIN]], "/mid.ms");
	const two = emitRowOf([["inl.ms", inlineLib("2")], ["mid.ms", MID], ["main.ms", INLINE_MAIN]], "/mid.ms");
	assert one.built && two.built && one.found && two.found, "mid.ms has an emission row in both builds";
	assert one.tree == two.tree, "the copying module's analysed tree is the same";
	const a = onlyIn(one, two).filter((r: string): boolean => r.startsWith("inlineBody\tbump."));
	const b = onlyIn(two, one).filter((r: string): boolean => r.startsWith("inlineBody\tbump."));
	assert a.length == 1 && b.length == 1, `${onlyIn(one, two).join("|")} ## ${onlyIn(two, one).join("|")}`;
	assert one.code != two.code, "the copied body is in the copying module's C text";
}
