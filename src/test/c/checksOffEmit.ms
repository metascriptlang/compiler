import { compileToC, compileToJSWithStd, builtModuleC } from "../helpers";
import { cwd } from "std/process";
import { writeFile, ensureDir, removeAll, readFile } from "std/fs";
import { hostTargetInfo } from "../../checker/types";

function emitted(source: string, danger: boolean): string {
	const r = compileToC(source, hostTargetInfo(), false, true, danger);
	if (!r.ok) throw new Error(`${source}: ${r.error}`);
	return r.value;
}

const checkedOps = ["msAddI32(", "msMulI32(", "msAddAssign(", "msCheckRange", "ArrayAccess(", "msSpanAccess("];

const twins = `@checks(false)
function sumOff(xs: int32[], n: int32): int16 {
	let s: int32 = 0;
	for (let i: int32 = 0; i < n; i++) s += xs[i + 1] * 3;
	return s as int16;
}
function sumOn(xs: int32[], n: int32): int16 {
	let s: int32 = 0;
	for (let i: int32 = 0; i < n; i++) s += xs[i + 1] * 3;
	return s as int16;
}
console.log(sumOff([1, 2, 3], 2), sumOn([1, 2, 3], 2));`;

const generic = `@checks(false)
function pick<T>(xs: T[], i: int32): T { return xs[i + 1]; }
console.log(pick([1, 2] as int32[], 0), pick([1.5, 2.5], 0));`;

function bodiesOf(c: string, name: string): string[] {
	const lines = c.split("\n");
	const out: string[] = [];
	for (let start = 0; start < lines.length; start++) {
		const line = lines[start];
		if (!line.endsWith(") {") || !line.includes(` ${name}`) || line.startsWith(" ") || line.startsWith("\t")) continue;
		let end = start + 1;
		while (end < lines.length && lines[end] != "}") end++;
		out.push(lines.slice(start + 1, end).join("\n"));
	}
	return out;
}

function checksIn(body: string): string[] {
	const found: string[] = [];
	for (const op of checkedOps) if (body.contains(op)) found.push(op);
	return found;
}

test "a @checks(false) routine is emitted with no overflow, bounds or range check, and its twin keeps every one" {
	const c = emitted(twins, false);
	const off = bodiesOf(c, "sumOff");
	const on = bodiesOf(c, "sumOn");
	assert off.length == 1 && on.length == 1, c;
	assert checksIn(off[0]).length == 0, `${checksIn(off[0]).join(" ")}\n${off[0]}`;
	assert checksIn(on[0]).length >= 4, `${checksIn(on[0]).join(" ")}\n${on[0]}`;
}

test "every instance of a generic @checks(false) routine is emitted with no check" {
	const c = emitted(generic, false);
	const bodies = bodiesOf(c, "pick");
	assert bodies.length == 2, c;
	for (const body of bodies) assert checksIn(body).length == 0, body;
}

test "--danger emits the same unchecked body for both twins" {
	const c = emitted(twins, true);
	for (const name of ["sumOff", "sumOn"]) {
		const bodies = bodiesOf(c, name);
		assert bodies.length == 1 && checksIn(bodies[0]).length == 0, c;
	}
}

test "on JS a @checks(false) routine adds without the overflow check its twin keeps" {
	const r = compileToJSWithStd("@checks(false)\nfunction addOff(a: int32, b: int32): int32 { return a + b; }\nfunction addOn(a: int32, b: int32): int32 { return a + b; }", hostTargetInfo(), false, true);
	assert r.ok, r.ok ? "" : r.error;
	const off = jsBody(r.value, "addOff");
	const on = jsBody(r.value, "addOn");
	assert off != "" && !off.contains("msOverflowI32"), r.value;
	assert on.contains("msOverflowI32"), r.value;
}

function jsBody(js: string, name: string): string {
	const start = js.indexOf(`function ${name}`);
	if (start < 0) return "";
	const end = js.indexOf("\n}", start);
	return end < 0 ? "" : js.slice(start, end);
}

