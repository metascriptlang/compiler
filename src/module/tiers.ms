import { Node, NodeKind, Symbol, SymbolKind, ProgramData, ExportDeclData, ImportDeclData, FunctionDeclData, ClassDeclData, VariableDeclData, ExternDeclData, DecoratedDeclData } from "../ast/node";
import { parseSource } from "../parser/statements/validation";
import "../parser/statements/core";
import { System, exists, readFile } from "../utils/system";
import { dirname, join, normalize } from "std/fs/path";
import { installedStdPath, runtimeRootOfStd } from "../utils/path";
import { createDefineTable } from "../compiler/defines";

export const TIER_EXTENSIONS: readonly string[] = [".cms", ".jms"];
export const TIER_NAMES: readonly string[] = ["C", "JS"];

function declName(decl: Node): string {
	return match (decl.kind) {
		NodeKind.FunctionDecl => (decl.data as FunctionDeclData).fnName,
		NodeKind.ClassDecl => (decl.data as ClassDeclData).className,
		NodeKind.VariableDecl => (decl.data as VariableDeclData).declName,
		NodeKind.ExternDecl => (decl.data as ExternDeclData).externName,
		NodeKind.DecoratedDecl => declName((decl.data as DecoratedDeclData).decoratedNode),
		_ => "",
	};
}

const REEXPORT_DEPTH_LIMIT: int32 = 8;

function exportsName(system: Readonly<System> | null, path: string, name: string, stdPath: string, depth: int32 = 0): boolean {
	const source = readFile(system, path);
	if (!source.ok) return false;
	const parsed = parseSource(source.value, createDefineTable());
	if (!parsed.ok) return false;
	for (const stmt of (parsed.value.data as ProgramData).programStmts) {
		if (exportedName(stmt) == name) return true;
		const from = reexportSource(stmt, name);
		if (from == null) continue;
		if (from.names) return true;
		if (depth < REEXPORT_DEPTH_LIMIT && starTargetExports(system, path, from.source, name, stdPath, depth + 1)) return true;
	}
	return false;
}

interface Reexport {
	source: string;
	names: boolean;
}

// `export { name } from "m"` names it outright; `export * from "m"` exports it when `m` does.
function reexportSource(stmt: Node, name: string): Reexport | null {
	if (stmt.kind != NodeKind.ExportDecl) return null;
	const inner = (stmt.data as ExportDeclData).exportedDecl;
	if (inner == null || inner.kind != NodeKind.ImportDecl) return null;
	const d = inner.data as ImportDeclData;
	if (d.importNames.length == 1 && d.importNames[0] == "*") return d.importAliases[0] == "*" ? { source: d.importSource, names: false } : null;
	return d.importAliases.includes(name) ? { source: d.importSource, names: true } : null;
}

function starTargetExports(system: Readonly<System> | null, fromPath: string, source: string, name: string, stdPath: string, depth: int32): boolean {
	const base = source.startsWith("std/") ? runtimeRootOfStd(stdPath) + "/" + source : source.startsWith(".") ? normalize(join(dirname(fromPath), source)) : "";
	if (base == "") return false;
	const tierExt = fromPath.slice(stemOf(fromPath).length);
	for (const candidate of [base + ".ms", base + tierExt, base + "/index.ms", base + "/index" + tierExt]) {
		if (exists(system, candidate)) return exportsName(system, candidate, name, stdPath, depth);
	}
	return false;
}

function exportedName(stmt: Node): string {
	if (stmt.kind == NodeKind.DecoratedDecl) return exportedName((stmt.data as DecoratedDeclData).decoratedNode);
	return stmt.kind == NodeKind.ExportDecl ? declName((stmt.data as ExportDeclData).exportedDecl) : "";
}

function stemOf(modulePath: string): string {
	const dot = modulePath.lastIndexOf(".");
	return dot > modulePath.lastIndexOf("/") ? modulePath.slice(0, dot) : modulePath;
}

export function tiersDeclaring(system: Readonly<System> | null, modulePath: string, name: string, stdPath: string): string[] {
	const stem = stemOf(modulePath);
	const sharedByEveryBackend = modulePath.endsWith(".ms");
	const tiers: string[] = [];
	for (let i = 0; i < TIER_EXTENSIONS.length; i += 1) {
		const path = stem + TIER_EXTENSIONS[i];
		const declares = path == modulePath || exportsName(system, path, name, stdPath) || (sharedByEveryBackend && !exists(system, path));
		if (declares) tiers.push(TIER_NAMES[i]);
	}
	return tiers;
}

export function stdModuleName(modulePath: string, stdPath: string): string {
	const prefix = stdPath + "/";
	if (stdPath == "" || !modulePath.startsWith(prefix)) return "";
	let module = stemOf(modulePath.slice(prefix.length));
	if (module.endsWith("/index")) module = module.slice(0, module.length - "/index".length);
	return `std/${module}`;
}

// The qualified name a host callback is registered under: the declaring module and the declared
// name, with no signature, so one callback serves every overload and every instance of a generic.
export function hostRoutineKey(sym: Symbol, stdPath: string): string {
	const origin = sym.instantiatedFrom != null ? sym.instantiatedFrom : sym;
	if (origin.symbolKind != SymbolKind.Function || origin.modulePath == "") return "";
	const module = stdModuleName(origin.modulePath, stdPath);
	return module == "" ? "" : `${module}.${origin.name}`;
}

export function raiserRefusal(subject: string, reason: string, tiers: string[]): string {
	const where = tiers.length > 0 ? `; it runs on ${tiers.join(" and ")}` : "";
	return `${subject} cannot run on the Raiser: ${reason}${where}`;
}

test "tiersDeclaring names the C and JS tiers that export the routine and nothing for a name no tier has" {
	const stdPath = installedStdPath();
	const std = stdPath + "/";
	assert tiersDeclaring(null, std + "os/index.cms", "cpus", stdPath).join(",") == "C";
	assert tiersDeclaring(null, std + "os/index.rms", "cpus", stdPath).join(",") == "C";
	assert tiersDeclaring(null, std + "crypto/index.rms", "randomUUIDSync", stdPath).join(",") == "C,JS";
	assert tiersDeclaring(null, std + "core/promise/index.rms", "spawn", stdPath).join(",") == "C,JS";
	assert tiersDeclaring(null, std + "os/index.rms", "noSuchRoutine", stdPath).length == 0;
	assert stdModuleName(std + "crypto/blake2b/index.cms", stdPath) == "std/crypto/blake2b";
	assert stdModuleName("/elsewhere/os/index.cms", stdPath) == "";
	assert stdModuleName(std + "crypto/blake2b/index.cms", "/elsewhere/std") == "";
	assert stdModuleName("/elsewhere/std/crypto/blake2b/index.cms", "/elsewhere/std") == "std/crypto/blake2b";
	assert stdModuleName("/elsewhere/std/crypto/blake2b/index.cms", "") == "";
}
