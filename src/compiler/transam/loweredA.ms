import { env } from "std/process";
import { ensureDir, readFile, exists } from "std/fs";
import { Node } from "../../ast/node";
import { CheckerContext } from "../../checker/context";
import { escapeP, unescapeP } from "../../checker/rowCodec";
import { LoweredHomes, LoweredGuard, encodeLowered, decodeLowered, loweredTextId, loweredSourceDigest, stageTStem, publishUnitFile } from "./lowered";
import { loweredTreeText, lowerOracleOn } from "./lowerReads";

// Stage A: a module's tree after analysis and the raise pass after it, with every read of another module's fact that produced it and the value read, beside the stage-T unit of the same key.
const LOWERED_A_MAGIC = "MSLA1";

// "" writes nothing, "write" writes the units, "check" also reads each back and compares it with the tree and reads that were written.
export function loweredAMode(): string {
	const check = env.get("MSC_LOWER_A_ROUNDTRIP") == "1";
	if (env.get("MSC_LOWER_A") != "1" && !check) return "";
	if (!lowerOracleOn()) throw new Error("internal: MSC_LOWER_A and MSC_LOWER_A_ROUNDTRIP need MSC_LOWER_READS, because only the oracle records the reads of analysis");
	return check ? "check" : "write";
}

export class LoweredAToWrite {
	modPath: string = "";
	key: string = "";
	tree: Node = null as unknown as Node;
	ctx: CheckerContext = null as unknown as CheckerContext;
	rawSource: string = "";
	reads: string[] = [];
	readsB: string[] = [];
}

export class AProbe {
	reason: string = "";
	reads: string[] = [];
	readsB: string[] = [];
	body: string = "";
}

function loweredAFile(dir: string, modPath: string, key: string): string {
	return `${stageTStem(dir, modPath, key)}.a`;
}

function readRow(row: string): string {
	const first = row.indexOf("\t");
	const last = row.lastIndexOf("\t");
	return `${escapeP(row.substring(0, first))}\t${escapeP(row.substring(first + 1, last))}\t${escapeP(row.substring(last + 1))}`;
}

function unreadRow(cols: string[]): string {
	return `${unescapeP(cols[0])}\t${unescapeP(cols[1])}\t${unescapeP(cols[2])}`;
}

function headerLines(modPath: string, guard: LoweredGuard): string[] {
	return [LOWERED_A_MAGIC, `K\t${escapeP(modPath)}`, `G\tsource\t${guard.source}`, `G\tconfig\t${escapeP(guard.config)}`, `G\tcompiler\t${escapeP(guard.compiler)}`, `G\tkey\t${guard.key}`];
}

function encodeUnit(m: LoweredAToWrite, guard: LoweredGuard, body: string): string {
	const lines = headerLines(m.modPath, guard);
	for (const row of m.reads) lines.push(`R\t${readRow(row)}`);
	for (const row of m.readsB) lines.push(`Q\t${readRow(row)}`);
	lines.push(`B\t${loweredTextId(body)}`);
	return `${lines.join("\n")}\n${body}`;
}

