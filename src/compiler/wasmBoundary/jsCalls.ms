import {
	Node,
	NodeKind,
	NodeFlag,
	Symbol,
	SymbolKind,
	Type,
	ProgramData,
	ExportDeclData,
	DecoratedDeclData,
	FunctionDeclData,
	VariableDeclData,
	ClassDeclData,
	ImportDeclData,
} from "../../ast/node";
import { ExportedSymInfo, isNativePattern } from "../../checker/context";
import { RoutineFlag, routineFlagSet } from "../../checker/symbol";
import { getParserDefines, setParserDefines } from "../../parser/context";
import { parseSource } from "../../parser/statements/validation";
import "../../parser/statements/core";
import { DefineTable } from "../defines";
import { BoundaryKind } from "./boundaryKinds";
import { BoundaryCallback, BoundaryRefusal, JsObjectOf, jsCallShape } from "./manifest";
import { JS_OBJECT_CLASS, jsCallName } from "./wasmSide";

export interface JsCall {
	modulePath: string;
	name: string;
	exported: boolean;
	native: string;
	callback: BoundaryCallback;
}

export interface JsOnlyDecl {
	modulePath: string;
	decl: Node;
	exported: boolean;
}

interface BareDecl {
	decl: Node;
	exported: boolean;
}

function bareDecl(stmt: Node): BareDecl {
	let decl = stmt;
	let exported = false;
	while (true) {
		if (decl.kind == NodeKind.DecoratedDecl) {
			decl = (decl.data as DecoratedDeclData).decoratedNode;
		} else if (decl.kind == NodeKind.ExportDecl) {
			exported = true;
			decl = (decl.data as ExportDeclData).exportedDecl;
		} else {
			return { decl, exported };
		}
	}
}

export function noteJsOnlyDecls(
	program: Node,
	modulePath: string,
	out: HashMap<Node, JsOnlyDecl>,
): void {
	for (const stmt of (program.data as ProgramData).programStmts) {
		if (!stmt.flags.has(NodeFlag.WhenPicked)) continue;
		const bare = bareDecl(stmt);
		out.set(bare.decl, { modulePath, decl: bare.decl, exported: bare.exported });
	}
}

function boundNames(decl: Node): string[] {
	return match (decl.kind) {
		NodeKind.FunctionDecl => [(decl.data as FunctionDeclData).fnName],
		NodeKind.ClassDecl => [(decl.data as ClassDeclData).className],
		NodeKind.VariableDecl => [(decl.data as VariableDeclData).declName],
		NodeKind.ImportDecl => (decl.data as ImportDeclData).importAliases,
		_ => [],
	};
}

export function namesDeclaredUnder(
	source: string,
	defines: DefineTable,
): Result<string[], string> {
	const saved = getParserDefines();
	setParserDefines(defines);
	try {
		const parsed = parseSource(source);
		if (!parsed.ok) return Result.err(parsed.error);
		const names: string[] = [];
		for (const stmt of (parsed.value.data as ProgramData).programStmts) {
			for (const name of boundNames(bareDecl(stmt).decl)) names.push(name);
		}
		return Result.ok(names);
	} finally {
		setParserDefines(saved);
	}
}

function declName(decl: Node): string {
	const names = boundNames(decl);
	return names.length > 0 ? names[0] : "a declaration";
}

function isExternFunction(decl: Node): boolean {
	return decl.kind == NodeKind.FunctionDecl
		&& routineFlagSet((decl.data as FunctionDeclData).fnFlags).has(RoutineFlag.Extern);
}

export interface JsObjectClass {
	modulePath: string;
	name: string;
	exported: boolean;
	sym: Symbol;
}

export interface JsObjectFinder {
	classOf: JsObjectOf;
	found: JsObjectClass[];
}

