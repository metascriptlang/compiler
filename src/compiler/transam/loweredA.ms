import { env } from "std/process";
import { ensureDir, readFile, exists } from "std/fs";
import { Node } from "../../ast/node";
import { forEachChild } from "../../ast/visitor";
import { CheckerContext } from "../../checker/context";
import { escapeP, unescapeP } from "../../checker/rowCodec";
import { buildModuleNameRoots, rootedModuleKey } from "../../codegen/c/names";
import { LoweredHomes, LoweredGuard, LoweredRefs, encodeLowered, decodeLowered, loweredTextId, loweredSourceDigest, stageTStem, publishUnitFile } from "./lowered";
import { loweredTreeText } from "./lowerReads";

// Stage A: a module's tree after analysis and the raise pass after it, with every read of another module's fact that produced it and the value read, beside the stage-T unit of the same key.
// What another module owns is named, never copied; a header row per owner pins the unit of that owner a claim's position was taken from.
const LOWERED_A_MAGIC = "MSLA3";
const LOWERED_R_MAGIC = "MSLR1";
// The passes that run after the unit is written: the alive walk and the preparation of each module for emission.
export const LATE_FACT_KINDS = ["reach", "claims"];
const LIVE_OWNER = "-";

// "" writes nothing, "write" writes the units, "check" also reads each back and compares it with the tree and reads that were written.
export function loweredAMode(): string {
	const check = env.get("MSC_LOWER_A_ROUNDTRIP") == "1";
	if (env.get("MSC_LOWER_A") != "1" && !check) return "";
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
	facts: string[][] = [];
}

export class AProbe {
	reason: string = "";
	owners: string[][] = [];
	reads: string[] = [];
	readsB: string[] = [];
	facts: string[][] = [];
	body: string = "";
}

