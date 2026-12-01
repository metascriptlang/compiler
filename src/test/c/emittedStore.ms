// A build that writes the lowered units with MSC_LOWER_EMITTED also writes one emitted-C record per module: its C text
// byte for byte, the four init flags the dispatcher used, the unit key and the emission reads. A record that is cut short,
// altered or written for another compiler, config or source is refused as a counted miss with its reason.
import { execFileResult, cwd, env } from "std/process";
import { writeFile, ensureDir, removeAll, readFile, readDir } from "std/fs";
import { unescapeP } from "../../checker/rowCodec";
import { LoweredGuard, loweredSourceDigest } from "../../compiler/transam/lowered";
import { EmittedRecord, EmittedTally, EmittedToWrite, probeEmitted, readEmitted, writeEmittedRecords } from "../../compiler/transam/emitted";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;

class Built {
	ok: boolean = false;
	log: string = "";
	c: string[] = [];
	dispatch: string = "";
	dir: string = "";
	files: string[] = [];
}

function cFiles(dir: string, b: Built): void {
	for (const name of readDir(dir)) {
		if (name.endsWith("/")) {
			cFiles(`${dir}/${name.replace("/", "")}`, b);
			continue;
		}
		if (!name.endsWith(".c")) continue;
		const text = readFile(`${dir}/${name}`);
		if (!text.ok) continue;
		if (name == "_dispatch.c") b.dispatch = text.value;
		else b.c.push(text.value);
	}
}

// mode is the MSC_LOWER_UNITS_MODE; oracle sets MSC_LOWER_READS so the emission reads are recorded.
function build(name: string, mode: string, oracle: boolean): Built {
	const dir = `${root}/out/emittedStore/${name}`;
	removeAll(dir);
	ensureDir(dir);
	writeFile(`${dir}/lib.ms`, LIB);
	writeFile(`${dir}/main.ms`, MAIN);
	env.set("MSC_LOWER_UNITS", `${dir}/units`);
	env.set("MSC_LOWER_UNITS_MODE", mode);
	env.set("MSC_LOWER_EMITTED", "1");
	if (oracle) env.set("MSC_LOWER_READS", `${dir}/reads`);
	const r = execFileResult(msc, ["build", `${dir}/main.ms`, "--emit=c", "--output=prog"], dir);
	for (const v of ["MSC_LOWER_UNITS", "MSC_LOWER_UNITS_MODE", "MSC_LOWER_EMITTED", "MSC_LOWER_READS"]) env.set(v, "");
	const out = new Built();
	out.dir = dir;
	out.ok = r.exitCode == 0;
	out.log = `${r.output}${r.errorOutput}`.substring(0, 1500);
	if (!out.ok) return out;
	cFiles(`${dir}/out`, out);
	for (const f of readDir(`${dir}/units`)) if (f.endsWith(".e")) out.files.push(`${dir}/units/${f}`);
	return out;
}

const LIB = `export class Box { n: int32 = 0; }
export const names: string[] = ["a", "b"];
export function bump(b: Box): int32 {
	b.n += names.length;
	return b.n;
}
`;

const MAIN = `import { Box, bump } from "./lib";
const b = new Box();
console.log(bump(b));
`;

// The guard a record was written under, read from its own header, so a check can name one field it changes.
function textOf(file: string): string {
	const r = readFile(file);
	if (!r.ok) throw new Error(`cannot read ${file}`);
	return r.value;
}

function guardOf(file: string): LoweredGuard {
	const lines = textOf(file).split("\n");
	const g = new LoweredGuard();
	g.source = lines[2].split("\t")[2];
	g.config = unescapeP(lines[3].split("\t")[2]);
	g.compiler = unescapeP(lines[4].split("\t")[2]);
	g.key = lines[5].split("\t")[2];
	return g;
}

function modPathOf(file: string): string {
	return textOf(file).split("\n")[1].split("\t")[1];
}

function records(b: Built): EmittedRecord[] {
	const out: EmittedRecord[] = [];
	for (const f of b.files) out.push(probeEmitted(`${b.dir}/units`, modPathOf(f), guardOf(f)));
	return out;
}

