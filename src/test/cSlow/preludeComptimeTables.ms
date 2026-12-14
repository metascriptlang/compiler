// A @comptime block in a std module the prelude loads leaves the per-build tables the prelude records what its
// declarations make: a prelude built from source, one served as a view, and one built again hold the same tables.
// The runtime root is a copy of the real std with a @comptime const appended to prelude modules.
import { env, cwd } from "std/process";
import { join } from "std/fs/path";
import { readFile, writeFile, ensureDir, removeAll, readDir, isDir, isFile, copyFile } from "std/fs";
import { resolveRuntimeDir, setHostRuntimeDir } from "../../utils/path";
import { resetBuildState } from "../../compiler/buildSession";
import { buildPreludeContext, preludeContextFor } from "../../checker/checkPass";
import { dispatchEntryCount, CheckerContext } from "../../checker/context";
import { duVariantRegistry } from "../../checker/types";
import { createDefineTable } from "../../compiler/defines";

const ROW = `
export struct PreludeTablesRow { limbs: uint64[6]; count: int32; }
export const preludeTablesRow: Readonly<PreludeTablesRow> = @comptime { return { limbs: [1, 2, 3, 4, 5, 6], count: 6 }; };
`;
const ROW_B = `
export struct PreludeTablesRowB { limbs: uint64[4]; count: int32; }
export const preludeTablesRowB: Readonly<PreludeTablesRowB> = @comptime { return { limbs: [7, 8, 9, 10], count: 4 }; };
`;
const SHAPE = `
export type PreludeTablesShape = { kind: "c", r: float64 } | { kind: "s", w: float64 };
export const preludeTablesShape: Readonly<PreludeTablesShape> = @comptime { return { kind: "c", r: 2.0 }; };
`;
const BOX = `
export class PreludeTablesBox { n: int32 = 0; }
export const preludeTablesBox: Readonly<PreludeTablesBox> = @comptime { const b = new PreludeTablesBox(); b.n = 5; return b; };
`;

const realRoot = resolveRuntimeDir();

function copyTree(from: string, to: string): void {
	ensureDir(to);
	for (const name of readDir(from)) {
		if (isDir(`${from}/${name}`)) copyTree(`${from}/${name}`, `${to}/${name}`);
		else copyFile(`${from}/${name}`, `${to}/${name}`);
	}
}

function fixtureStd(name: string, appends: Map<string, string>): string {
	const root = `${cwd()}/out/${name}`;
	removeAll(root);
	copyTree(join(realRoot, "std"), `${root}/std`);
	for (const [module, extra] of appends) {
		const native = `${root}/std/core/${module}/index.cms`;
		const target = isFile(native) ? native : `${root}/std/core/${module}/index.ms`;
		const original = readFile(target);
		if (!original.ok) throw new Error(`cannot read ${target}`);
		writeFile(target, original.value + extra);
	}
	return root;
}

function tables(ctx: CheckerContext): string {
	return `${duVariantRegistry().length}|${dispatchEntryCount(ctx.dispatchRegistry)}`;
}

function freshTables(std: string): string {
	resetBuildState();
	env.set("MSC_NO_PRELUDE_PACK", "1");
	try {
		return tables(buildPreludeContext(std, createDefineTable(), ".cms"));
	} finally {
		env.delete("MSC_NO_PRELUDE_PACK");
	}
}

function threeBuilds(name: string, appends: Map<string, string>): string {
	const root = fixtureStd(name, appends);
	setHostRuntimeDir(root);
	defer setHostRuntimeDir(realRoot);
	const std = `${root}/std`;
	const first = freshTables(std);
	resetBuildState();
	const view = tables(preludeContextFor(std, ".cms", createDefineTable()));
	const second = freshTables(std);
	return first == view && view == second ? "" : `fresh ${first}, view ${view}, fresh again ${second}`;
}

test "a @comptime const in a prelude module leaves the prelude's per-build tables the same whether it is built, viewed or built again" {
	const shown = threeBuilds("preludeComptimeTables", new Map<string, string>([["number", ROW]]));
	assert shown == "", shown;
}

test "@comptime consts in two prelude modules leave the per-build tables the same whether built, viewed or built again" {
	const shown = threeBuilds("preludeComptimeTablesTwo", new Map<string, string>([["number", ROW], ["boolean", ROW_B]]));
	assert shown == "", shown;
}

test "a @comptime DU value and a @comptime class instance leave the per-build tables the same whether built, viewed or built again" {
	const shown = threeBuilds("preludeComptimeTablesValues", new Map<string, string>([["number", SHAPE], ["boolean", BOX]]));
	assert shown == "", shown;
}
