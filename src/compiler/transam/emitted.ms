import { env } from "std/process";
import { ensureDir, readFile, exists } from "std/fs";
import { escapeP, unescapeP } from "../../checker/rowCodec";
import { LoweredGuard, loweredTextId, loweredSourceDigest, stageTStem, publishUnitFile } from "./lowered";
import { flowStart, flowStop, flowTally } from "../flows";

// A module's emitted C beside its lowered unit: the text, its digest, the four init flags the dispatcher reads, the unit key it was emitted from and the emission reads that text took.
// Stored and read back only; nothing loads it as a hit yet. The inline bodies other modules copy stay in the unit of the same key, which a later reader decodes on demand.
const EMITTED_MAGIC = "MSE1";

// "" writes nothing; any other value writes a record per module after C emission, beside the units of MSC_LOWER_UNITS in rw or write mode.
export function emittedMode(): string {
	return env.get("MSC_LOWER_EMITTED") == "1" ? "write" : "";
}

export class EmittedToWrite {
	modPath: string = "";
	key: string = "";
	rawSource: string = "";
	code: string = "";
	hasDatInit: boolean = false;
	hasInit: boolean = false;
	hasDeinit: boolean = false;
	immortalizes: boolean = false;
	reads: string[] = [];
	readsRecorded: boolean = false;
}

export class EmittedRecord {
	reason: string = "";
	code: string = "";
	textId: string = "";
	hasDatInit: boolean = false;
	hasInit: boolean = false;
	hasDeinit: boolean = false;
	immortalizes: boolean = false;
	inlineUnit: string = "";
	readsRecorded: boolean = false;
	readsId: string = "";
	reads: string[] = [];
}

// Every record that was read and every reason one was refused, so a miss is counted with its cause.
export class EmittedTally {
	hits: int32 = 0;
	misses: HashMap<string, int32> = new HashMap<string, int32>();
}

function emittedFile(dir: string, modPath: string, key: string): string {
	return `${stageTStem(dir, modPath, key)}.e`;
}

function flag(on: boolean): string {
	return on ? "1" : "0";
}

function readsText(reads: string[]): string {
	return reads.join("\n");
}

function headerLines(modPath: string, guard: LoweredGuard): string[] {
	return [EMITTED_MAGIC, `K\t${escapeP(modPath)}`, `G\tsource\t${guard.source}`, `G\tconfig\t${escapeP(guard.config)}`, `G\tcompiler\t${escapeP(guard.compiler)}`, `G\tkey\t${guard.key}`];
}

function encodeRecord(m: EmittedToWrite, guard: LoweredGuard): string {
	const lines = headerLines(m.modPath, guard);
	lines.push(`F\t${flag(m.hasDatInit)}${flag(m.hasInit)}${flag(m.hasDeinit)}${flag(m.immortalizes)}`);
	lines.push(`U\t${m.key}`);
	lines.push(`P\t${flag(m.readsRecorded)}\t${loweredTextId(readsText(m.reads))}\t${m.reads.length}`);
	for (const row of m.reads) {
		const cols = row.split("\t");
		if (cols.length != 3) throw new Error(`internal: an emission read of ${m.modPath} has ${cols.length} columns, not 3`);
		lines.push(`R\t${escapeP(cols[0])}\t${escapeP(cols[1])}\t${escapeP(cols[2])}`);
	}
	lines.push(`T\t${loweredTextId(m.code)}`);
	return `${lines.join("\n")}\n${m.code}`;
}

export function writeEmittedRecords(dir: string, mods: EmittedToWrite[], config: string, compiler: string): string {
	const made = ensureDir(dir);
	if (!made.ok) throw new Error(`internal: the lowered unit directory ${dir} cannot be made`);
	const stamp = flowStart();
	const t0 = performance.now();
	let bytes = 0;
	for (const m of mods) {
		const guard = new LoweredGuard();
		guard.source = loweredSourceDigest(m.rawSource);
		guard.config = config;
		guard.compiler = compiler;
		guard.key = m.key;
		const text = encodeRecord(m, guard);
		publishUnitFile(emittedFile(dir, m.modPath, m.key), m.modPath, text);
		bytes += text.length;
	}
	flowStop("emitted.write", stamp);
	flowTally("emitted.bytes", bytes);
	flowTally("emitted.records", mods.length);
	return `emitted records written: ${mods.length} modules, ${bytes} bytes, ${Math.round(performance.now() - t0)}ms`;
}