function isNameChar(c: int32): boolean {
	return (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95;
}

// The mangled module name, read off the DatInit routine every module's text defines.
function moduleNameOf(code: string): string {
	const stop = code.indexOf("__DatInit000(void) {");
	if (stop <= 0) return "";
	let start = stop;
	while (start > 0 && isNameChar(code.charCodeAt(start - 1))) start -= 1;
	return code.substring(start, stop);
}

function checkStore(b: Built): string {
	if (!b.ok) return b.log;
	if (!(b.files.length > 0)) return "no emitted record was written";
	if (b.dispatch == "") return "no _dispatch.c was emitted";
	if (!(b.files.length == b.c.length)) return `${b.files.length} records for ${b.c.length} C files`;
	const recs = records(b);
	let immortal = false;
	for (const r of recs) {
		if (!(r.reason == "")) return `a record does not read back: ${r.reason}`;
		if (!(b.c.includes(r.code))) return "a record's text is no module's C file byte for byte";
		const name = moduleNameOf(r.code);
		if (!(b.dispatch.includes(`void ${name}__DatInit000(void);`) == r.hasDatInit)) return `${name}: hasDatInit ${r.hasDatInit} against the dispatcher`;
		const entry = name.endsWith("main");
		if (!(b.dispatch.includes(`void ${name}__Init000(void);`) == (r.hasInit || entry))) return `${name}: hasInit ${r.hasInit} against the dispatcher`;
		if (!(b.dispatch.includes(`void ${name}__Deinit000(void);`) == r.hasDeinit)) return `${name}: hasDeinit ${r.hasDeinit} against the dispatcher`;
		if (r.immortalizes) immortal = true;
	}
	if (!(b.dispatch.includes("msFreeImmortals();") == immortal)) return `immortalizes ${immortal} against the dispatcher`;
	if (!(recs.some((r: EmittedRecord): boolean => r.hasInit) && recs.some((r: EmittedRecord): boolean => r.hasDatInit))) return "the flags are not all false";
	return "";
}

test "after a write build every module has a record equal to its C file, with the flags the dispatcher used" {
	const why = checkStore(build("write", "write", false));
	assert why == "", why;
}

test "a record written in rw mode is the same" {
	const why = checkStore(build("rw", "rw", false));
	assert why == "", why;
}

function readsOfModule(b: Built, suffix: string): string {
	for (const f of b.files) if (modPathOf(f).endsWith(suffix)) return probeEmitted(`${b.dir}/units`, modPathOf(f), guardOf(f)).reads.join("\n");
	return "";
}

test "a record built without the oracle holds the emission reads and says they were recorded" {
	const plain = build("reads", "write", false);
	assert checkStore(plain) == "", checkStore(plain);
	const recs = records(plain);
	for (const r of recs) {
		assert r.readsRecorded, "a record does not say its reads were recorded";
		assert r.reads.some((row: string): boolean => row.startsWith("config\t")), "a record holds no config read";
		for (const row of r.reads) assert row.split("\t").length == 3, `a read has not three columns: ${row}`;
	}
	assert recs.some((r: EmittedRecord): boolean => r.reads.some((row: string): boolean => row.startsWith("sym\t"))), "no record holds a read of another module's symbol";
	const lib = readsOfModule(plain, "/lib.ms");
	assert lib != "", "the library's record holds no read";
	const again = build("reads", "write", false);
	assert readsOfModule(again, "/lib.ms") == lib, "a second build records other reads for the same module";
	const rw = build("reads", "rw", false);
	assert readsOfModule(rw, "/lib.ms").split("\n").some((row: string): boolean => row.startsWith("config\t")), "a rw build records no config read";
}

test "a record carries its emission reads, flags, key and text through the store unchanged" {
	const dir = `${root}/out/emittedStore/roundTrip`;
	removeAll(dir);
	const m = new EmittedToWrite();
	m.modPath = "/x/lib.ms";
	m.key = "0123456789abcdef0123456789abcdef";
	m.rawSource = "export const a = 1;\n";
	m.code = "int a;\n\tx\u00e9\n";
	m.hasInit = true;
	m.immortalizes = true;
	m.reads = ["alive\tspare.1\t0", "names\troots\ta|b c"];
	m.readsRecorded = true;
	const line = writeEmittedRecords(dir, [m], "cfg|1", "stamp");
	assert line.startsWith("emitted records written: 1 modules"), line;
	const g = new LoweredGuard();
	g.source = loweredSourceDigest(m.rawSource);
	g.config = "cfg|1";
	g.compiler = "stamp";
	g.key = m.key;
	const r = probeEmitted(dir, m.modPath, g);
	assert r.reason == "", r.reason;
	assert r.code == m.code && r.inlineUnit == m.key, "text or unit key changed";
	assert !r.hasDatInit && r.hasInit && !r.hasDeinit && r.immortalizes, "flags changed";
	assert r.readsRecorded && r.reads.join("|") == m.reads.join("|"), `reads changed: ${r.reads.join("|")}`;
}

test "a cut-short record, an altered one and one of another compiler, config, source or key are counted misses with a reason" {
	const b = build("refuse", "write", false);
	assert checkStore(b) == "", checkStore(b);
	const units = `${b.dir}/units`;
	const file = b.files[0];
	const modPath = modPathOf(file);
	const good = guardOf(file);
	const text = textOf(file);
	const tally = new EmittedTally();
	assert readEmitted(units, modPath, good, tally).reason == "", "the record does not read back before it is damaged";

	const other = guardOf(file);
	other.compiler = `${good.compiler}x`;
	assert readEmitted(units, modPath, other, tally).reason == "compiler", "a record of another compiler stamp was not refused as such";
	const config = guardOf(file);
	config.config = `${good.config}x`;
	assert readEmitted(units, modPath, config, tally).reason == "config", "a record of another config was not refused as such";
	const source = guardOf(file);
	source.source = `${good.source}x`;
	assert readEmitted(units, modPath, source, tally).reason == "module source", "a record of another source was not refused as such";
	const key = guardOf(file);
	key.key = `${good.key}x`;
	assert readEmitted(units, modPath, key, tally).reason == "key", "a record of another key was not refused as such";

	const body = text.indexOf("\nT\t");
	for (const cut of [text.length >> 1, body + 2, body - 5, 3]) {
		writeFile(file, text.substring(0, cut));
		const r = readEmitted(units, modPath, good, tally);
		assert r.reason != "" && r.code == "", `a record cut at ${cut} of ${text.length} was read back`;
	}
	writeFile(file, `${text.substring(0, text.length - 2)}~\n`);
	assert readEmitted(units, modPath, good, tally).reason == "payload checksum", "a record with an altered text was not refused by its payload checksum";
	writeFile(file, text);
	assert readEmitted(units, modPath, good, tally).reason == "", "the restored record does not read back";

	assert tally.hits == 2, `${tally.hits} hits counted`;
	assert (tally.misses.get("payload checksum") ?? 0) >= 5, `payload checksum misses counted: ${tally.misses.get("payload checksum") ?? 0}`;
	assert tally.misses.get("compiler") == 1 && tally.misses.get("config") == 1 && tally.misses.get("module source") == 1 && tally.misses.get("key") == 1, "the other misses are not each counted once";
}