const misuses: { source: string, refusal: string }[] = [
	{ source: "@checks(true)\nfunction f(): int32 { return 1; }", refusal: "@checks takes one argument, false" },
	{ source: "@checks\nfunction f(): int32 { return 1; }", refusal: "@checks takes one argument, false" },
	{ source: "@checks(false)\nconst k: int32 = 1;", refusal: "@checks(false) applies to a module-level function" },
	{ source: "@checks(false)\nasync function f(): Promise<int32> { return 1; }", refusal: "@checks(false) applies to a function that is neither async nor a generator" },
	{ source: "@checks(false)\nfunction* f(): Iterator<int32> { yield 1; }", refusal: "@checks(false) applies to a function that is neither async nor a generator" },
	{ source: "@checks(false)\nfunction f(n: int32): int32 { const g = (k: int32): int32 => k + n; return g(1); }", refusal: "@checks(false) applies to a function without nested functions or test blocks" },
	{ source: "@checks(false)\nfunction f(n: int32): int32 {\n\ttest \"inner\" { assert n > 0; }\n\treturn n;\n}", refusal: "@checks(false) applies to a function without nested functions or test blocks" },
	{ source: "@checks(false)\nfunction f(n: int32): int32 {\n\tassert n > 0;\n\treturn n;\n}", refusal: "'assert' can only be used inside test blocks" },
	{ source: "class C {\n\t@checks(false)\n\tf(): int32 { return 1; }\n}\nconsole.log(new C().f());", refusal: "@checks(false) applies to a module-level function" },
	{ source: "function outer(): int32 {\n\t@checks(false)\n\tfunction inner(): int32 { return 1; }\n\treturn inner();\n}\nconsole.log(outer());", refusal: "@checks(false) applies to a module-level function" },
];

test "@checks is refused at its declaration on every shape it cannot turn off" {
	for (const m of misuses) {
		const r = compileToC(m.source);
		assert !r.ok && r.error.contains(m.refusal), `${m.source}\n${r.ok ? r.value : r.error}`;
	}
}

const ucs2Program = `import { Buffer } from "std/core/buffer";
const b = Buffer.fromString("héllo \u{1F600} ".repeat(50), "utf16le");
console.log(b.toStringEncoded("utf16le", 0, b.length).length);`;

const ucs2Names = ["ucs2Text", "unitAt", "pairsAt"];

function carriesCheck(body: string): boolean {
	return checksIn(body).length > 0 || body.contains("msAddI64(") || body.contains("msSubI32(");
}

test "the std UCS-2 decoder and its unit readers carry no check in --release" {
	const c = builtModuleC("checksOffEmit", "ucs2", ucs2Program, ["--release"], "codec");
	for (const name of ucs2Names) {
		const bodies = bodiesOf(c, `${name}__`);
		assert bodies.length == 1, `${name}\n${c}`;
		assert !carriesCheck(bodies[0]), `${name}\n${bodies[0]}`;
	}
}

test "the same decoder without @checks(false) carries its checks in --release" {
	const read = readFile("std/core/buffer/codec.ms");
	assert read.ok;
	const source = read.value.replaceAll("\r\n", "\n");
	assert source.contains("@checks(false)\n"), "std/core/buffer/codec.ms lost its @checks(false)";
	const at = `${cwd()}/out/checksOffEmit/ucs2CheckedLib`;
	removeAll(at);
	ensureDir(at);
	writeFile(`${at}/codec.ms`, source.replaceAll("@checks(false)\n", "").replaceAll("\"../", "\"std/core/"));
	const c = builtModuleC("checksOffEmit", "ucs2Checked", `import { ucs2Text } from "../ucs2CheckedLib/codec";
const bytes: uint8[] = [0x61, 0x00, 0x3D, 0xD8, 0x00, 0xDE];
console.log(ucs2Text(bytes).length);`, ["--release"], "codec");
	for (const name of ucs2Names) {
		const bodies = bodiesOf(c, `${name}__`);
		assert bodies.length == 1, `${name}\n${c}`;
		assert carriesCheck(bodies[0]), `${name}\n${bodies[0]}`;
	}
}