export class LoweredALate {
	modPath: string = "";
	key: string = "";
	facts: string[][] = [];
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

function ownerRows(refs: LoweredRefs, reg: LoweredHomes): string[][] {
	const roots = buildModuleNameRoots();
	const rows: string[][] = [];
	for (const owner of refs.claimed) rows.push([owner, reg.unitIds.get(owner) ?? "?", rootedModuleKey(roots, owner)]);
	for (const owner of refs.keyed) rows.push([owner, LIVE_OWNER, rootedModuleKey(roots, owner)]);
	return rows;
}

// A list of rows per pass, the pass first: `F kind count` and then one `f row` line for each row.
function factLines(facts: string[][]): string[] {
	const lines: string[] = [];
	for (const list of facts) {
		lines.push(`F\t${list[0]}\t${list.length - 1}`);
		for (let i = 1; i < list.length; i += 1) lines.push(`f\t${escapeP(list[i])}`);
	}
	return lines;
}

// Reads the lines `factLines` wrote; "" when they are whole, else why not.
function readFactLine(line: string, into: string[][], left: int32[]): string {
	if (line.startsWith("F\t")) {
		const cols = line.substring(2).split("\t");
		if (cols.length != 2 || left[0] != 0) return "torn";
		into.push([cols[0]]);
		left[0] = parseInt(cols[1]) as int32;
		return "";
	}
	if (left[0] <= 0) return "torn";
	into[into.length - 1].push(unescapeP(line.substring(2)));
	left[0] -= 1;
	return "";
}

function encodeUnit(m: LoweredAToWrite, guard: LoweredGuard, owners: string[][], body: string, id: string): string {
	const lines = headerLines(m.modPath, guard);
	for (const o of owners) lines.push(`S\t${escapeP(o[0])}\t${o[1]}\t${escapeP(o[2])}`);
	for (const row of m.reads) lines.push(`R\t${readRow(row)}`);
	for (const row of m.readsB) lines.push(`Q\t${readRow(row)}`);
	for (const line of factLines(m.facts)) lines.push(line);
	lines.push(`B\t${id}`);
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
	const owing: int32[] = [0];
	while (at < text.length) {
		const stop = text.indexOf("\n", at);
		if (stop < 0) break;
		const line = text.substring(at, stop);
		at = stop + 1;
		if (line.startsWith("S\t")) {
			const cols = line.substring(2).split("\t");
			if (cols.length != 3) {
				probe.reason = "torn";
				return probe;
			}
			probe.owners.push([unescapeP(cols[0]), cols[1], unescapeP(cols[2])]);
		} else if (line.startsWith("R\t") || line.startsWith("Q\t")) {
			const cols = line.substring(2).split("\t");
			if (cols.length != 3) {
				probe.reason = "torn";
				return probe;
			}
			if (line.startsWith("R\t")) probe.reads.push(unreadRow(cols));
			else probe.readsB.push(unreadRow(cols));
		} else if (line.startsWith("F\t") || line.startsWith("f\t")) {
			const why = readFactLine(line, probe.facts, owing);
			if (why != "") {
				probe.reason = why;
				return probe;
			}
		} else if (line.startsWith("B\t")) {
			if (owing[0] != 0) {
				probe.reason = "torn";
				return probe;
			}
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

function isNumber(text: string): boolean {
	if (text == "") return false;
	for (let i = 0; i < text.length; i += 1) if (text.charCodeAt(i) < 48 || text.charCodeAt(i) > 57) return false;
	return true;
}

function ownerOfName(name: string, owners: string[][]): string {
	if (name.startsWith("@")) return name.substring(1, name.lastIndexOf("#"));
	let key = name;
	while (key.lastIndexOf("#") > 0 && isNumber(key.substring(key.lastIndexOf("#") + 1))) key = key.substring(0, key.lastIndexOf("#"));
	for (const o of owners) if (key.endsWith(`.${o[2]}`)) return o[0];
	return "a module it does not list";
}

export function decodeLoweredA(probe: AProbe, modPath: string, ctx: CheckerContext, reg: LoweredHomes): Node {
	for (const o of probe.owners) {
		if (o[1] == LIVE_OWNER) continue;
		const held = reg.unitIds.get(o[0]);
		if (held != o[1]) throw new Error(`internal: stage-A unit of ${modPath} refers to claims of ${o[0]} taken from its unit ${o[1].substring(0, 8)}, which this build does not have${held == null ? "" : ` (it holds unit ${held.substring(0, 8)})`}`);
	}
	const refusal = (name: string): string => `internal: stage-A unit of ${modPath} refers to ${name} of ${ownerOfName(name, probe.owners)}, which this build does not have`;
	return decodeLowered(probe.body, modPath, ctx, reg, refusal);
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

function sameFacts(written: string[][], read: string[][]): string {
	if (written.length != read.length) return `rows: written ${written.length} passes, read ${read.length}`;
	for (let k = 0; k < written.length; k += 1) {
		if (written[k][0] != read[k][0]) return `rows: pass ${k + 1} written '${written[k][0]}', read '${read[k][0]}'`;
		const why = sameRows(`${written[k][0]} rows`, written[k].slice(1), read[k].slice(1));
		if (why != "") return why;
	}
	return "";
}

function sameOwners(written: string[][], read: string[][]): string {
	return sameRows("owners", written.map((o: string[]): string => o.join("\t")), read.map((o: string[]): string => o.join("\t")));
}

function preorder(n: Node, into: Node[]): void {
	into.push(n);
	forEachChild(n, (c: Node): void => preorder(c, into));
}

// The text of a tree names a symbol by its key, which two symbols can share, so the read tree must hold the very symbols and types the written one did.
function sameBindings(written: Node, read: Node): string {
	const a: Node[] = [];
	const b: Node[] = [];
	preorder(written, a);
	preorder(read, b);
	if (a.length != b.length) return `${a.length} nodes written, ${b.length} read`;
	for (let i = 0; i < a.length; i += 1) {
		if (a[i].resolvedSym != b[i].resolvedSym) return `node ${i} (${a[i].kind.toString()}): another symbol read back for '${a[i].resolvedSym == null ? "-" : a[i].resolvedSym!.name}'`;
		if (a[i].nodeType != b[i].nodeType) return `node ${i} (${a[i].kind.toString()}): another type read back`;
		const ps = a[i].paramSyms;
		const qs = b[i].paramSyms;
		if ((ps == null) != (qs == null)) return `node ${i} (${a[i].kind.toString()}): parameter symbols written and not read, or the reverse`;
		if (ps != null && qs != null) {
			if (ps.length != qs.length) return `node ${i} (${a[i].kind.toString()}): ${ps.length} parameter symbols written, ${qs.length} read`;
			for (let k = 0; k < ps.length; k += 1) if (ps[k] != qs[k]) return `node ${i} (${a[i].kind.toString()}): another parameter symbol ${k} read back`;
		}
	}
	return "";
}

export function writeLoweredAUnits(dir: string, mods: LoweredAToWrite[], config: string, compiler: string, check: boolean): string {
	const made = ensureDir(dir);
	if (!made.ok) throw new Error(`internal: the lowered unit directory ${dir} cannot be made`);
	const reg = new LoweredHomes();
	let bytes = 0;
	const t0 = performance.now();
	const guards: LoweredGuard[] = [];
	const owned: string[][][] = [];
	for (const m of mods) {
		const guard = new LoweredGuard();
		guard.source = loweredSourceDigest(m.rawSource);
		guard.config = config;
		guard.compiler = compiler;
		guard.key = m.key;
		guards.push(guard);
		const refs = new LoweredRefs();
		const body = encodeLowered(m.modPath, m.tree, m.ctx, reg, null, null, null, refs);
		const owners = ownerRows(refs, reg);
		owned.push(owners);
		const id = loweredTextId(body);
		reg.unitIds.set(m.modPath, id);
		const text = encodeUnit(m, guard, owners, body, id);
		publishUnitFile(loweredAFile(dir, m.modPath, m.key), m.modPath, text);
		bytes += text.length;
	}
	const t1 = performance.now();
	if (check) {
		for (let i = 0; i < mods.length; i += 1) {
			const m = mods[i];
			const probe = probeLoweredA(dir, m.modPath, guards[i]);
			if (probe.reason != "") throw new Error(`internal: stage-A unit of ${m.modPath} does not read back: ${probe.reason}`);
			let why = sameOwners(owned[i], probe.owners);
			if (why == "") why = sameRows("reads", m.reads, probe.reads);
			if (why == "") why = sameRows("phase B reads", m.readsB, probe.readsB);
			if (why == "") why = sameFacts(m.facts, probe.facts);
			if (why == "") {
				let back: Node;
				try {
					back = decodeLoweredA(probe, m.modPath, m.ctx, reg);
				} catch (e) {
					throw new Error(`internal: stage-A unit of ${m.modPath} does not read back: ${(e as Error).message}`);
				}
				const written = loweredTreeText(m.tree);
				const read = loweredTreeText(back);
				if (written != read) why = `tree: ${firstDifference(written, read)}`;
				else why = sameBindings(m.tree, back);
			}
			if (why != "") throw new Error(`internal: stage-A unit of ${m.modPath} does not read back: ${why}`);
		}
	}
	return `lowered A units written: ${mods.length} modules, ${bytes} bytes, encode and write ${Math.round(t1 - t0)}ms${check ? `, round trip checked ${Math.round(performance.now() - t1)}ms` : ""}`;
}

function loweredLateFile(dir: string, modPath: string, key: string): string {
	return `${stageTStem(dir, modPath, key)}.ar`;
}

function lateHeader(modPath: string, key: string): string[] {
	return [LOWERED_R_MAGIC, `K\t${escapeP(modPath)}`, `G\tkey\t${key}`];
}

// The rows of the passes that run after the stage-A unit is written, beside it under the same key; "" when whole, else why not.
export function probeLoweredALate(dir: string, modPath: string, key: string, into: string[][]): string {
	const file = loweredLateFile(dir, modPath, key);
	if (!exists(file)) return "no late rows";
	const read = readFile(file);
	if (!read.ok) return "unreadable";
	const lines = read.value.split("\n");
	const want = lateHeader(modPath, key);
	for (let k = 0; k < want.length; k += 1) if (lines[k] != want[k]) return "header";
	const owing: int32[] = [0];
	let sum = "";
	for (let k = want.length; k < lines.length; k += 1) {
		const line = lines[k];
		if (line == "") continue;
		if (line.startsWith("E\t")) {
			sum = line.substring(2);
			break;
		}
		const why = readFactLine(line, into, owing);
		if (why != "") return why;
	}
	if (owing[0] != 0 || sum != loweredTextId(factLines(into).join("\n"))) return "torn";
	return "";
}

export function writeLoweredALate(dir: string, mods: LoweredALate[], check: boolean): string {
	let bytes = 0;
	for (const m of mods) {
		const lines = lateHeader(m.modPath, m.key);
		const body = factLines(m.facts);
		for (const line of body) lines.push(line);
		lines.push(`E\t${loweredTextId(body.join("\n"))}`);
		const text = `${lines.join("\n")}\n`;
		publishUnitFile(loweredLateFile(dir, m.modPath, m.key), m.modPath, text);
		bytes += text.length;
		if (check) {
			const back: string[][] = [];
			const why = probeLoweredALate(dir, m.modPath, m.key, back);
			if (why != "") throw new Error(`internal: the late rows of ${m.modPath} do not read back: ${why}`);
			const different = sameFacts(m.facts, back);
			if (different != "") throw new Error(`internal: the late rows of ${m.modPath} do not read back: ${different}`);
		}
	}
	return `lowered A late rows written: ${mods.length} modules, ${bytes} bytes`;
}
