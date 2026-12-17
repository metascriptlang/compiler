// The pack a build reads back holds what the fresh check of the std tree produced: every scope
// symbol with its type, flags and overloads, its declaration tree down to the macro bodies, and
// the tables the checker consults (extensions, interfaces, module scopes, module exports, compiler
// functions), so a std module a macro loads later resolves its imports as it does without a pack.
import { env } from "std/process";
import { join } from "std/fs/path";
import { readFile, removeAll } from "std/fs";
import { Symbol, Type, NodeKind } from "../../ast/node";
import { pkDumpNode } from "../../ast/fieldspec";
import { CheckerContext, extensionsOf, createDispatchRegistry, dispatchEntryCount, dispatchOverridesFor, startDispatchCapture, endDispatchCapture, resetDispatchRegistry } from "../../checker/context";
import { identName } from "../../checker/idents";
import { checkPreludeFromSource, checkProgram, loadPreludeStdModule } from "../../checker/checkPass";
import { typeDisplayName } from "../../checker/types";
import { lookupSymbol } from "../../checker/symbol";
import { parseSource } from "../../parser/statements/validation";
import { writePreludePack, tryLoadPreludePack, packRoot, emptyPreludeTables } from "../../checker/preludePack";
import { resolveRuntimeDir } from "../../utils/path";
import { checkedRowPayload, publishRows } from "../../utils/stampDirs";
import { createDefineTable } from "../../compiler/defines";

const STAMP = "pack-parity-stamp";
const KEY = "pack-parity-key";

function typeText(t: Type | null, depth: int32): string {
	if (t == null) return "null";
	let s = `${t.kind as int32}:${t.typeFlags as uint32}:${t.typeValue}:${t.callConv as int32}:${t.typeName}:${t.typeNames != null ? t.typeNames.join("|") : ""}`;
	if (depth == 0) return s;
	s = s + "(";
	if (t.typeChildren != null) {
		for (const c of t.typeChildren) s = s + typeText(c, depth - 1) + ",";
	}
	s = s + `)ret=${typeText(t.typeReturn, depth - 1)}extra=${typeText(t.typeExtra, depth - 1)}sym=${t.sym != null ? t.sym.name : "-"}`;
	return s;
}

function symText(s: Symbol): string {
	let text = `${s.name}|${s.symbolKind as int32}|${s.state as int32}|${s.symFlags as uint64}|${s.modulePath}|${s.nativeName}|${s.exportName}|${s.builtinKind}|${s.headerPath}|${s.jsModulePath}|${s.overloadIdx}|${s.disamb}|${s.mutatedParams}|${s.duVariantSlot}|${s.location.line}:${s.location.column}`;
	text = text + `|t=${typeText(s.symbolType, 3)}|tps=`;
	if (s.typeParams != null) {
		for (const tp of s.typeParams) text = text + typeText(tp, 1) + ";";
	}
	text = text + "|ovl=";
	if (s.overloads != null) {
		for (const o of s.overloads) text = text + `${o.name}/${o.symFlags as uint64};`;
	}
	text = text + "|static=";
	if (s.staticFields != null) {
		for (const f of s.staticFields) text = text + `${f.name};`;
	}
	text = text + `|owner=${s.staticOwner != null ? s.staticOwner.name : "-"}|decl=${pkDumpNode(s.declNode)}|dp=`;
	if (s.defaultParams != null) {
		for (const d of s.defaultParams) text = text + pkDumpNode(d) + ";";
	}
	return text;
}

function namesOf(members: Symbol[]): string {
	let text = "";
	for (const m of members) text = text + `${m.name}/${m.symFlags as uint64};`;
	return text;
}

function absentLocationAsZero(text: string): string {
	return text.replaceAll("L-;", "L0,0,0,0;");
}

function sameScopeText(ctx: CheckerContext): string[] {
	const rows: string[] = [];
	const scope = ctx.table.current.symbols;
	for (const id of scope.keys()) {
		const s = scope.get(id);
		if (s != null) rows.push(`${identName(ctx.table.identCache, id)}=>${absentLocationAsZero(symText(s))}`);
	}
	rows.sort();
	return rows;
}

