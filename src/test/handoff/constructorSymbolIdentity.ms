import { parseInput } from "../../transform/testUtil";
import {
	checkProgramWithRegistry,
	preludeContextFor,
} from "../../checker/checkPass";
import {
	CheckerContext,
	createExportRegistry,
	moduleItemId,
	moduleItemPaths,
	Severity,
} from "../../checker/context";
import {
	createModuleGraph,
	createModule,
	addModule,
} from "../../module/graph";
import { Node, Symbol, SymbolKind } from "../../ast/node";
import {
	hasSymbolKey,
	lookupSymbol,
	makeSymbol,
	symbolKey,
} from "../../checker/symbol";
import {
	ctorRoutineOf,
	ctorVariantIndex,
	signatureRoutine,
} from "../../checker/ctorRoutine";
import { RowWriter, HomeTable } from "../../checker/rowCodec";
import { createDefineTable } from "../../compiler/defines";

function constructorFixture(): {
	ctx: CheckerContext;
	program: Node;
	owner: Symbol;
	impl: Symbol;
	targets: Symbol[];
} {
	const source = `class K {
		constructor(value: int32);
		constructor(value: string);
		constructor(value: int32 | string) {}
	}
	const first = new K(1);
	const second = new K("two");`;
	const parsed = parseInput(source);
	if (!parsed.ok) throw new Error(parsed.error);
	const graph = createModuleGraph();
	const mod = createModule("/identity/constructor.ms");
	mod.program = parsed.value;
	mod.source = source;
	addModule(graph, mod);
	graph.loadOrder.push(mod.path);
	const ctx = checkProgramWithRegistry(
		parsed.value, createExportRegistry(), graph, mod,
		preludeContextFor("", ".cms", createDefineTable()),
	);
	for (const error of ctx.errors) {
		if (error.severity == Severity.Error) throw new Error(error.message);
	}
	const owner = lookupSymbol(ctx.table, "K");
	const impl = ctorRoutineOf(owner);
	if (owner == null || impl == null) {
		throw new Error("missing constructor implementation");
	}
	const targets: Symbol[] = [];
	for (const sig of impl.overloads) {
		const target = signatureRoutine(sig);
		if (target == null || ctorVariantIndex(target) < 0) {
			throw new Error("missing narrowed constructor target");
		}
		targets.push(target);
	}
	if (targets.length != 2) throw new Error("expected two constructor targets");
	return { ctx, program: parsed.value, owner, impl, targets };
}

function assertNotNamed(target: Symbol): void {
	const homes = new HomeTable();
	if (homes.homeSymbols([target]) != "" ||
		homes.symsByName.has(symbolKey(target))) {
		throw new Error("an excluded constructor acquired a canonical home");
	}
	const writer = new RowWriter();
	writer.ownPath = "/identity/app.ms";
	writer.enqSym(target, false);
	writer.closeOver();
	if (writer.ownedSymCount() == 0 ||
		writer.definedNames().keys.includes(symbolKey(target))) {
		throw new Error("an excluded constructor acquired a foreign name");
	}
}

test "constructor identity: home-minted variants have canonical homes" {
	const fixture = constructorFixture();
	const homes = new HomeTable();
	assert homes.homeSymbols(fixture.targets) == "";
	for (const target of fixture.targets) {
		assert target.item > 0 && target.itemModule == fixture.ctx.itemModule;
		assert moduleItemPaths()[target.itemModule] == target.modulePath;
		assert hasSymbolKey(target);
		assert homes.symsByName.get(symbolKey(target)) == target;
	}
}

test "constructor identity: foreign variants reference rather than own" {
	const fixture = constructorFixture();
	const writer = new RowWriter();
	writer.ownPath = "/identity/app.ms";
	for (const target of fixture.targets) writer.enqSym(target, false);
	writer.closeOver();
	assert writer.ownedSymCount() == 0;
	const rows: string[] = [];
	writer.emitObjectRows(rows);
	assert rows.length == 2;
	assert rows[0].startsWith("Q\t0\t");
	assert rows[1].startsWith("Q\t1\t");
}

test "constructor identity: owned variants publish their definitions" {
	const fixture = constructorFixture();
	const writer = new RowWriter();
	writer.ownPath = fixture.ctx.modulePath;
	for (const target of fixture.targets) writer.enqSym(target, false);
	writer.closeOver();
	const names = writer.definedNames();
	const homes = new HomeTable();
	assert homes.homeDefined(names, writer.syms, writer.types) == "";
	for (const target of fixture.targets) {
		assert names.keys.includes(symbolKey(target));
		assert homes.symsByName.get(symbolKey(target)) == target;
	}
}

test "constructor identity: a caller stamp cannot hide a raw-key collision" {
	const fixture = constructorFixture();
	const target = fixture.targets[0];
	const sig = fixture.impl.overloads[0];
	target.itemModule = moduleItemId("/identity/caller.ms");
	target.disamb = sig.disamb;
	assert target.instantiatedFrom == null && sig.instantiatedFrom == null;
	assert symbolKey(target) == symbolKey(sig);
	const homes = new HomeTable();
	assert homes.homeSymbols([sig, target]) == "";
	assert homes.symsByName.get(symbolKey(sig)) == sig;
	assertNotNamed(target);
}

test "constructor identity: an unknown minter remains unnamed" {
	const fixture = constructorFixture();
	fixture.targets[0].itemModule = -1;
	assertNotNamed(fixture.targets[0]);
}

test "constructor identity: an out-of-range minter remains unnamed" {
	const fixture = constructorFixture();
	fixture.targets[0].itemModule = moduleItemPaths().length as int32;
	assertNotNamed(fixture.targets[0]);
}

test "constructor identity: an unminted item remains unnamed" {
	const fixture = constructorFixture();
	fixture.targets[0].item = 0;
	assertNotNamed(fixture.targets[0]);
}

test "constructor identity: an instantiated routine remains unnamed" {
	const fixture = constructorFixture();
	fixture.targets[0].instantiatedFrom = fixture.impl;
	assertNotNamed(fixture.targets[0]);
}

test "constructor identity: an instantiated owner remains unnamed" {
	const fixture = constructorFixture();
	fixture.owner.instantiatedFrom = makeSymbol(
		"Template", SymbolKind.Class, null, false,
	);
	assertNotNamed(fixture.targets[0]);
}
