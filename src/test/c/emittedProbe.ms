// A build with MSC_LOWER_EMITTED_PROBE=1 asks, before it emits, whether the record the last build stored for each module still
// holds, by computing every read the record names from this build's facts. After a no-op rebuild every module is green; after
// an edit in another module the modules whose text read it are red and the first read that differs is named.
import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;

class Probed {
	ok: boolean = false;
	log: string = "";
	lines: string[] = [];
}

function build(dir: string, files: string[][]): Probed {
	ensureDir(dir);
	for (const f of files) writeFile(`${dir}/${f[0]}`, f[1]);
	env.set("MSC_LOWER_UNITS", `${dir}/units`);
	env.set("MSC_LOWER_UNITS_MODE", "write");
	env.set("MSC_LOWER_EMITTED", "1");
	env.set("MSC_LOWER_EMITTED_PROBE", "1");
	const r = execFileResult(msc, ["build", `${dir}/main.ms`, "--emit=c", "--output=prog"], dir);
	for (const v of ["MSC_LOWER_UNITS", "MSC_LOWER_UNITS_MODE", "MSC_LOWER_EMITTED", "MSC_LOWER_EMITTED_PROBE"]) env.set(v, "");
	const out = new Probed();
	out.ok = r.exitCode == 0;
	out.log = `${r.output}${r.errorOutput}`.substring(0, 1500);
	for (const line of r.output.split("\n")) if (line.startsWith("emitted probe ")) out.lines.push(line);
	return out;
}

function fresh(name: string): string {
	const dir = `${root}/out/emittedProbe/${name}`;
	removeAll(dir);
	return dir;
}

function verdictOf(p: Probed, suffix: string): string {
	for (const line of p.lines) {
		const at = line.indexOf(": ");
		if (line.substring("emitted probe ".length, at).endsWith(suffix)) return line.substring(at + 2);
	}
	return "no line";
}

function notGreen(p: Probed): string[] {
	return p.lines.filter((l: string): boolean => !l.endsWith(": green"));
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

const GEN = `export function id<T>(x: T): T { return x; }
`;

function user(fn: string, arg: string): string {
	return `import { id } from "./gen";\nexport function ${fn}() { return id(${arg}); }\n`;
}

const GEN_MAIN = `import { fa } from "./a";
import { fb } from "./b";
console.log(fa(), fb());
`;

test "a no-op rebuild finds every module's record current" {
	const dir = fresh("noop");
	const files = [["lib.ms", LIB], ["main.ms", USES_BOTH]];
	const first = build(dir, files);
	assert first.ok, first.log;
	assert first.lines.length > 0 && first.lines.every((l: string): boolean => l.includes("red record: no record")), `the first build found a record: ${first.lines.join("\n")}`;
	const again = build(dir, files);
	assert again.ok, again.log;
	assert again.lines.length == first.lines.length, `${again.lines.length} lines against ${first.lines.length}`;
	assert notGreen(again).length == 0, notGreen(again).join("\n");
}

test "an importer that starts using a library routine turns the library's record red on the routine's alive read" {
	const dir = fresh("alive");
	const one = build(dir, [["lib.ms", LIB], ["main.ms", USES_ONE]]);
	assert one.ok, one.log;
	const two = build(dir, [["lib.ms", LIB], ["main.ms", USES_BOTH]]);
	assert two.ok, two.log;
	const lib = verdictOf(two, "/lib.ms");
	assert lib.startsWith("red alive spare."), `lib.ms: ${lib}`;
}

test "a field type edited in another module turns the record of the module that spells the struct out red on the shape read" {
	const dir = fresh("field");
	const one = build(dir, [["a.ms", fieldLib("int32", "1")], ["b.ms", FIELD_B], ["main.ms", FIELD_MAIN]]);
	assert one.ok, one.log;
	const two = build(dir, [["a.ms", fieldLib("string", "\"two\"")], ["b.ms", FIELD_B], ["main.ms", FIELD_MAIN]]);
	assert two.ok, two.log;
	const b = verdictOf(two, "/b.ms");
	assert b.startsWith("red") && b.includes("shape"), `b.ms: ${b}`;
}

test "an enum member added in another module turns the record of the module that defines its members red on the shape read" {
	const dir = fresh("enum");
	const files = (members: string): string[][] => [["d.ms", `export enum Color { ${members} }\n`], ["b.ms", ENUM_B], ["a.ms", ENUM_A], ["main.ms", ENUM_MAIN]];
	const one = build(dir, files("Red, Green"));
	assert one.ok, one.log;
	const two = build(dir, files("Red, Green, Blue"));
	assert two.ok, two.log;
	const a = verdictOf(two, "/a.ms");
	assert a.startsWith("red") && a.includes("shape"), `a.ms: ${a}`;
}

test "an instance whose owner moves turns the record of the module that read the owner red on the owner read" {
	const dir = fresh("owner");
	const one = build(dir, [["gen.ms", GEN], ["a.ms", user("fa", "1")], ["b.ms", user("fb", "2")], ["main.ms", GEN_MAIN]]);
	assert one.ok, one.log;
	const two = build(dir, [["gen.ms", GEN], ["a.ms", user("fa", "\"s\"")], ["b.ms", user("fb", "2")], ["main.ms", GEN_MAIN]]);
	assert two.ok, two.log;
	const b = verdictOf(two, "/b.ms");
	assert b.startsWith("red owner "), `b.ms: ${b}`;
}

const FRONT_MAIN = `import { front } from "./front";
import { fa } from "./a";
import { fb } from "./b";
console.log(front(), fa(), fb());
`;

const FRONT = `export function front(): int32 { return 0; }
`;

test "a module added before the others leaves the record of a module that uses an instance current" {
	const dir = fresh("shift");
	const one = build(dir, [["gen.ms", GEN], ["a.ms", user("fa", "1")], ["b.ms", user("fb", "2")], ["main.ms", GEN_MAIN]]);
	assert one.ok, one.log;
	const two = build(dir, [["front.ms", FRONT], ["gen.ms", GEN], ["a.ms", user("fa", "1")], ["b.ms", user("fb", "2")], ["main.ms", FRONT_MAIN]]);
	assert two.ok, two.log;
	assert verdictOf(two, "/a.ms") == "green", `a.ms: ${verdictOf(two, "/a.ms")}`;
	assert verdictOf(two, "/b.ms") == "green", `b.ms: ${verdictOf(two, "/b.ms")}`;
}
