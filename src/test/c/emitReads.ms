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

const FIELD_B = `import { C } from "./a";
export { C } from "./a";
export function make() {
	return { value: new C() };
}
`;

const FIELD_MAIN = `import { C, make } from "./b";
const c = new C();
console.log(\`\${c.x} \${make().value.x}\`);
`;

function fieldLib(type: string, init: string): string {
	return `export class C {\n\tx: ${type} = ${init};\n}\n`;
}

test "a class another module declares is read through its field types by the module whose text spells the struct out" {
	const num = emitRowOf([["a.ms", fieldLib("int32", "1")], ["b.ms", FIELD_B], ["main.ms", FIELD_MAIN]], "/b.ms");
	const str = emitRowOf([["a.ms", fieldLib("string", "\"two\"")], ["b.ms", FIELD_B], ["main.ms", FIELD_MAIN]], "/b.ms");
	assert num.built && str.built && num.found && str.found, "b.ms has an emission row in both builds";
	assert num.tree == str.tree, "b's analysed tree is the same";
	const a = onlyIn(num, str).filter((r: string): boolean => r.startsWith("shape\t"));
	const b = onlyIn(str, num).filter((r: string): boolean => r.startsWith("shape\t"));
	assert a.length == 1 && b.length == 1, `${onlyIn(num, str).join("|")} ## ${onlyIn(str, num).join("|")}`;
	assert num.code != str.code, "the field's C type is in b's C text";
}

function colors(members: string): string {
	return `export enum Color { ${members} }\n`;
}

const ENUM_B = `import { pick } from "./a";
export function viaB(): string {
	return pick(1);
}
`;

const ENUM_A = `import { viaB } from "./b";
import { Color } from "./d";
export function pick(n: int32): string {
	const c = n == 0 ? Color.Red : Color.Green;
	return \`\${c}\`;
}
export function both(): string {
	return viaB();
}
`;

const ENUM_MAIN = `import { both } from "./a";
console.log(both());
`;

test "an enum another module declares is read through its members by the module whose text defines them" {
	const two = emitRowOf([["d.ms", colors("Red, Green")], ["b.ms", ENUM_B], ["a.ms", ENUM_A], ["main.ms", ENUM_MAIN]], "/a.ms");
	const three = emitRowOf([["d.ms", colors("Red, Green, Blue")], ["b.ms", ENUM_B], ["a.ms", ENUM_A], ["main.ms", ENUM_MAIN]], "/a.ms");
	assert two.built && three.built && two.found && three.found, "a.ms has an emission row in both builds";
	assert two.tree == three.tree, "a's analysed tree is the same";
	const x = onlyIn(two, three).filter((r: string): boolean => r.startsWith("shape\t"));
	const y = onlyIn(three, two).filter((r: string): boolean => r.startsWith("shape\t"));
	assert x.length == 1 && y.length == 1, `${onlyIn(two, three).join("|")} ## ${onlyIn(three, two).join("|")}`;
	assert two.code != three.code, "the member's #define is in a's C text";
}
