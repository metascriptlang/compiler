import { Node, Type } from "../../ast/node";
import { forEachChild } from "../../ast/visitor";
import { CheckerError } from "../../checker/context";
import { processSymbolCount } from "../../checker/symbol";
import { processTypeCount, generationOwnedTypes } from "../../checker/types";
import { liveGenerations, auditLiveGenerations } from "../../checker/generation";
import { dbSettle, TransAmDb, createTransAmDb, dbSetFileText, dbSetStdPath, dbTypeCheck, dbGetCheckedProgram, getFileId } from "../../compiler/transam/index";
import { recordModuleImport } from "../../compiler/transam/moduleDeps";
import { resolveRuntimeDir } from "../../utils/path";

const LIB = "export class Box<T> { v: T; constructor(v: T) { this.v = v; } }\nexport interface Point { x: int32; y: int32; }\nexport function twice<T>(x: T): T[] { return [x, x]; }\nexport function area(p: Point): int32 { return p.x * p.y; }\n";
const USE = 'import { Box, Point, twice, area } from "./lib";\nconst b = new Box<string>("s");\nconst p: Point = { x: 2, y: 3 };\nexport const pair: int32[] = twice(area(p));\nexport function first(): string { return b.v; }\n';

function kept(files: string[][], imports: string[][]): TransAmDb {
	const db = createTransAmDb();
	dbSetStdPath(db, resolveRuntimeDir() + "/std");
	for (const f of files) dbSetFileText(db, f[0], f[1]);
	for (const i of imports) recordModuleImport(db.moduleDeps, getFileId(db.fileInput, i[0]), getFileId(db.fileInput, i[1]));
	return db;
}

// A check's answer, then the db settled as the LSP settles it once the answer is out.
function messages(db: TransAmDb, path: string): string {
	const found = dbTypeCheck(db, path)!.errors.map((e: CheckerError): string => e.message).join("\n");
	dbSettle(db);
	return found;
}

// What the db holds: the process's Symbols and Types, the generations alive, and the types those generations hold.
function held(): string {
	return `${processSymbolCount()} symbols, ${processTypeCount()} types held by the process, ${liveGenerations()} generations, ${generationOwnedTypes()} types held by them`;
}

// Reads every Symbol and Type a checked tree names, and the types those name in turn, as a hover over each node would.
function readTree(db: TransAmDb, path: string): int32 {
	const program = dbGetCheckedProgram(db, path);
	if (program == null) return -1;
	let read = 0;
	const seeType = (t: Type | null): void => {
		if (t == null) return;
		read += t.typeName.length >= 0 ? 1 : 0;
		for (const c of t.typeChildren) if (c != null) read += c.typeName.length >= 0 ? 1 : 0;
		if (t.typeReturn != null) read += t.typeReturn.typeName.length >= 0 ? 1 : 0;
		if (t.typeExtra != null) read += t.typeExtra.typeName.length >= 0 ? 1 : 0;
	};
	const visit = (n: Node): void => {
		seeType(n.nodeType);
		if (n.resolvedSym != null) seeType(n.resolvedSym.symbolType);
		forEachChild(n, visit);
	};
	visit(program);
	return read;
}

test "a kept db's replaced checks of a module free their Symbols and Types" {
	const db = kept([["/g/lib.ms", LIB], ["/g/use.ms", USE]], [["/g/use.ms", "/g/lib.ms"]]);
	assert messages(db, "/g/use.ms") == "";
	const edit = (k: int32): void => {
		dbSetFileText(db, "/g/use.ms", USE + `function local${k % 2}(): int32 { const n: int32[] = twice(${k}); return n.length; }\n`);
		const found = messages(db, "/g/use.ms");
		assert found == "", found;
	};
	edit(0);
	edit(1);
	const settled = held();
	for (let k = 2; k < 8; k += 1) edit(k);
	assert held() == settled, `after 6 more edits: ${held()}; after 2: ${settled}`;
}