export function jsObjectFinder(
	wasmNamesOf: (modulePath: string) => Result<string[], string>,
	jsOnlyOf: (sym: Symbol, decl: Node) => JsOnlyDecl | null,
): JsObjectFinder {
	const found: JsObjectClass[] = [];
	const classOf = (t: Type): string | null => {
		const sym = t.sym;
		if (sym == null || sym!.symbolKind != SymbolKind.Class) return null;
		const decl = sym!.declNode;
		if (decl == null || !decl!.flags.has(NodeFlag.ExternC)) return null;
		const only = jsOnlyOf(sym!, decl!);
		if (only == null) return null;
		const inWasm = wasmNamesOf(only!.modulePath);
		if (!inWasm.ok || inWasm.value.includes(sym!.name)) return null;
		if (!found.some((o) => o.sym == sym!)) {
			found.push({ modulePath: only!.modulePath, name: sym!.name, exported: only!.exported, sym: sym! });
		}
		return sym!.name;
	};
	return { classOf, found };
}

export interface JsCallPlan {
	calls: JsCall[];
	errors: BoundaryRefusal[];
}

export function planJsCalls(
	reached: JsOnlyDecl[],
	entryPath: string,
	wasmNamesOf: (modulePath: string) => Result<string[], string>,
	jsObjectOf: JsObjectOf | null = null,
	exportsOf: (modulePath: string) => ExportedSymInfo[] = (modulePath: string): ExportedSymInfo[] => [],
): JsCallPlan {
	const plan: JsCallPlan = { calls: [], errors: [] };
	for (const r of reached) {
		const at = r.decl.location;
		const refuse = (code: string, message: string): void => {
			plan.errors.push({ file: r.modulePath, code, message, line: at.line, column: at.column, endLine: at.endLine, endColumn: at.endColumn });
		};
		const name = declName(r.decl);
		const inWasm = wasmNamesOf(r.modulePath);
		if (!inWasm.ok) {
			refuse("js-only-parse", `internal: '${r.modulePath}' does not parse for the wasm half: ${inWasm.error}`);
			continue;
		}
		if (inWasm.value.includes(name)) continue;
		const sym = r.decl.resolvedSym;
		if (!isExternFunction(r.decl) || sym == null) {
			refuse(
				"js-only",
				`'${name}' in '${r.modulePath}' cannot cross the JS/wasm boundary: `
					+ "wasm-placed code uses it, and its 'when' declares it for JS only, "
					+ "where wasm calls only an extern function: declare it for the wasm "
					+ "half in the same 'when' chain, or use it from JS-side code",
			);
			continue;
		}
		const shape = jsCallShape(r.modulePath, entryPath, sym!, at, jsObjectOf, exportsOf(r.modulePath));
		for (const e of shape.errors) plan.errors.push(e);
		if (shape.callback == null) continue;
		plan.calls.push({
			modulePath: r.modulePath,
			name,
			exported: r.exported,
			native: sym!.nativeName,
			callback: shape.callback!,
		});
	}
	return plan;
}

function nativeCallJs(native: string, args: string[]): string {
	if (!isNativePattern(native)) return `${native}(${args.join(", ")})`;
	let out = "";
	let next = 0;
	for (let i = 0; i < native.length; i += 1) {
		const ch = native.charAt(i);
		if (ch == "#") {
			out += args[next];
			next += 1;
		} else if (ch == "@") {
			out += args.slice(next).join(", ");
			next = args.length;
		} else if (ch == "\x1f") {
			out += "#";
		} else if (ch == "\x1d") {
			out += "@";
		} else {
			out += ch;
		}
	}
	return out;
}

export function jsCallTarget(c: JsCall): string {
	const args: string[] = [];
	for (let i = 0; i < c.callback.params.length; i += 1) args.push(`a${i}`);
	return `((${args.join(", ")}) => (${nativeCallJs(c.native, args)}))`;
}

export interface PlanAppend {
	modulePath: string;
	source: string;
}

const APPEND_TAG = "@append";

export function jsCallAppends(
	calls: JsCall[],
	callsModule: string,
	objects: JsObjectClass[] = [],
): PlanAppend[] {
	const appends: PlanAppend[] = [];
	const bind = (modulePath: string, exported: boolean, from: string, name: string): void => {
		const bound = `${exported ? "export" : "import"} { ${from} as ${name} } from "${callsModule}";`;
		const own = appends.find((a) => a.modulePath == modulePath);
		if (own != null) own!.source += " " + bound;
		else appends.push({ modulePath, source: bound });
	};
	for (const o of objects) bind(o.modulePath, o.exported, JS_OBJECT_CLASS, o.name);
	for (let i = 0; i < calls.length; i += 1) {
		bind(calls[i].modulePath, calls[i].exported, jsCallName(i as int32), calls[i].name);
	}
	return appends;
}