function flagsOf(text: string, rec: EmittedRecord): boolean {
	if (text.length != 4) return false;
	for (let i = 0; i < 4; i += 1) if (text.charAt(i) != "0" && text.charAt(i) != "1") return false;
	rec.hasDatInit = text.charAt(0) == "1";
	rec.hasInit = text.charAt(1) == "1";
	rec.hasDeinit = text.charAt(2) == "1";
	rec.immortalizes = text.charAt(3) == "1";
	return true;
}

// A record that is missing, written for another compiler or config, cut short or altered is a reason to emit the module again, never an error.
export function probeEmitted(dir: string, modPath: string, expected: LoweredGuard): EmittedRecord {
	const rec = new EmittedRecord();
	const file = emittedFile(dir, modPath, expected.key);
	if (!exists(file)) {
		rec.reason = "no record";
		return rec;
	}
	const read = readFile(file);
	if (!read.ok) {
		rec.reason = "unreadable";
		return rec;
	}
	const text = read.value;
	const want = headerLines(modPath, expected);
	const which = ["format", "module path", "module source", "config", "compiler", "key"];
	let at = 0;
	for (let k = 0; k < want.length; k += 1) {
		const stop = text.indexOf("\n", at);
		const line = stop < 0 ? text.substring(at) : text.substring(at, stop);
		if (line != want[k]) {
			rec.reason = k == 0 && !line.startsWith("MSE") ? "format" : stop < 0 ? "torn" : which[k];
			return rec;
		}
		if (stop < 0) {
			rec.reason = "torn";
			return rec;
		}
		at = stop + 1;
	}
	let sum = "";
	let rows: int32 = 0;
	let flagsSeen = false;
	let inlineSeen = false;
	let readsSeen = false;
	while (at < text.length) {
		const stop = text.indexOf("\n", at);
		if (stop < 0) break;
		const line = text.substring(at, stop);
		at = stop + 1;
		const cols = line.split("\t");
		if (cols[0] == "F" && cols.length == 2 && !flagsSeen) {
			if (!flagsOf(cols[1], rec)) {
				rec.reason = "torn";
				return rec;
			}
			flagsSeen = true;
		} else if (cols[0] == "U" && cols.length == 2 && !inlineSeen) {
			rec.inlineUnit = cols[1];
			inlineSeen = true;
		} else if (cols[0] == "P" && cols.length == 4 && !readsSeen) {
			rec.readsRecorded = cols[1] == "1";
			rec.readsId = cols[2];
			rows = parseInt(cols[3]) as int32;
			readsSeen = true;
		} else if (cols[0] == "R" && cols.length == 4) {
			rec.reads.push(`${unescapeP(cols[1])}\t${unescapeP(cols[2])}\t${unescapeP(cols[3])}`);
		} else if (cols[0] == "T" && cols.length == 2) {
			sum = cols[1];
			break;
		} else {
			rec.reason = "torn";
			return rec;
		}
	}
	if (!flagsSeen || !inlineSeen || !readsSeen || sum == "" || rec.reads.length != rows || loweredTextId(readsText(rec.reads)) != rec.readsId) {
		rec.reason = "torn";
		return rec;
	}
	rec.code = text.substring(at);
	rec.textId = sum;
	if (loweredTextId(rec.code) != sum) {
		rec.reason = "torn";
		rec.code = "";
	}
	return rec;
}

// The one way a record is read: a refusal is counted under its reason.
export function readEmitted(dir: string, modPath: string, expected: LoweredGuard, tally: EmittedTally): EmittedRecord {
	const rec = probeEmitted(dir, modPath, expected);
	if (rec.reason == "") tally.hits += 1;
	else tally.misses.set(rec.reason, (tally.misses.get(rec.reason) ?? 0) + 1);
	return rec;
}
