import { env } from "std/process";
import { ensureDir, readFile, exists } from "std/fs";
import { Node } from "../../ast/node";
import { CheckerContext } from "../../checker/context";
import { escapeP, unescapeP } from "../../checker/rowCodec";
import { checkedRowPayload } from "../../checker/stdUnit";
import { buildModuleNameRoots, rootedModuleKey } from "../../codegen/c/names";
import { LoweredHomes, LoweredGuard, LoweredRefs, LoweredPub, OpenUnit, encodeLowered, decodeLowered, loweredTextId, loweredSourceDigest, stageTStem, publishUnitFile, unitModuleKey, openFullUnit, unresolvedNames, linkOpenUnit, settleOpenUnit, openUnitTypes, openUnitPub } from "./lowered";
import { wellKnownTypes } from "../../checker/types";
import { loweredTreeText, lowerDigest, lowerReadsOf, settledRead, producedFactsOf } from "./lowerReads";

// Stage A: a module's tree after analysis and the raise pass after it, with every read of another module's fact that produced it and the value read, beside the stage-T unit of the same key.
// What another module owns is named, never copied; a header row per owner pins the unit of that owner a claim's position was taken from, and a row per item names the identity it had.
// The body is a full unit: it carries what the head, the tail and the analysis of the module registered, so that it can be read beside modules analysed again.
const LOWERED_A_MAGIC = "MSLA5";
const LOWERED_R_MAGIC = "MSLR1";
// The passes that run after the unit is written: the alive walk and the preparation of each module for emission.
export const LATE_FACT_KINDS = ["reach", "claims"];
const LIVE_OWNER = "-";

// "" writes nothing, "write" writes the units, "check" also reads each back and compares it with the tree and reads that were written.
export function loweredAMode(): string {
	const check = env.get("MSC_LOWER_A_ROUNDTRIP") == "1";
	if (env.get("MSC_LOWER_A") != "1" && !check && !loweredAProbeOn()) return "";
	return check ? "check" : "write";
}

// Whether the build decides, before it analyses, which modules a stored unit of the same key would stand in for, and prints the count.
export function loweredAProbeOn(): boolean {
	return env.get("MSC_LOWER_A_PROBE") == "1";
}

// Whether a module that decision called green is analysed anyway and its tree compared with the stored one.
export function loweredAProbeVerifyOn(): boolean {
	return env.get("MSC_LOWER_A_PROBE_VERIFY") == "1";
}

// Whether a build that takes the reads of a module again finds them as its previous unit of the same key stored them, and the tree and rows that follow from them the same.
export function loweredACeilingOn(): boolean {
	return env.get("MSC_LOWER_A_CEILING") == "1";
}

// The kinds of read that name a callee's body, which a settle that reads the callee's stored parts would not take.
const BODY_KINDS = ["writeBody", "lowered"];

export class ACeiling {
	green: int32 = 0;
	red: int32 = 0;
	bodiesOnlySame: int32 = 0;
	bodiesOnlyDiffer: int32 = 0;
	reasons: HashMap<string, int32> = new HashMap<string, int32>();
	listing: string[] = [];
	treeDiffers: string[] = [];
	rowsDiffer: string[] = [];
}

export class LoweredAToWrite {
	modPath: string = "";
	key: string = "";
	tree: Node = null as unknown as Node;
	ctx: CheckerContext = null as unknown as CheckerContext;
	rawSource: string = "";
	pub: LoweredPub = new LoweredPub();
	moves: string[] = [];
	published: string[] = [];
	reads: string[] = [];
	readsB: string[] = [];
	facts: string[][] = [];
}

export class AProbe {
	reason: string = "";
	owners: string[][] = [];
	items: string[][] = [];
	moves: string[] = [];
	published: string[] = [];
	reads: string[] = [];
	readsB: string[] = [];
	facts: string[][] = [];
	treeDigest: string = "";
	unitId: string = "";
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
	return [LOWERED_A_MAGIC, `K\t${escapeP(unitModuleKey(modPath))}`, `G\tsource\t${guard.source}`, `G\tconfig\t${escapeP(guard.config)}`, `G\tcompiler\t${escapeP(guard.compiler)}`, `G\tkey\t${guard.key}`];
}