function tableRows(ctx: CheckerContext): string[] {
	const rows: string[] = [];
	if (ctx.extensionRegistry != null) {
		for (const e of extensionsOf(ctx.extensionRegistry)) rows.push(`ext|${e.methodName}|${e.sourcePath}|${e.isStatic}|${e.scopeDepth as int32}|${e.sym != null ? e.sym.name : "-"}`);
	}
	for (const spec of ctx.preludeInterf.keys()) {
		const members = ctx.preludeInterf.get(spec);
		rows.push(`interf|${spec}|${members != null ? namesOf(members) : "-"}`);
	}
	for (const path of ctx.preludeModuleScopes.keys()) {
		const members = ctx.preludeModuleScopes.get(path);
		rows.push(`scope|${path}|${members != null ? members.length : -1}`);
		if (members != null) {
			for (const m of members) rows.push(`member|${absentLocationAsZero(symText(m))}`);
		}
	}
	for (const name of ctx.compilerFuncs.keys()) {
		const s = ctx.compilerFuncs.get(name);
		rows.push(`cfn|${name}|${s != null ? s.name : "-"}`);
	}
	for (const path of ctx.ownModules) rows.push(`own|${path}`);
	for (const entry of ctx.exportRegistry.entries) {
		for (const info of entry.symbols) {
			rows.push(`export|${entry.modulePath}|${info.name}|${info.sym.name}/${info.sym.symFlags as uint64}|${typeText(info.sym.symbolType, 2)}|ext=${info.ext != null ? info.ext.methodName : "-"}|conv=${typeText(info.converterTargetType, 1)}`);
		}
	}
	rows.push(`counts|${ctx.importSet.size}|${ctx.interfSet.size}|${ctx.interf.length}|${ctx.converterTargetTypes.size}|${ctx.preludeExports.size}`);
	rows.push(`dir|${ctx.includeDirectives}|${ctx.compilerFlags}|${ctx.compileDirectives}`);
	rows.sort();
	return rows;
}

function firstMismatch(fresh: string[], loaded: string[]): string {
	if (fresh.length != loaded.length) return `row count ${fresh.length} against ${loaded.length}`;
	for (let i = 0; i < fresh.length; i += 1) {
		if (fresh[i] == loaded[i]) continue;
		let at = 0;
		while (at < fresh[i].length && at < loaded[i].length && fresh[i].charCodeAt(at) == loaded[i].charCodeAt(at)) at += 1;
		const from = at > 80 ? at - 80 : 0;
		return `row ${i} differs at ${at}: ${fresh[i].slice(from, at + 80)} against ${loaded[i].slice(from, at + 80)}`;
	}
	return "";
}

test "a pack read back holds the symbols, types, declaration trees and tables of the fresh prelude check" {
	const prevHome = env.get("HOME");
	env.set("HOME", `out/test/preludePackParity.${performance.now()}`);
	try {
		assert packRoot() != "";
		const fresh = checkPreludeFromSource(join(resolveRuntimeDir(), "std"), ".rms", createDefineTable());
		writePreludePack(KEY, STAMP, "", fresh, emptyPreludeTables());
		const path = `${packRoot()}/${KEY}.pk`;
		const loaded = tryLoadPreludePack(KEY, STAMP, "");
		assert loaded != null, `the pack at ${path} did not load`;
		assert fresh.table.current.symbols.size > 100;
		const scopeDiff = firstMismatch(sameScopeText(fresh), sameScopeText(loaded));
		assert scopeDiff == "", scopeDiff;
		const tableDiff = firstMismatch(tableRows(fresh), tableRows(loaded));
		assert tableDiff == "", tableDiff;

		const text = checkedRowPayload(try readFile(path) catch "") ?? "";
		const lines = text.split("\n");
		let swapped = false;
		for (let i = 0; i < lines.length; i += 1) {
			if (!lines[i].startsWith("N\t")) continue;
			const f = lines[i].split("\t");
			if (f.length < 22 || f[2] != `${NodeKind.BinaryExpr as int32}`) continue;
			const tmp = f[20];
			f[20] = f[21];
			f[21] = tmp;
			if (f[20] == f[21]) continue;
			lines[i] = f.join("\t");
			swapped = true;
		}
		assert swapped, "no binary-expression row to damage";
		publishRows(path, lines.join("\n"));
		const damaged = tryLoadPreludePack(KEY, STAMP, "");
		assert damaged != null;
		const damage = firstMismatch(sameScopeText(fresh), sameScopeText(damaged)) + firstMismatch(tableRows(fresh), tableRows(damaged));
		assert damage != "", "a pack with two operands swapped matched the fresh check";
	} finally {
		const home = env.get("HOME");
		if (prevHome == "") env.delete("HOME");
		else env.set("HOME", prevHome);
		removeAll(home);
	}
}

