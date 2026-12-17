// Raiser VM — a running program's symbols across in-place reloads (docs/HCR.md §Per-symbol registry), shared by every VM
// running it: one call cell per named routine, whose older bodies forward to its current one; one slot per global
// identity; and the index each function of an unchanged chunk already holds.

import { RaiserModule, RaiserModuleRecord, RaiserExport, RaiserFunction, appendFunctions } from "./module";
import { RaiserChunkLink, RaiserRunningTables } from "./chunk";
import { RaiserVM } from "./vm";
import { LoadedArtifact } from "./artifact";

export interface RaiserFunctionCell {
	current: int32;
	bodies: int32[];   // every committed generation, first committed first; each one but `current` forwards to it
}

export interface RaiserRegistry {
	cells: HashMap<string, RaiserFunctionCell>;
	globals: HashMap<string, int32>;
	placed: HashMap<string, int32[]>;
	artifact: LoadedArtifact;
	vms: RaiserVM[];
}

// What a commit replaced, so a rollback can put it back; the functions and globals it added stay, as an accepted
// generation's code stays loaded.
export interface RaiserPublication {
	saved: HashMap<string, int32>;   // a cell's current before the commit, -1 for a cell the commit made
	globals: HashMap<string, int32>;
	placed: HashMap<string, int32[]>;
	exports: RaiserExport[];
	records: RaiserModuleRecord[];
}

export function registryOf(ls: RaiserChunkLink, artifact: LoadedArtifact): RaiserRegistry {
	const cells = new HashMap<string, RaiserFunctionCell>();
	for (const [identity, index] of ls.cells) cells.set(identity, { current: index, bodies: [index] });
	return { cells, globals: ls.globalIds, placed: ls.placed, artifact, vms: [] };
}

// The tables a reload links over; only the chunks in `unchanged` keep their functions' indices.
export function runningTables(reg: RaiserRegistry, mod: RaiserModule, globalCount: int32, unchanged: HashSet<string>): RaiserRunningTables {
	const placed = new HashMap<string, int32[]>();
	for (const [id, indices] of reg.placed) if (unchanged.has(id)) placed.set(id, indices);
	return { functionCount: mod.functions.length as int32, globalCount, placed, globals: reg.globals, classIds: mod.classIds };
}

function bodyAt(mod: RaiserModule, ls: RaiserChunkLink, index: int32): RaiserFunction {
	const base = mod.functions.length as int32;
	return index >= base ? ls.added[index - base] : mod.functions[index];
}

function sameCall(a: RaiserFunction, b: RaiserFunction): boolean {
	if (a.arity != b.arity || a.paramWords != b.paramWords) return false;
	for (let i = 0; i <= a.paramWords; i += 1) {
		if ((i < a.sigs.length) != (i < b.sigs.length)) return false;
		if (i < a.sigs.length && a.sigs[i] != b.sigs[i]) return false;
	}
	for (let i = 0; i < a.paramWords; i += 1) if (a.regClasses[i] != b.regClasses[i]) return false;
	if ((a.callShape == null) != (b.callShape == null)) return false;
	if (a.callShape == null) return true;
	const x = a.callShape!;
	const y = b.callShape!;
	if (x.params.length != y.params.length || x.result.words != y.result.words || x.result.block != y.result.block) return false;
	for (let i = 0; i < x.params.length; i += 1) if (x.params[i].words != y.params[i].words || x.params[i].block != y.params[i].block) return false;
	return true;
}

// A routine whose identity (name and signature key) is kept must keep the calls it takes, or a held call into an
// older body would forward with the wrong frame; "" when every kept routine does.
export function changedCalls(reg: RaiserRegistry, mod: RaiserModule, ls: RaiserChunkLink): string {
	for (const [identity, index] of ls.cells) {
		const cell = reg.cells.get(identity);
		if (cell == null || cell.current == index) continue;
		const before = mod.functions[cell.current];
		const after = bodyAt(mod, ls, index);
		if (!sameCall(before, after)) return `routine '${after.name}' keeps its name and signature key but takes its arguments differently`;
	}
	return "";
}

function forwardTo(mod: RaiserModule, cell: RaiserFunctionCell): void {
	for (const body of cell.bodies) mod.functions[body].forward = body == cell.current ? -1 : cell.current;
}

// Publishes a link over the running program: its functions and globals are appended, each kept routine's older bodies
// forward to the new one, and the program's exports and module records are the new set's.
export function commitLink(reg: RaiserRegistry, mod: RaiserModule, ls: RaiserChunkLink, unchanged: HashSet<string>): RaiserPublication {
	const pub: RaiserPublication = { saved: new HashMap<string, int32>(), globals: reg.globals, placed: reg.placed, exports: mod.exports, records: mod.records };
	appendFunctions(mod, ls.added);
	for (const value of ls.addedGlobals) {
		for (const vm of reg.vms) vm.globals.push(value);
		mod.globalInit.push(value);
	}
	mod.globalCount = mod.globalInit.length as int32;
	for (const [identity, index] of ls.cells) {
		const cell = reg.cells.get(identity);
		if (cell == null) {
			reg.cells.set(identity, { current: index, bodies: [index] });
			pub.saved.set(identity, -1);
			continue;
		}
		if (cell.current == index) continue;
		pub.saved.set(identity, cell.current);
		cell.current = index;
		if (!cell.bodies.includes(index)) cell.bodies.push(index);
		forwardTo(mod, cell);
	}
	const placed = new HashMap<string, int32[]>();
	for (const [id, indices] of ls.placed) {
		const held = unchanged.has(id) ? reg.placed.get(id) : null;
		if (held == null) {
			placed.set(id, indices);
			continue;
		}
		const merged: int32[] = [];
		for (let i = 0; i < indices.length; i += 1) merged.push(indices[i] >= 0 ? indices[i] : i < held!.length ? held![i] : -1);
		placed.set(id, merged);
	}
	reg.placed = placed;
	reg.globals = ls.globalIds;
	mod.exports = ls.programExports;
	mod.records = ls.records;
	return pub;
}

// Puts back what `pub` replaced: each cell calls its previous body again, and a cell the commit made is forgotten.
export function rollbackLink(reg: RaiserRegistry, mod: RaiserModule, pub: RaiserPublication): void {
	for (const [identity, current] of pub.saved) {
		const cell = reg.cells.get(identity)!;
		if (current < 0) {
			for (const body of cell.bodies) mod.functions[body].forward = -1;
			reg.cells.delete(identity);
			continue;
		}
		cell.current = current;
		forwardTo(mod, cell);
	}
	reg.globals = pub.globals;
	reg.placed = pub.placed;
	mod.exports = pub.exports;
	mod.records = pub.records;
}