export function encodeAppends(appends: PlanAppend[]): string {
	let text = "";
	for (const a of appends) text += `${APPEND_TAG}\t${a.modulePath}\t${a.source}\n`;
	return text;
}

export interface WasmPlan {
	thunks: string;
	appends: PlanAppend[];
}

export function splitPlan(text: string): WasmPlan {
	const plan: WasmPlan = { thunks: "", appends: [] };
	for (const line of text.split("\n")) {
		if (!line.startsWith(APPEND_TAG + "\t")) {
			plan.thunks += line + "\n";
			continue;
		}
		const f = line.split("\t");
		plan.appends.push({ modulePath: f[1], source: f.slice(2).join("\t") });
	}
	return plan;
}

function resultOnly(result: BoundaryKind, signature: string): BoundaryCallback {
	return {
		params: [],
		nullables: [],
		elements: [],
		modes: [],
		enums: [],
		result,
		resultEnum: null,
		signature,
	};
}

test "a JS pattern becomes a function of its arguments" {
	const cb = resultOnly(BoundaryKind.I32, "i_");
	assert nativeCallJs("Math.hypot(#, #)", ["a0", "a1"]) == "Math.hypot(a0, a1)";
	assert nativeCallJs("Number.isInteger", ["a0"]) == "Number.isInteger(a0)";
	assert nativeCallJs("f(#, [@])", ["a0", "a1", "a2"]) == "f(a0, [a1, a2])";
	assert nativeCallJs("#.\x1fsize + '\x1d'", ["a0"]) == "a0.#size + '@'";
	const call: JsCall = { modulePath: "m.ms", name: "answer", exported: false, native: "(40 + 2)", callback: cb };
	assert jsCallTarget(call) == "(() => ((40 + 2)))";
}

test "the wasm half declares what its own 'when' branches pick" {
	const source = [
		"when (js) {",
		"\textern function now(): float64 from \"performance.now()\";",
		"\textern function twin(): int32 from \"(1)\";",
		"} else {",
		"\tfunction twin(): int32 { return 1; }",
		"}",
		"export function plain(): void {}",
	].join("\n");
	const js = createDefineTable();
	initDefines(js, "js", "linux", "amd64", "manual", 0);
	const c = createDefineTable();
	initDefines(c, "c", "emcc", "wasm32", "drc", 0);
	const forJs = namesDeclaredUnder(source, js);
	const forWasm = namesDeclaredUnder(source, c);
	assert forJs.ok && forWasm.ok;
	assert forJs.value.join(",") == "now,twin,plain";
	assert forWasm.value.join(",") == "twin,plain";
}

test "a plan carries module appends beside the initializer lines" {
	const cb = resultOnly(BoundaryKind.I32, "i_");
	const calls: JsCall[] = [
		{ modulePath: "/p/a.ms", name: "now", exported: false, native: "now", callback: cb },
		{ modulePath: "/p/b.ms", name: "clamp", exported: true, native: "clamp", callback: cb },
		{ modulePath: "/p/a.ms", name: "tick", exported: false, native: "tick", callback: cb },
	];
	const appends = jsCallAppends(calls, "/s/msbJsCalls.ms");
	assert appends.length == 2;
	assert appends[0].source == "import { msbJs0 as now } from \"/s/msbJsCalls.ms\"; "
		+ "import { msbJs2 as tick } from \"/s/msbJsCalls.ms\";";
	assert appends[1].source == "export { msbJs1 as clamp } from \"/s/msbJsCalls.ms\";";
	const plan = splitPlan("/p/m.ms\t0\tx\t0\t\n" + encodeAppends(appends));
	assert plan.thunks == "/p/m.ms\t0\tx\t0\t\n\n";
	assert plan.appends.length == 2 && plan.appends[1].source == appends[1].source;
}

import { createDefineTable, initDefines } from "../defines";