function routineShapeIn(ctx: CheckerContext, moduleSuffix: string, name: string): string {
	for (const path of ctx.preludeModuleScopes.keys()) {
		if (!path.endsWith(moduleSuffix)) continue;
		for (const s of ctx.preludeModuleScopes.get(path) ?? []) {
			const t = s.symbolType;
			if (s.name == name && t != null) return `(${t.typeChildren.map((p: Type): string => typeDisplayName(p)).join(", ")}) => ${typeDisplayName(t.typeReturn)}`;
		}
	}
	return `no ${name} in ${moduleSuffix}`;
}

test "a std module loaded after the pack resolves its imports as it does after the fresh check" {
	const prevHome = env.get("HOME");
	env.set("HOME", `out/test/preludePackLateModule.${performance.now()}`);
	try {
		const std = join(resolveRuntimeDir(), "std");
		const fresh = checkPreludeFromSource(std, ".rms", createDefineTable());
		writePreludePack(KEY, STAMP, "", fresh, emptyPreludeTables());
		const loaded = tryLoadPreludePack(KEY, STAMP, "");
		assert loaded != null;
		loadPreludeStdModule(fresh, "std/fs", std, ".rms");
		loadPreludeStdModule(loaded, "std/fs", std, ".rms");
		const want = routineShapeIn(fresh, "/fs/index.rms", "readFileBytes");
		assert want == "(string) => Result<Buffer, IoError>", want;
		const got = routineShapeIn(loaded, "/fs/index.rms", "readFileBytes");
		assert got == want, `after the pack: ${got}, after the fresh check: ${want}`;
	} finally {
		const home = env.get("HOME");
		if (prevHome == "") env.delete("HOME");
		else env.set("HOME", prevHome);
		removeAll(home);
	}
}

test "a prelude pack replays dispatch into independent compilation owners" {
	const prevRoot = env.get("MSC_GLOBAL_CACHE_DIR");
	const prevDisabled = env.get("MSC_NO_GLOBAL_CACHE");
	const root = `out/test/dispatchOwnerPack.${performance.now()}`;
	env.set("MSC_GLOBAL_CACHE_DIR", root);
	env.delete("MSC_NO_GLOBAL_CACHE");
	try {
		assert packRoot() != "";
		const parsed = parseSource(
			"export class Base { value(): int32 { return 1; } }\n" +
			"export class Child extends Base { override value(): int32 { return 2; } }", createDefineTable());
		assert parsed.ok;
		const source = createDispatchRegistry();
		const outer = startDispatchCapture(source);
		const fresh = checkProgram(parsed.value, source);
		const tables = emptyPreludeTables();
		tables.dispatch = endDispatchCapture(source, outer);
		assert fresh.errors.length == 0;
		const count = dispatchEntryCount(source);
		assert count >= 2;
		writePreludePack(KEY + "-dispatch", STAMP, "", fresh, tables);
		const owners = [createDispatchRegistry(), createDispatchRegistry()];
		for (const owner of owners) {
			const loaded = tryLoadPreludePack(KEY + "-dispatch", STAMP, "", owner);
			assert loaded != null;
			assert loaded.dispatchRegistry == owner;
			assert dispatchEntryCount(owner) == count;
			const base = lookupSymbol(loaded.table, "Base");
			assert base != null;
			assert dispatchOverridesFor(owner, base, "value").length == 1;
		}
		resetDispatchRegistry(owners[0]);
		assert dispatchEntryCount(owners[0]) == 0;
		assert dispatchEntryCount(owners[1]) == count;
		assert dispatchEntryCount(source) == count;
	} finally {
		if (prevRoot == "") env.delete("MSC_GLOBAL_CACHE_DIR");
		else env.set("MSC_GLOBAL_CACHE_DIR", prevRoot);
		if (prevDisabled == "") env.delete("MSC_NO_GLOBAL_CACHE");
		else env.set("MSC_NO_GLOBAL_CACHE", prevDisabled);
		removeAll(root);
	}
}
