import { parseInput } from "../../transform/testUtil";
import { checkProgramWithRegistry, preludeContextFor } from "../../checker/checkPass";
import { CheckerContext, createExportRegistry, nextDisamb, Severity } from "../../checker/context";
import { createModuleGraph, createModule, addModule } from "../../module/graph";
import { Node, NodeKind, ProgramData, Symbol, SymbolKind, SymbolFlag } from "../../ast/node";
import { hasSymbolKey, symbolKey, makeSymbol, setFlag } from "../../checker/symbol";
import { int32Type } from "../../checker/types";
import { RowWriter, HomeTable } from "../../checker/rowCodec";
import { createDefineTable } from "../../compiler/defines";

function staticFixture(source: string, path: string = "/identity/lib.ms"): { ctx: CheckerContext, program: Node, fields: Symbol[] } {
	const parsed = parseInput(source);
	if (!parsed.ok) throw new Error(parsed.error);
	const graph = createModuleGraph();
	const mod = createModule(path);
	mod.program = parsed.value;
	mod.source = source;
	addModule(graph, mod);
	graph.loadOrder.push(path);
	const ctx = checkProgramWithRegistry(parsed.value, createExportRegistry(), graph, mod,
		preludeContextFor("", ".cms", createDefineTable()));
	for (const error of ctx.errors) {
		if (error.severity == Severity.Error) throw new Error(error.message);
	}
	for (const stmt of (parsed.value.data as ProgramData).programStmts) {
		if (stmt.kind != NodeKind.ClassDecl && stmt.kind != NodeKind.ActorDecl) continue;
		if (stmt.resolvedSym != null) return { ctx, program: parsed.value, fields: stmt.resolvedSym.staticFields };
	}
	throw new Error("missing static declaration owner");
}

test "static symbol identity: an unstamped static is not a foreign name" {
	const field = makeSymbol("K.A", SymbolKind.Variable, int32Type(), false);
	field.modulePath = "/identity/lib.ms";
	setFlag(field, SymbolFlag.Static);
	assert !hasSymbolKey(field);
}

test "static symbol identity: module declarations enter the owning minter" {
	const fixture = staticFixture("class K { static readonly A: int32 = 1; static readonly B: int32 = 2; }");
	const a = fixture.fields[0];
	const b = fixture.fields[1];
	assert a.itemModule == fixture.ctx.itemModule && a.item > 0;
	assert b.itemModule == fixture.ctx.itemModule && b.item > 0;
	assert a.item != b.item;
	assert nextDisamb(fixture.ctx, fixture.ctx.modulePath, a.name) == 1;
	assert nextDisamb(fixture.ctx, fixture.ctx.modulePath, b.name) == 1;
}

test "static symbol identity: a foreign declaration references its canonical home" {
	const fixture = staticFixture("class K { static readonly A: int32 = 1; }");
	const field = fixture.fields[0];
	assert hasSymbolKey(field);
	const homes = new HomeTable();
	assert homes.homeSymbols(fixture.fields) == "";
	assert homes.symsByName.get(symbolKey(field)) == field;
	const writer = new RowWriter();
	writer.ownPath = "/identity/app.ms";
	writer.enqSym(field, false);
	writer.closeOver();
	assert writer.ownedSymCount() == 0;
	const rows: string[] = [];
	writer.emitObjectRows(rows);
	assert rows.length == 1 && rows[0].startsWith("Q\t0\t");
}

test "static symbol identity: actor static declarations enter the owning minter" {
	const fixture = staticFixture("actor K { static readonly A: int32 = 1; }");
	const field = fixture.fields[0];
	assert field.itemModule == fixture.ctx.itemModule && field.item > 0;
	assert nextDisamb(fixture.ctx, fixture.ctx.modulePath, field.name) == 1;
	assert hasSymbolKey(field);
}

test "static symbol identity: callable namespace declarations enter the owning minter" {
	const fixture = staticFixture("function K(value: int32): int32 { return value; } class K { static readonly A: int32 = 1; }", "/identity/lib.cms");
	const field = fixture.fields[0];
	assert field.itemModule == fixture.ctx.itemModule && field.item > 0;
	assert nextDisamb(fixture.ctx, fixture.ctx.modulePath, field.name) == 1;
	assert hasSymbolKey(field);
}
