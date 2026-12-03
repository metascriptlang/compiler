// A default-on global store entry whose payload changed while its framing stayed intact is a miss:
// the object store, the linked image, a C header module, an import record and the prelude pack.
// Each test builds a project through one fresh global store with the compiler under test ($MSC,
// else `./msc`), damages the stored payload, and requires the next build to equal the first. A
// debug link is stored only where no debug-info step follows it: the image test runs on Linux only.
import { execFileResult, cwd, env, platform } from "std/process";
import { writeFile, ensureDir, removeAll, readDir, readFile, readFileBytes, writeFileBytes, exists } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
const BASE = `${root}/out/storeSeal`;

class Run {
	code: int64 = 0;
	log: string = "";
	out: string = "";
}

function project(name: string, files: string[][]): string {
	const dir = `${BASE}/${name}`;
	removeAll(dir);
	ensureDir(dir);
	for (const f of files) writeFile(`${dir}/${f[0]}`, f[1]);
	return dir;
}

const TWICE: string[][] = [
	["a.ms", "export function twice(x: int32): int32 { return x * 2; }\n"],
	["main.ms", "import { twice } from \"./a\";\nconsole.log(twice(21));\n"],
];

function build(dir: string, local: string): Run {
	removeAll(`${dir}/out/debug/main`);
	env.delete("MSC_NO_GLOBAL_CACHE");
	env.delete("MSC_NO_HEADER_CACHE");
	env.set("MSC_GLOBAL_CACHE_DIR", `${dir}/global`);
	env.set("MSC_CACHE_DIR", `${dir}/${local}`);
	const r = execFileResult(msc, ["build", "main.ms", "--time", "--verbose"], dir);
	const out = new Run();
	out.code = r.exitCode;
	out.log = `${r.output}${r.errorOutput}`;
	if (r.exitCode == 0) out.out = execFileResult(`${dir}/out/debug/main`, [], dir).output.trim();
	return out;
}

function filesUnder(dir: string, suffix: string, found: string[]): string[] {
	if (!exists(dir)) return found;
	for (const entry of readDir(dir)) {
		if (entry.endsWith("/")) filesUnder(`${dir}/${entry.slice(0, entry.length - 1)}`, suffix, found);
		else if (entry.endsWith(suffix)) found.push(`${dir}/${entry}`);
	}
	return found;
}

function bytesOf(path: string): uint8[] {
	const out: uint8[] = [];
	const r = readFileBytes(path);
	if (!r.ok) return out;
	for (let i = 0; i < r.value.length; i += 1) out.push(r.value[i]);
	return out;
}

function sameBytes(a: uint8[], b: uint8[]): boolean {
	if (a.length != b.length) return false;
	for (let i = 0; i < a.length; i += 1) {
		if (a[i] != b[i]) return false;
	}
	return true;
}

function damage(path: string, kind: string): uint8[] {
	const intact = bytesOf(path);
	const damaged: uint8[] = kind == "truncate half" ? intact.slice(0, intact.length / 2) : intact.slice(0, intact.length);
	if (kind == "flip a byte") damaged[intact.length / 2] = (damaged[intact.length / 2] ^ 1) as uint8;
	if (!writeFileBytes(path, damaged).ok) throw new Error(`cannot damage ${path}`);
	return damaged;
}

function graphLine(log: string): string {
	for (const line of log.split("\n")) {
		if (line.includes("graphLoad:")) return line;
	}
	return "";
}

test "a stored object damaged under its intact manifest is a counted miss, never restored" {
	for (const kind of ["flip a byte", "truncate half"]) {
		const dir = project("object", TWICE);
		const first = build(dir, "local1");
		assert first.code == 0 && first.out == "42", first.log.slice(0, 600);
		const stored = filesUnder(`${dir}/global/store`, ".o", []);
		assert stored.length > 0, "the first build stored no object";
		const damaged: uint8[][] = [];
		for (const path of stored) damaged.push(damage(path, kind));
		const second = build(dir, "local2");
		assert second.code == 0 && second.out == "42", `${kind}: ${second.code} ${second.log}`.slice(0, 800);
		for (const local of filesUnder(`${dir}/local2`, ".o", [])) {
			const bytes = bytesOf(local);
			for (const d of damaged) assert !sameBytes(bytes, d), `${kind}: ${local} was restored from a damaged store object`;
		}
		assert second.log.includes("stored object does not match its digest"), `${kind}: no counted miss:\n${second.log}`.slice(0, 800);
		const third = build(dir, "local3");
		assert third.code == 0 && third.out == "42" && !third.log.includes("does not match"), `${kind}: the store was not repaired:\n${third.log}`.slice(0, 800);
	}
}