const SURFACE_USE = 'import { Point, area } from "./lib";\nconst p: Point = { x: 2, y: 3 };\nexport const size: int32 = area(p);\nexport function scaled(q: Point): int32 { return area(q) * 2; }\n';

test "an importer kept across its exporter's private edits reads live objects and holds one old generation" {
	const db = kept([["/k/lib.ms", LIB], ["/k/use.ms", SURFACE_USE]], [["/k/use.ms", "/k/lib.ms"]]);
	assert messages(db, "/k/lib.ms") == "";
	assert messages(db, "/k/use.ms") == "";
	const checked = dbTypeCheck(db, "/k/use.ms");
	const reads = readTree(db, "/k/use.ms");
	let settled = "";
	for (let k = 0; k < 8; k += 1) {
		dbSetFileText(db, "/k/lib.ms", LIB + `function hidden(): int32 { return ${k}; }\n`);
		assert messages(db, "/k/lib.ms") == "";
		assert dbTypeCheck(db, "/k/use.ms") == checked, `edit ${k} of the exporter rechecked its importer`;
		assert readTree(db, "/k/use.ms") == reads;
		if (k == 1) settled = held();
	}
	assert held() == settled, `after 8 exporter edits: ${held()}; after 2: ${settled}`;
}

test "modules that import each other free the checks an edit replaces" {
	const a = 'import { fromB } from "./b";\nexport function fromA(): int32 { return 1; }\nexport const useB: int32 = fromB();\n';
	const b = 'import { fromA } from "./a";\nexport function fromB(): int32 { return fromA() + 1; }\n';
	const db = kept([["/c/a.ms", a], ["/c/b.ms", b]], [["/c/a.ms", "/c/b.ms"], ["/c/b.ms", "/c/a.ms"]]);
	assert messages(db, "/c/a.ms") == "";
	assert messages(db, "/c/b.ms") == "";
	let settled = "";
	let settledGenerations = 0;
	let settledProcess = 0;
	let most = 0;
	let rechecks = 0;
	for (let k = 0; k < 8; k += 1) {
		const before = dbTypeCheck(db, "/c/b.ms");
		dbSetFileText(db, "/c/a.ms", a + `export function edited(): int32 { return ${k}; }\n`);
		assert messages(db, "/c/a.ms") == "";
		assert messages(db, "/c/b.ms") == "";
		if (dbTypeCheck(db, "/c/b.ms") != before) rechecks += 1;
		if (k == 1) {
			settled = held();
			settledGenerations = liveGenerations();
			settledProcess = processSymbolCount() + processTypeCount();
		}
		if (k > 1 && liveGenerations() > most) most = liveGenerations();
	}
	assert most <= settledGenerations && processSymbolCount() + processTypeCount() <= settledProcess, `after 8 edits (b rechecked ${rechecks} times): ${held()}, at most ${most} generations after the second; after 2: ${settled}${auditLiveGenerations()}`;
}

test "the prelude a kept db's first check builds belongs to no check" {
	const db = kept([["/p/lib.ms", LIB], ["/p/use.ms", USE]], [["/p/use.ms", "/p/lib.ms"]]);
	assert messages(db, "/p/use.ms") == "";
	assert db.preludeCtx != null && db.preludeCtx!.generation == null;
}

const TUPLE_USE = "export const m: HashMap<string, [int32, string]> = new HashMap<string, [int32, string]>();\nexport const b: Box<[int32, string]> = new Box<[int32, string]>([1, \"x\"]);\n";

test "a generic instance over a replaced check's own types leaves the instance tables with that check" {
	const db = kept([["/h/lib.ms", LIB], ["/h/use.ms", 'import { Box } from "./lib";\n' + TUPLE_USE]], [["/h/use.ms", "/h/lib.ms"]]);
	assert messages(db, "/h/use.ms") == "";
	for (let k = 0; k < 6; k += 1) {
		dbSetFileText(db, "/h/use.ms", 'import { Box } from "./lib";\n' + TUPLE_USE + `const n${k % 2}: int32 = ${k};\n`);
		const found = messages(db, "/h/use.ms");
		assert found == "", found;
	}
}