function ownerRows(refs: LoweredRefs, reg: LoweredHomes): string[][] {
	const roots = buildModuleNameRoots();
	const rows: string[][] = [];
	for (const owner of refs.claimed) rows.push([owner, reg.unitIds.get(owner) ?? "?", owner]);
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

// The ids a body spells its symbols and types with follow the order of the build that wrote it, so the identity of a tree is the digest of its text by symbol and type keys.
function itemRows(refs: LoweredRefs): string[][] {
	const rows: string[][] = [];
	for (const it of refs.claimedItems) rows.push(["c", it[0], it[1]]);
	for (const it of refs.keyedItems) rows.push(["k", it[0], it[1]]);
	return rows;
}

function encodeUnit(m: LoweredAToWrite, guard: LoweredGuard, owners: string[][], items: string[][], body: string, id: string, treeDigest: string): string {
	const lines = headerLines(m.modPath, guard);
	lines.push(`T\t${treeDigest}`);
	for (const o of owners) lines.push(`S\t${escapeP(o[0])}\t${o[1]}\t${escapeP(o[2])}`);
	for (const it of items) lines.push(`I\t${it[0]}\t${escapeP(it[1])}\t${escapeP(it[2])}`);
	for (const row of m.reads) lines.push(`R\t${readRow(row)}`);
	for (const row of m.readsB) lines.push(`Q\t${readRow(row)}`);
	for (const row of m.published) lines.push(`P\t${readRow(row)}`);
	for (const row of m.moves) lines.push(`Y\t${readRow(row)}`);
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
	const text = checkedRowPayload(read.value);
	if (text == null) {
		probe.reason = "payload checksum";
		return probe;
	}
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
		} else if (line.startsWith("I\t")) {
			const cols = line.substring(2).split("\t");
			if (cols.length != 3) {
				probe.reason = "torn";
				return probe;
			}
			probe.items.push([cols[0], unescapeP(cols[1]), unescapeP(cols[2])]);
		} else if (line.startsWith("P\t") || line.startsWith("Y\t")) {
			const cols = line.substring(2).split("\t");
			if (cols.length != 3) {
				probe.reason = "torn";
				return probe;
			}
			if (line.startsWith("P\t")) probe.published.push(unreadRow(cols));
			else probe.moves.push(unreadRow(cols));
		} else if (line.startsWith("T\t")) {
			probe.treeDigest = line.substring(2);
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
	probe.unitId = sum;
	if (sum == "" || loweredTextId(probe.body) != sum) {
		probe.reason = "torn";
		probe.body = "";
	}
	return probe;
}

// The first read that is in one sorted list and not in the other, as the kind and key it names, and the two values when both lists read it.
function readDifference(stored: string[], now: string[]): string {
	let i = 0;
	let j = 0;
	while (i < stored.length || j < now.length) {
		if (i < stored.length && j < now.length && stored[i] == now[j]) {
			i += 1;
			j += 1;
			continue;
		}
		const a = i < stored.length ? stored[i].split("\t") : null;
		const b = j < now.length ? now[j].split("\t") : null;
		if (a != null && b != null && a[0] == b[0] && a[1] == b[1]) return `${a[0]} ${a[1]}: stored ${a[2]}, now ${b[2]}`;
		if (b == null || (a != null && stored[i] < now[j])) return `${a![0]} ${a![1]}: no longer read (stored ${a![2]})`;
		return `${b[0]} ${b[1]}: read now (${b[2]})`;
	}
	return "";
}

// The kinds of the reads that are in one list and not in the other.
function differingKinds(stored: string[], now: string[], prefix: string, into: HashSet<string>): void {
	const held = new HashSet<string>();
	for (const row of stored) held.add(row);
	const taken = new HashSet<string>();
	for (const row of now) {
		taken.add(row);
		if (!held.has(row)) into.add(prefix + row.substring(0, row.indexOf("\t")));
	}
	for (const row of stored) if (!taken.has(row)) into.add(prefix + row.substring(0, row.indexOf("\t")));
}

function noteCeiling(c: ACeiling, modPath: string, word: string, why: string): void {
	c.reasons.set(word, (c.reasons.get(word) ?? 0) + 1);
	if (word == "green") c.green += 1;
	else c.red += 1;
	c.listing.push(`analysed unit: ${word == "green" ? "green" : "red"} ${modPath}${why == "" ? "" : ` (${why})`}`);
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

// The names a unit refers to or claims, which one text has and the other lacks.
function namedRowsMoved(written: string, read: string): string {
	const names = (text: string): HashSet<string> => {
		const out = new HashSet<string>();
		for (const line of text.split("\n")) {
			const cols = line.split("\t");
			if (cols[0] == "L" && cols.length > 2) out.add(`L ${cols[2]}`);
			else if (cols[0] == "c") for (const col of cols) if (col.includes("#t")) out.add(`claim ${col}`);
		}
		return out;
	};
	const w = names(written);
	const r = names(read);
	const lost: string[] = [];
	const gained: string[] = [];
	for (const n of w) if (!r.has(n) && lost.length < 5) lost.push(n);
	for (const n of r) if (!w.has(n) && gained.length < 5) gained.push(n);
	return `only written: ${lost.join(" | ")}; only read: ${gained.join(" | ")}`;
}

// For each type this unit claims after being written again that it did not claim at first: whether it is a shared type, and the rows of that kind in both texts.
function claimedNow(open: OpenUnit, again: LoweredHomes, written: string, read: string): string {
	const known = wellKnownTypes();
	const out: string[] = [];
	const types = openUnitTypes(open);
	for (let i = 0; i < types.length && out.length < 2; i += 1) {
		const claim = again.typeClaims.get(types[i]);
		if (claim == null || !claim.includes(`#t`) || !claim.includes(open.modPath.substring(open.modPath.lastIndexOf("/")))) continue;
		if (!read.includes(`\t${claim.substring(1)}`) && !read.includes(claim)) continue;
		const kind = types[i].kind as number;
		const rows = (text: string): string => text.split("\n").filter((l: string): boolean => l.startsWith("T\t") && l.split("\t")[2] == `${kind}`).slice(0, 3).join(" // ");
		out.push(`${claim} kind ${kind} at ${i} known=${known.indexOf(types[i])} of ${known.length}; written rows: ${rows(written)}; read rows: ${rows(read)}`);
	}
	return out.join(" || ").substring(0, 1800);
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

// Run before the unit is written again, because the file of the same key is the one this build replaces.
function compareStored(c: ACeiling, dir: string, m: LoweredAToWrite, guard: LoweredGuard, treeDigest: string): void {
	const old = probeLoweredA(dir, m.modPath, guard);
	if (old.reason != "") {
		noteCeiling(c, m.modPath, "no unit", old.reason);
		return;
	}
	const kinds = new HashSet<string>();
	const stored = old.reads;
	const now = m.reads;
	differingKinds(stored, now, "", kinds);
	differingKinds(old.readsB, m.readsB, "B:", kinds);
	if (kinds.size > 0) {
		const list: string[] = [];
		for (const k of kinds) list.push(k);
		list.sort();
		const first = readDifference(stored, now);
		noteCeiling(c, m.modPath, list.join("+"), first != "" ? first : `phase B ${readDifference(old.readsB, m.readsB)}`);
		if (list.every((k: string): boolean => BODY_KINDS.includes(k))) {
			if (old.treeDigest == treeDigest) c.bodiesOnlySame += 1;
			else c.bodiesOnlyDiffer += 1;
		}
		return;
	}
	noteCeiling(c, m.modPath, "green", "");
	if (old.treeDigest != treeDigest) c.treeDiffers.push(`${m.modPath}: tree digest ${old.treeDigest} stored, ${treeDigest} now`);
	const rows = sameFacts(old.facts, m.facts);
	if (rows != "") c.rowsDiffer.push(`${m.modPath}: ${rows}`);
}

export function ceilingLine(c: ACeiling): string {
	const parts: string[] = [];
	for (const k of c.reasons.keys()) if (k != "green") parts.push(`[${k}]x${c.reasons.get(k)}`);
	parts.sort();
	return `analysed ceiling: ${c.green + c.red} modules, green=${c.green} red=${c.red} (only bodies read: tree same ${c.bodiesOnlySame}, tree differs ${c.bodiesOnlyDiffer}) tree-differs=${c.treeDiffers.length} rows-differ=${c.rowsDiffer.length} ${parts.join(" ")}`;
}

export class AReuseIn {
	modPath: string = "";
	guard: LoweredGuard = new LoweredGuard();
	tRed: string = "";
}

// Which modules a stored unit of the same key stands in for, decided before any module is analysed: `green` holds each such module's stored tree digest.
export class AReuse {
	green: HashMap<string, string> = new HashMap<string, string>();
	reasons: HashMap<string, int32> = new HashMap<string, int32>();
	unsettled: HashMap<string, int32> = new HashMap<string, int32>();
	listing: string[] = [];
	unions: string[] = [];
	verified: int32 = 0;
}

function rowPart(row: string, at: int32): string {
	const first = row.indexOf("\t");
	const last = row.lastIndexOf("\t");
	if (at == 0) return row.substring(0, first);
	if (at == 1) return row.substring(first + 1, last);
	return row.substring(last + 1);
}

// The passes whose rows every module gives and that are joined over the whole program, each with the kind of read that takes the join: the join is the same when the digest of all rows is.
const UNION_FACTS = ["edgeReads", "writtenFields"];

function unionFactOf(kind: string): string {
	if (kind == "edgeReads") return "edgeReads";
	if (kind == "writtenField") return "writtenFields";
	return "";
}

function unionsFile(dir: string): string {
	return `${dir}/unions.au`;
}

function unionDigests(mods: AReuseIn[]): string[] {
	const out: string[] = [];
	for (const fact of UNION_FACTS) {
		const rows = new HashSet<string>();
		for (const m of mods) for (const list of producedFactsOf(m.modPath)) if (list[0] == fact) for (let i = 1; i < list.length; i += 1) rows.add(list[i]);
		const sorted: string[] = [];
		for (const r of rows) sorted.push(r);
		sorted.sort();
		out.push(`U\t${fact}\t${lowerDigest(sorted.join("\n"))}`);
	}
	return out;
}

function storedUnions(dir: string): HashMap<string, string> {
	const held = new HashMap<string, string>();
	const file = unionsFile(dir);
	if (!exists(file)) return held;
	const read = readFile(file);
	if (!read.ok) return held;
	const text = checkedRowPayload(read.value);
	if (text == null) return held;
	for (const line of text.split("\n")) {
		const cols = line.split("\t");
		if (cols.length == 3 && cols[0] == "U") held.set(cols[1], cols[2]);
	}
	return held;
}

// The joins of this build's rows, kept beside the units for the build after; the digest of each is what a read of the join is compared by.
export function writeAnalysedUnions(dir: string, r: AReuse): void {
	publishUnitFile(unionsFile(dir), "the whole program", `${r.unions.join("\n")}\n`);
}

// What a stored read stands on once nothing in this build has read it: the value some other kind of evidence gives, or the modules that produced it, or neither. `deps` collects the producers; the verdict is a category and a detail, or none.
function readsVerdict(modPath: string, stored: string[], now: string[], overridesNow: (key: string) => string | null, settledNow: (kind: string, key: string) => string | null, settledKinds: string[], unionSame: HashMap<string, boolean>, producerOf: HashMap<string, string[]>, deps: string[], unsettled: string[]): string[] {
	const held = new HashSet<string>();
	for (const row of stored) held.add(row);
	for (const row of now) {
		if (!held.has(row)) return [`read ${rowPart(row, 0)} moved`, `${rowPart(row, 1)}: read now as ${rowPart(row, 2)}, not stored`];
	}
	const taken = new HashSet<string>();
	for (const row of now) taken.add(row);
	let first = "";
	for (const row of stored) {
		if (taken.has(row)) continue;
		const kind = rowPart(row, 0);
		const key = rowPart(row, 1);
		const value = rowPart(row, 2);
		if (settledKinds.includes(kind)) {
			const current = settledNow(kind, key);
			if (current == null) return [`${kind} depends on analysis`, `${key}: stored ${value}`];
			if (current == value) continue;
			return [`read ${kind} moved`, `${key}: stored ${value}, now ${current}`];
		}
		const state = settledRead(kind, key, value);
		if (state == 1) continue;
		if (kind == "overrides") {
			const current = overridesNow(key);
			if (current != null) {
				if (current == value) continue;
				return [`read ${kind} moved`, `${key}: stored ${value}, now ${current}`];
			}
		}
		const fact = unionFactOf(kind);
		if (fact != "") {
			const same = unionSame.get(fact);
			if (same == true) continue;
			if (same == false) return [`read ${kind} moved`, `${key}: the rows of every module together moved`];
		}
		const producers = producerOf.get(`${kind}\t${key}`);
		if (producers != null) {
			for (const p of producers) if (p != modPath && !deps.includes(p)) deps.push(p);
			continue;
		}
		if (state == 2) return [`read ${kind} moved`, `${key}: stored ${value}, now another value`];
		if (!unsettled.includes(kind)) unsettled.push(kind);
		if (first == "") first = `${key}: stored ${value}`;
	}
	return unsettled.length > 0 ? [`read kind ${unsettled[0]} not settled yet`, first] : [];
}

// A module is green when its T unit loaded, its stored unit of the same key reads whole, every read that unit stored is a read this build took with that value, or stands on a join that did not move, or on a module that is green itself, and each module whose claims it names is green and wrote the unit it was pinned to.
export function decideAnalysedReuse(dir: string, mods: AReuseIn[], overridesNow: (key: string) => string | null, settledNow: (kind: string, key: string) => string | null, settledKinds: string[]): AReuse {
	const out = new AReuse();
	const pathOfKey = new HashMap<string, string>();
	const inBuild = new HashSet<string>();
	for (const m of mods) {
		pathOfKey.set(unitModuleKey(m.modPath), m.modPath);
		inBuild.add(m.modPath);
	}
	out.unions = unionDigests(mods);
	const before = storedUnions(dir);
	const unionSame = new HashMap<string, boolean>();
	for (const row of out.unions) {
		const cols = row.split("\t");
		const was = before.get(cols[1]);
		if (was != null) unionSame.set(cols[1], was == cols[2]);
	}
	const category = new HashMap<string, string>();
	const detail = new HashMap<string, string>();
	const probes = new HashMap<string, AProbe>();
	const producerOf = new HashMap<string, string[]>();
	const red = (modPath: string, why: string, more: string): void => {
		category.set(modPath, why);
		detail.set(modPath, more);
	};
	for (const m of mods) {
		if (m.tRed != "") {
			red(m.modPath, "T unit not loaded", m.tRed);
			continue;
		}
		const probe = probeLoweredA(dir, m.modPath, m.guard);
		if (probe.reason != "") {
			red(m.modPath, probe.reason == "no unit" ? "no unit" : "unit unreadable", probe.reason);
			continue;
		}
		probe.body = "";
		probe.facts = [];
		probe.readsB = [];
		probe.moves = [];
		probe.items = [];
		probes.set(m.modPath, probe);
		for (const row of probe.published) {
			const id = `${rowPart(row, 0)}\t${rowPart(row, 1)}`;
			const held = producerOf.get(id);
			if (held == null) producerOf.set(id, [m.modPath]);
			else if (!held.includes(m.modPath)) held.push(m.modPath);
		}
	}
	const deps = new HashMap<string, string[]>();
	for (const m of mods) {
		const probe = probes.get(m.modPath);
		if (probe == null) continue;
		const unsettled: string[] = [];
		const mine: string[] = [];
		const verdict = readsVerdict(m.modPath, probe.reads, lowerReadsOf(m.modPath), overridesNow, settledNow, settledKinds, unionSame, producerOf, mine, unsettled);
		if (verdict.length > 0) {
			red(m.modPath, verdict[0], verdict[1]);
			for (const kind of unsettled) out.unsettled.set(kind, (out.unsettled.get(kind) ?? 0) + 1);
			continue;
		}
		deps.set(m.modPath, mine);
	}
	let moved = true;
	while (moved) {
		moved = false;
		for (const m of mods) {
			if (category.has(m.modPath)) continue;
			const probe = probes.get(m.modPath)!;
			for (const p of deps.get(m.modPath)!) {
				if (inBuild.has(p) && !category.has(p)) continue;
				red(m.modPath, "read of a red module's fact", p);
				moved = true;
				break;
			}
			if (category.has(m.modPath)) continue;
			for (const o of probe.owners) {
				if (o[1] == LIVE_OWNER) continue;
				const ownerPath = pathOfKey.get(o[0]);
				if (ownerPath == m.modPath) continue;
				if (ownerPath == null) red(m.modPath, "owner not in this build", o[0]);
				else if (category.has(ownerPath)) red(m.modPath, "owner red", ownerPath);
				else if (probes.get(ownerPath)!.unitId != o[1]) red(m.modPath, "owner wrote another unit", ownerPath);
				else continue;
				moved = true;
				break;
			}
		}
	}
	for (const m of mods) {
		const why = category.get(m.modPath);
		if (why == null) {
			out.green.set(m.modPath, probes.get(m.modPath)!.treeDigest);
			out.listing.push(`analysed reuse: green ${m.modPath}`);
			continue;
		}
		out.reasons.set(why, (out.reasons.get(why) ?? 0) + 1);
		out.listing.push(`analysed reuse: red ${m.modPath} (${why}: ${detail.get(m.modPath)})`);
	}
	return out;
}

export function reuseLine(r: AReuse, total: int32): string {
	const parts: string[] = [];
	for (const k of r.reasons.keys()) parts.push(`[${k}]x${r.reasons.get(k)}`);
	parts.sort();
	const kinds: string[] = [];
	for (const k of r.unsettled.keys()) kinds.push(`${k}x${r.unsettled.get(k)}`);
	kinds.sort();
	return `analysed-reused: ${r.green.size} of ${total} modules (red: ${parts.join(" ")}) unsettled kinds: ${kinds.join(" ")}`;
}

// A module the decision called green analyses to the tree its stored unit holds, or the build stops naming it.
export function verifyAnalysedReuse(r: AReuse, modPath: string, tree: Node): void {
	const stored = r.green.get(modPath);
	if (stored == null) return;
	const now = lowerDigest(loweredTreeText(tree));
	if (stored != now) throw new Error(`internal: ${modPath} was called green from its stored unit and its analysed tree has digest ${now}, the unit's ${stored}`);
	r.verified += 1;
}

// Every unit is read among the units alone (`fresh` starts empty, so no object this build goes on to emit from is adopted or relinked): its own names are homed as units are opened, no unit is applied, and only then are the names of all of them linked. A unit that names what no unit defines is counted by name, and a unit read again must write the bytes it was read from.
function checkFullUnits(dir: string, mods: LoweredAToWrite[], guards: LoweredGuard[], owned: string[][][], items: string[][][], texts: string[], fresh: LoweredHomes): string {
	const opens: OpenUnit[] = [];
	const probes: AProbe[] = [];
	for (let i = 0; i < mods.length; i += 1) {
		const m = mods[i];
		const probe = probeLoweredA(dir, m.modPath, guards[i]);
		if (probe.reason != "") throw new Error(`internal: stage-A unit of ${m.modPath} does not read back: ${probe.reason}`);
		let why = sameOwners(owned[i], probe.owners);
		if (why == "") why = sameRows("items", items[i].map((r: string[]): string => r.join("\t")), probe.items.map((r: string[]): string => r.join("\t")));
		if (why == "") why = sameRows("reads", m.reads, probe.reads);
		if (why == "") why = sameRows("phase B reads", m.readsB, probe.readsB);
		if (why == "") why = sameRows("published values", m.published, probe.published);
		if (why == "") why = sameRows("flag moves", m.moves, probe.moves);
		if (why == "") why = sameFacts(m.facts, probe.facts);
		if (why != "") throw new Error(`internal: stage-A unit of ${m.modPath} does not read back: ${why}`);
		probes.push(probe);
		try {
			opens.push(openFullUnit(probe.body, m.modPath, m.ctx, fresh));
		} catch (e) {
			throw new Error(`internal: stage-A unit of ${m.modPath} does not parse among the units: ${(e as Error).message}`);
		}
	}
	let unresolved = 0;
	const first: string[] = [];
	for (let i = 0; i < mods.length; i += 1) {
		const missing = unresolvedNames(opens[i], fresh);
		unresolved += missing.length;
		if (missing.length > 0 && first.length < 6) first.push(`${mods[i].modPath} names ${missing[0]}${missing.length > 1 ? ` and ${missing.length - 1} more` : ""}`);
	}
	if (unresolved > 0) throw new Error(`internal: ${unresolved} names of the stage-A units resolve to no unit; ${first.join("; ")}`);
	for (let i = 0; i < mods.length; i += 1) {
		try {
			linkOpenUnit(opens[i], fresh);
		} catch (e) {
			throw new Error(`internal: stage-A unit of ${mods[i].modPath} does not link among the units: ${(e as Error).message}`);
		}
	}
	for (const o of opens) settleOpenUnit(o);
	const again = new LoweredHomes();
	let differ = 0;
	const named: string[] = [];
	for (let i = 0; i < mods.length; i += 1) {
		const m = mods[i];
		const back = openUnitPub(opens[i]);
		const body = encodeLowered(m.modPath, back.tree, m.ctx, again, back.pub, null, null, new LoweredRefs());
		again.unitIds.set(unitModuleKey(m.modPath), loweredTextId(body));
		if (body != probes[i].body) {
			differ += 1;
			if (named.length < 4) named.push(`${m.modPath}: ${firstDifference(probes[i].body, body)}`.substring(0, 400) + ` [${namedRowsMoved(probes[i].body, body)}] ${claimedNow(opens[i], again, probes[i].body, body)}`);
		}
	}
	if (differ > 0) throw new Error(`internal: ${differ} stage-A units write other bytes when read and written again; ${named.join("; ")}`);
	return `${mods.length} units linked among themselves, ${unresolved} unresolved names, ${texts.length} read and written again to the same bytes`;
}

export function writeLoweredAUnits(dir: string, mods: LoweredAToWrite[], config: string, compiler: string, check: LoweredHomes | null, ceiling: ACeiling | null = null): string {
	const made = ensureDir(dir);
	if (!made.ok) throw new Error(`internal: the lowered unit directory ${dir} cannot be made`);
	const reg = new LoweredHomes();
	let bytes = 0;
	const t0 = performance.now();
	const guards: LoweredGuard[] = [];
	const owned: string[][][] = [];
	const itemLists: string[][][] = [];
	const bodies: string[] = [];
	for (const m of mods) {
		if (!m.pub.full) throw new Error(`internal: the stage-A unit of ${m.modPath} is written without the head, tail and analysis rows`);
		const guard = new LoweredGuard();
		guard.source = loweredSourceDigest(m.rawSource);
		guard.config = config;
		guard.compiler = compiler;
		guard.key = m.key;
		guards.push(guard);
		const refs = new LoweredRefs();
		const body = encodeLowered(m.modPath, m.tree, m.ctx, reg, m.pub, null, null, refs);
		const owners = ownerRows(refs, reg);
		owned.push(owners);
		const items = itemRows(refs);
		itemLists.push(items);
		const id = loweredTextId(body);
		reg.unitIds.set(unitModuleKey(m.modPath), id);
		const treeDigest = lowerDigest(loweredTreeText(m.tree));
		if (ceiling != null) compareStored(ceiling, dir, m, guard, treeDigest);
		const text = encodeUnit(m, guard, owners, items, body, id, treeDigest);
		publishUnitFile(loweredAFile(dir, m.modPath, m.key), m.modPath, text);
		bytes += text.length;
		bodies.push(body);
	}
	const t1 = performance.now();
	let checked = "";
	if (check != null) checked = `, ${checkFullUnits(dir, mods, guards, owned, itemLists, bodies, check)}, checked ${Math.round(performance.now() - t1)}ms`;
	return `lowered A units written: ${mods.length} modules, ${bytes} bytes, encode and write ${Math.round(t1 - t0)}ms${checked}`;
}

function loweredLateFile(dir: string, modPath: string, key: string): string {
	return `${stageTStem(dir, modPath, key)}.ar`;
}

function lateHeader(modPath: string, key: string): string[] {
	return [LOWERED_R_MAGIC, `K\t${escapeP(unitModuleKey(modPath))}`, `G\tkey\t${key}`];
}

// The rows of the passes that run after the stage-A unit is written, beside it under the same key; "" when whole, else why not.
export function probeLoweredALate(dir: string, modPath: string, key: string, into: string[][]): string {
	const file = loweredLateFile(dir, modPath, key);
	if (!exists(file)) return "no late rows";
	const read = readFile(file);
	if (!read.ok) return "unreadable";
	const sealed = checkedRowPayload(read.value);
	if (sealed == null) return "payload checksum";
	const lines = sealed.split("\n");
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