// A file that is missing, written for other inputs, cut short or altered is a reason to build the module again, never an error.
export function probeLoweredA(dir: string, modPath: string, expected: LoweredGuard): AProbe {
	const probe = new AProbe();
	const file = loweredAFile(dir, modPath, expected.key);
	if (!exists(file)) {
		probe.reason = "no unit";
		return probe;
	}
	const read = readFile(file);
	if (!read.ok) {
		probe.reason = "unreadable";
		return probe;
	}
	const text = read.value;
	const want = headerLines(modPath, expected);
	const which = ["format", "module path", "module source", "config", "compiler", "key"];
	let at = 0;
	for (let k = 0; k < want.length; k += 1) {
		const stop = text.indexOf("\n", at);
		const line = stop < 0 ? text.substring(at) : text.substring(at, stop);
		if (line != want[k]) {
			probe.reason = k == 0 && !line.startsWith("MSLA") ? "format" : which[k];
			return probe;
		}
		if (stop < 0) {
			probe.reason = "torn";
			return probe;
		}
		at = stop + 1;
	}
	let sum = "";
	while (at < text.length) {
		const stop = text.indexOf("\n", at);
		if (stop < 0) break;
		const line = text.substring(at, stop);
		at = stop + 1;
		if (line.startsWith("R\t") || line.startsWith("Q\t")) {
			const cols = line.substring(2).split("\t");
			if (cols.length != 3) {
				probe.reason = "torn";
				return probe;
			}
			if (line.startsWith("R\t")) probe.reads.push(unreadRow(cols));
			else probe.readsB.push(unreadRow(cols));
		} else if (line.startsWith("B\t")) {
			sum = line.substring(2);
			break;
		} else {
			probe.reason = "torn";
			return probe;
		}
	}
	probe.body = text.substring(at);
	if (sum == "" || loweredTextId(probe.body) != sum) {
		probe.reason = "torn";
		probe.body = "";
	}
	return probe;
}

function firstDifference(a: string, b: string): string {
	const x = a.split("\n");
	const y = b.split("\n");
	for (let i = 0; i < x.length && i < y.length; i += 1) {
		if (x[i] != y[i]) return `line ${i + 1}: written '${x[i]}', read '${y[i]}'`;
	}
	return `written ${x.length} lines, read ${y.length}`;
}

function sameRows(what: string, written: string[], read: string[]): string {
	if (written.length != read.length) return `${what}: written ${written.length} rows, read ${read.length}`;
	for (let i = 0; i < written.length; i += 1) if (written[i] != read[i]) return `${what}: row ${i + 1} written '${written[i]}', read '${read[i]}'`;
	return "";
}

export function writeLoweredAUnits(dir: string, mods: LoweredAToWrite[], config: string, compiler: string, check: boolean): string {
	const made = ensureDir(dir);
	if (!made.ok) throw new Error(`internal: the lowered unit directory ${dir} cannot be made`);
	const reg = new LoweredHomes();
	let bytes = 0;
	const t0 = performance.now();
	const guards: LoweredGuard[] = [];
	for (const m of mods) {
		const guard = new LoweredGuard();
		guard.source = loweredSourceDigest(m.rawSource);
		guard.config = config;
		guard.compiler = compiler;
		guard.key = m.key;
		guards.push(guard);
		const text = encodeUnit(m, guard, encodeLowered(m.modPath, m.tree, m.ctx, reg));
		publishUnitFile(loweredAFile(dir, m.modPath, m.key), m.modPath, text);
		bytes += text.length;
	}
	const t1 = performance.now();
	if (check) {
		for (let i = 0; i < mods.length; i += 1) {
			const m = mods[i];
			const probe = probeLoweredA(dir, m.modPath, guards[i]);
			if (probe.reason != "") throw new Error(`internal: stage-A unit of ${m.modPath} does not read back: ${probe.reason}`);
			let why = sameRows("reads", m.reads, probe.reads);
			if (why == "") why = sameRows("phase B reads", m.readsB, probe.readsB);
			if (why == "") {
				let back: Node;
				try {
					back = decodeLowered(probe.body, m.modPath, m.ctx, reg);
				} catch (e) {
					throw new Error(`internal: stage-A unit of ${m.modPath} does not read back: ${(e as Error).message}`);
				}
				const written = loweredTreeText(m.tree);
				const read = loweredTreeText(back);
				if (written != read) why = `tree: ${firstDifference(written, read)}`;
			}
			if (why != "") throw new Error(`internal: stage-A unit of ${m.modPath} does not read back: ${why}`);
		}
	}
	return `lowered A units written: ${mods.length} modules, ${bytes} bytes, encode and write ${Math.round(t1 - t0)}ms${check ? `, round trip checked ${Math.round(performance.now() - t1)}ms` : ""}`;
}