test "a stored linked image damaged under its digest is linked again, never restored" {
	if (platform != "linux") return;
	for (const kind of ["flip a byte", "truncate half"]) {
		const dir = project("image", TWICE);
		const first = build(dir, "local");
		assert first.code == 0 && first.out == "42", first.log.slice(0, 600);
		const images = filesUnder(`${dir}/global/build/o`, "image", []);
		assert images.length == 1, `${images.length} stored images`;
		damage(images[0], kind);
		const second = build(dir, "local");
		assert second.code == 0 && second.out == "42", `${kind}: ${second.code} ${second.log}`.slice(0, 800);
		assert !second.log.includes("restored the linked image from the store"), `${kind}: a damaged image was restored`;
		const third = build(dir, "local");
		assert third.code == 0 && third.out == "42", third.log.slice(0, 600);
		assert third.log.includes("restored the linked image from the store"), `${kind}: the store was not repaired:\n${third.log}`.slice(0, 800);
	}
}

test "a C header module changed under its intact record is translated again" {
	const dir = project("header", [
		["m.h", "int abs(int x);\n"],
		["main.ms", "import { abs } from \"./m.h\";\nconsole.log(abs(-42));\n"],
	]);
	const first = build(dir, "local1");
	assert first.code == 0 && first.out == "42", first.log.slice(0, 600);
	let changed = "";
	for (const path of filesUnder(`${dir}/global/headers`, ".hi", [])) {
		const text = try readFile(path) catch "";
		if (!text.includes("function abs(")) continue;
		writeFile(path, text.replace("function abs(", "function abt("));
		changed = path;
	}
	assert changed != "", "no stored header module declares abs";
	const second = build(dir, "local2");
	assert second.code == 0 && second.out == "42", `${second.code} ${second.log}`.slice(0, 800);
	assert !(try readFile(changed) catch "").includes("function abt("), "the changed record was kept";
}

test "an import record whose line changed under its intact framing is a counted corrupt miss" {
	const dir = project("imports", TWICE);
	const first = build(dir, "local1");
	assert first.code == 0 && first.out == "42", first.log.slice(0, 600);
	let changed = "";
	for (const path of filesUnder(`${dir}/global/headers`, ".hi", [])) {
		if (changed != "") break;
		const lines = (try readFile(path) catch "").split("\n");
		for (let i = 0; i < lines.length; i += 1) {
			const f = lines[i].split("\t");
			if (lines[0] != "MSHM1" || f.length != 4 || f[1].length == 0) continue;
			const last = f[1].byteAt(f[1].length - 1);
			if (last < 48 || last > 57) continue;
			f[1] = `${f[1].slice(0, f[1].length - 1)}${last == 57 ? "8" : String.fromCharCode(last + 1)}`;
			lines[i] = f.join("\t");
			writeFile(path, lines.join("\n"));
			changed = path;
			break;
		}
	}
	assert changed != "", "no stored import record has an import row";
	const second = build(dir, "local2");
	assert second.code == 0 && second.out == "42", `${second.code} ${second.log}`.slice(0, 800);
	assert graphLine(second.log).includes("corruptx1"), `no counted miss: ${graphLine(second.log)}`;
	const third = build(dir, "local3");
	assert !graphLine(third.log).includes("corrupt"), `the record was not rewritten: ${graphLine(third.log)}`;
}

test "a prelude pack changed under its intact stamp line is checked again and rewritten" {
	const dir = project("pack", [["main.ms", "@comptime\nexport function seven(): int32 { return 7; }\nexport const SEVEN: int32 = seven();\nconsole.log(SEVEN * 6);\n"]]);
	const first = build(dir, "local1");
	assert first.code == 0 && first.out == "42", first.log.slice(0, 600);
	const packs = filesUnder(`${dir}/global/prelude`, ".pk", []);
	assert packs.length == 1, `${packs.length} packs`;
	const text = try readFile(packs[0]) catch "";
	assert text.includes("console"), "the pack names no console";
	writeFile(packs[0], text.replace("console", "consolf"));
	const second = build(dir, "local2");
	assert second.code == 0 && second.out == "42", `${second.code} ${second.log}`.slice(0, 800);
	assert second.log.includes("preludePack: hit=0") && !second.log.includes("preludePack: hit=1"), "a changed pack was loaded";
	const third = build(dir, "local3");
	assert third.log.includes("preludePack: hit=1"), "the pack was not rewritten";
}
