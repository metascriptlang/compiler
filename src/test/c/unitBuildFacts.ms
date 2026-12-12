import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;

const LIB = `export class Reader {
	s: string;
	pos: int32;
	constructor(s: string) { this.s = s; this.pos = 0; }
}
export function cut(s: string, a: int32, b: int32): string {
	return s.substring(a, b);
}
export function cutW(s: string, r: Reader, a: int32, b: int32): string {
	r.s = "reset";
	return s.substring(a, b);
}
export function each(xs: string[], f: (s: string) => void): void {
	for (const x of xs) f(x);
}
let saved: ((s: string) => void) | null = null;
export function keep(xs: string[], f: (s: string) => void): void {
	saved = f;
	for (const x of xs) f(x);
}
export class Link { v: int32 = 0; next: Link | null = null; }
export function nextOf(n: Readonly<Link>): Readonly<Link> | null { return n.next; }
`;

const MAIN = `import { Reader, cut, cutW, each, keep, Link, nextOf } from "./lib";
class Other { t: string = ""; }
function str(r: Reader, end: int32): string {
	const v = cut(r.s, r.pos, end);
	r.pos = end;
	return v;
}
function strW(r: Reader, end: int32): string {
	const v = cutW(r.s, r, r.pos, end);
	r.pos = end;
	return v;
}
function viaEach(names: string[]): int32 {
	const first = names[0];
	let n: int32 = 0;
	each(names, (s: string): void => { if (s == first) n += 1; });
	return n;
}
function viaKeep(names: string[]): int32 {
	const first = names[0];
	let n: int32 = 0;
	keep(names, (s: string): void => { if (s == first) n += 1; });
	return n;
}
function retag(o: Other): void { o.t = "x"; }
function unlink(n: Link): void { n.next = null; }
function hop(n: Link, o: Other): int32 {
	const v = nextOf(n);
	retag(o);
	return v != null ? v.v : 0;
}
function hopW(n: Link): int32 {
	const v = nextOf(n);
	unlink(n);
	return v != null ? v.v : 0;
}
const r = new Reader("x".repeat(10) + "abcdef");
const a = new Link();
a.next = new Link();
console.log(str(r, 13), strW(new Reader("abcdefgh"), 3), viaEach(["a", "b", "a"]), viaKeep(["a", "b", "a"]), hop(a, new Other()), hopW(a));
`;

const built = new HashMap<string, string>();

function build(name: string, unit: boolean): string {
	const known = built.get(name);
	if (known != null) return known;
	const dir = `${root}/out/unitBuildFacts/${name}`;
	removeAll(dir);
	ensureDir(dir);
	writeFile(`${dir}/lib.ms`, LIB);
	writeFile(`${dir}/main.ms`, MAIN);
	const cacheBefore = env.get("MSC_CACHE_DIR");
	env.set("MSC_CACHE_DIR", `${dir}/cache`);
	if (unit) env.set("MSC_UNIT_BUILD", "1");
	try {
		const built = execFileResult(msc, ["build", `${dir}/main.ms`, "--emit=c", "--output=prog"], dir);
		if (built.exitCode != 0) throw new Error(`${built.output}${built.errorOutput}`);
	} finally {
		env.delete("MSC_UNIT_BUILD");
		if (cacheBefore != "") env.set("MSC_CACHE_DIR", cacheBefore);
		else env.delete("MSC_CACHE_DIR");
	}
	const code = mainC(`${dir}/out`);
	built.set(name, code);
	return code;
}

function mainC(dir: string): string {
	for (const name of readDir(dir)) {
		if (name.endsWith("/")) {
			const inner = mainC(`${dir}/${name.replace("/", "")}`);
			if (inner != "") return inner;
			continue;
		}
		if (name != "mainOms.c" && !name.endsWith("ZmainOms.c")) continue;
		const text = readFile(`${dir}/${name}`);
		if (text.ok) return text.value;
	}
	return "";
}

function body(code: string, fn: string): string {
	const lines = code.split("\n");
	const out: string[] = [];
	let inside = false;
	for (const line of lines) {
		if (!inside && line.contains(` ${fn}__`) && line.contains("mainOms_u") && line.trimEnd().endsWith("{")) inside = true;
		if (!inside) continue;
		out.push(line);
		if (line == "}") break;
	}
	return out.join("\n");
}

function count(text: string, op: string): int32 {
	return (text.split(op).length - 1) as int32;
}

test "in the unit build a string field passed to a routine of an imported module that only reads it is not copied, as in the whole-program build" {
	const unit = body(build("unit", true), "str");
	const plain = body(build("plain", false), "str");
	assert unit.contains("cut__") && count(unit, "msStringCopy(") == 0, `unit build str:\n${unit}`;
	assert plain.contains("cut__") && count(plain, "msStringCopy(") == 0, `whole-program build str:\n${plain}`;
}

test "in the unit build a string field passed to a routine of an imported module that writes that field is copied, as in the whole-program build" {
	const unit = body(build("unit", true), "strW");
	const plain = body(build("plain", false), "strW");
	assert count(unit, "msStringCopy(") == 1, `unit build strW:\n${unit}`;
	assert count(plain, "msStringCopy(") == 1, `whole-program build strW:\n${plain}`;
}

test "in the unit build a closure passed to a routine of an imported module that only calls it is lent to that routine's reader clone with no count, as in the whole-program build" {
	const each = body(build("unit", true), "viaEach");
	const plain = body(build("plain", false), "viaEach");
	assert each.contains("eachdollarlent___") && count(each, "msIncref(") == 0, `unit build viaEach:\n${each}`;
	assert plain.contains("eachdollarlent___") && count(plain, "msIncref(") == 0, `whole-program build viaEach:\n${plain}`;
}

test "in the unit build a view returned by a routine of an imported module stays a borrow across a call that writes another slot, and is counted across one that writes the slot it reads" {
	const code = build("unit", true);
	const plain = build("plain", false);
	assert body(code, "hop").contains("nextOf__") && count(body(code, "hop"), "msIncref") == 0, `unit build hop:\n${body(code, "hop")}`;
	assert count(body(plain, "hop"), "msIncref") == 0, `whole-program build hop:\n${body(plain, "hop")}`;
	assert count(body(code, "hopW"), "msIncref") == 1 && count(body(plain, "hopW"), "msIncref") == 1, `unit build hopW:\n${body(code, "hopW")}`;
}
