import {
	Node,
	NodeKind,
	NodeFlag,
	Symbol,
	SymbolKind,
	Type,
	TypeKind,
	ProgramData,
	ExportDeclData,
	DecoratedDeclData,
	FunctionDeclData,
	VariableDeclData,
	ClassDeclData,
	TypeAliasDeclData,
	EnumDeclData,
	InterfaceDeclData,
	ImportDeclData,
	SourceLocation,
} from "../../ast/node";
import { InstantiationState } from "../../checker/instantiationState";
import { ExportedSymInfo, isNativePattern } from "../../checker/context";
import { RoutineFlag, routineFlagSet, parentClassSymOf } from "../../checker/symbol";
import { createFunction } from "../../checker/types";
import { jsMethodMemberName } from "../../codegen/js/expressions";
import { parseSource } from "../../parser/statements/validation";
import "../../parser/statements/core";
import { exists, readFile } from "std/fs";
import { forEachChild } from "../../ast/visitor";
import { DefineTable } from "../defines";
import { createDefaultConfig, Backend } from "../../module/resolver";
import { BoundaryKind } from "./boundaryKinds";
import { BoundaryCallback, BoundaryMode, BoundaryRefusal, HeldAccess, JsObjectOf, closureKeyOf, isKeptType, jsCallShape, jsCallShapeOf } from "./manifest";
import { GLUE_NAMES, ObjectView, jsCallName, viewClassOf } from "./wasmSide";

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

const JS_ONLY_FILE = ".jms";
const WASM_HALF_FILES = createDefaultConfig(Backend.Wasm, "").extensions;

function isJsOnlyFile(modulePath: string): boolean {
	return modulePath.endsWith(JS_ONLY_FILE);
}

export interface WasmPlace {
	path: string;
	created: boolean;
}

export function wasmPlaceOf(
	modulePath: string,
	siblingExists: (path: string) => boolean = exists,
): WasmPlace {
	if (!isJsOnlyFile(modulePath)) return { path: modulePath, created: false };
	const stem = modulePath.slice(0, modulePath.length - JS_ONLY_FILE.length);
	for (const ext of WASM_HALF_FILES) {
		if (siblingExists(stem + ext)) return { path: stem + ext, created: false };
	}
	return { path: stem + ".ms", created: true };
}

export function wasmNamesOfModule(
	modulePath: string,
	source: string,
	defines: DefineTable,
): Result<string[], string> {
	if (!isJsOnlyFile(modulePath)) return namesDeclaredUnder(source, defines);
	const place = wasmPlaceOf(modulePath);
	if (place.created) return Result.ok([]);
	const text = readFile(place.path);
	if (!text.ok) return Result.err(`cannot read ${place.path}: ${text.error.message}`);
	return namesDeclaredUnder(text.value, defines);
}

export function noteJsOnlyDecls(
	program: Node,
	modulePath: string,
	out: HashMap<Node, JsOnlyDecl>,
): void {
	const whole = isJsOnlyFile(modulePath);
	for (const stmt of (program.data as ProgramData).programStmts) {
		if (!whole && !stmt.flags.has(NodeFlag.WhenPicked)) continue;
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
	const parsed = parseSource(source, defines);
	if (!parsed.ok) return Result.err(parsed.error);
	const names: string[] = [];
	for (const stmt of (parsed.value.data as ProgramData).programStmts) {
		for (const name of boundNames(bareDecl(stmt).decl)) names.push(name);
	}
	return Result.ok(names);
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
	heldOf: (sym: Symbol) => JsObjectClass | null;
	found: JsObjectClass[];
}

export function jsObjectFinder(
	wasmNamesOf: (modulePath: string) => Result<string[], string>,
	jsOnlyOf: (sym: Symbol, decl: Node) => JsOnlyDecl | null,
): JsObjectFinder {
	const found: JsObjectClass[] = [];
	const heldOf = (sym: Symbol): JsObjectClass | null => {
		if (sym.symbolKind != SymbolKind.Class) return null;
		const decl = sym.declNode;
		if (decl == null || !decl!.flags.has(NodeFlag.ExternC)) return null;
		const only = jsOnlyOf(sym, decl!);
		if (only == null) return null;
		const inWasm = wasmNamesOf(only!.modulePath);
		if (!inWasm.ok || inWasm.value.includes(sym.name)) return null;
		const known = found.find((o) => o.sym == sym);
		if (known != null) return known;
		const made: JsObjectClass = { modulePath: only!.modulePath, name: sym.name, exported: only!.exported, sym };
		found.push(made);
		return made;
	};
	const classOf = (t: Type): string | null => {
		const sym = t.sym;
		if (sym == null) return null;
		const held = heldOf(sym!);
		return held == null ? null : held!.name;
	};
	return { classOf, heldOf, found };
}

export function objectViews(finder: JsObjectFinder): ObjectView[] {
	const parentOf = (o: JsObjectClass): JsObjectClass | null => {
		const parent = parentClassSymOf(o.sym);
		return parent == null ? null : finder.heldOf(parent);
	};
	for (let i = 0; i < finder.found.length; i += 1) parentOf(finder.found[i]);
	return finder.found.map((o): ObjectView => {
		const parent = parentOf(o);
		return { name: o.name, parent: parent == null ? null : parent!.name };
	});
}

export interface HeldUse {
	cls: Symbol;
	access: HeldAccess;
	property: string;
	method: Symbol | null;
	valueType: Type | null;
	file: string;
	at: SourceLocation;
}

function heldNative(use: HeldUse): string {
	const name = use.cls.name;
	const sym = use.method;
	if (use.access == HeldAccess.Get) return `#.${use.property}`;
	if (use.access == HeldAccess.Set) return `(#.${use.property} = #)`;
	const pattern = sym != null && sym!.nativeName != "" && isNativePattern(sym!.nativeName);
	if (use.access == HeldAccess.New) return `new ${name}(@)`;
	const member = sym == null ? use.property : jsMethodMemberName(use.property, sym);
	if (pattern) return sym!.nativeName;
	return use.access == HeldAccess.Static ? `${name}.${member}(@)` : `#.${member}(@)`;
}

function heldShapeType(use: HeldUse): Type | null {
	const owner = use.cls.symbolType;
	if (owner == null) return null;
	if (use.access == HeldAccess.Get) return createFunction([owner!], ["this"], use.valueType);
	if (use.access == HeldAccess.Set) return createFunction([owner!, use.valueType!], ["this", "value"], null);
	const sym = use.method;
	if (use.access == HeldAccess.New) {
		const children: Type[] = [];
		const names: string[] = [];
		if (sym != null && sym!.symbolType != null) {
			const t = sym!.symbolType!;
			for (let i = 0; i < t.typeChildren.length; i += 1) {
				if (i == 0 && t.typeNames[i] == "this") continue;
				children.push(t.typeChildren[i]);
				names.push(t.typeNames[i]);
			}
		}
		return createFunction(children, names, owner!);
	}
	if (sym == null || sym!.symbolType == null) return null;
	const t = sym!.symbolType!;
	if (use.access == HeldAccess.Static || (t.typeNames.length > 0 && t.typeNames[0] == "this")) return t;
	return createFunction([owner!, ...t.typeChildren], ["this", ...t.typeNames], t.typeReturn);
}

function planHeldCalls(instantiation: InstantiationState, plan: JsCallPlan, uses: HeldUse[], finder: JsObjectFinder, entryPath: string): void {
	const done: string[] = [];
	for (const use of uses) {
		const held = finder.heldOf(use.cls);
		if (held == null) {
			plan.errors.push({ file: use.file, code: "js-object-member", message: `'${use.property}' is declared by '${use.cls.name}', which is not a JS class declared for JS only`, line: use.at.line, column: use.at.column, endLine: use.at.endLine, endColumn: use.at.endColumn });
			continue;
		}
		const key = `${use.cls.name}\n${use.access}\n${use.property}`;
		if (done.includes(key)) continue;
		done.push(key);
		const type = heldShapeType(use);
		const shown = use.access == HeldAccess.New ? `new ${use.cls.name}` : `${use.cls.name}.${use.property}`;
		if (type == null) {
			plan.errors.push({ file: use.file, code: "js-object-member", message: `'${shown}' has no declared signature wasm can call`, line: use.at.line, column: use.at.column, endLine: use.at.endLine, endColumn: use.at.endColumn });
			continue;
		}
		if (use.access == HeldAccess.Set && type!.typeChildren.some((ch) => isKeptType(ch))) {
			plan.errors.push({ file: use.file, code: "js-object-member", message: `'${shown}' cannot cross the JS/wasm boundary: it stores a JsFunction in a JS field, which is not supported yet: declare an extern method that takes it until field writes are designed`, line: use.at.line, column: use.at.column, endLine: use.at.endLine, endColumn: use.at.endColumn });
			continue;
		}
		if (use.access == HeldAccess.Set && type!.typeChildren.some((ch) => ch.kind == TypeKind.Function)) {
			plan.errors.push({ file: use.file, code: "js-object-member", message: `'${shown}' cannot cross the JS/wasm boundary: it stores a function in a JS field, and a closure is lent to a JS function for the call only, so a field would keep it after the call: pass the function to a JS function that calls it`, line: use.at.line, column: use.at.column, endLine: use.at.endLine, endColumn: use.at.endColumn });
			continue;
		}
		const overloaded = use.method != null && use.method!.overloads.length > 0;
		const shape = jsCallShapeOf(instantiation, held!.modulePath, entryPath, shown, type, overloaded, use.at, finder.classOf, [], use.access != HeldAccess.Set);
		for (const e of shape.errors) plan.errors.push(e);
		if (shape.callback == null) continue;
		shape.callback!.held = { cls: use.cls.name, access: use.access, name: use.property };
		plan.calls.push({
			modulePath: held!.modulePath,
			name: shown,
			exported: false,
			native: heldNative(use),
			callback: shape.callback!,
		});
	}
}

function planKindCall(plan: JsCallPlan, views: ObjectView[], modulePath: string): void {
	const related = (v: ObjectView): boolean => v.parent != null || views.some((o) => o.parent == v.name);
	const tested: ObjectView[] = views.filter(related);
	if (tested.length == 0) return;
	const depthOf = (v: ObjectView): int32 => {
		let depth = 0;
		let at: ObjectView | null = v;
		while (at != null && at!.parent != null && depth < 64) {
			const parent = at!.parent;
			at = views.find((o) => o.name == parent) ?? null;
			depth += 1;
		}
		return depth as int32;
	};
	tested.sort((a, b) => depthOf(b) - depthOf(a));
	let chain = "";
	for (const v of tested) {
		chain += `(typeof ${v.name} === 'function' && v instanceof ${v.name}) ? ${views.indexOf(v) + 1} : `;
	}
	const callback: BoundaryCallback = {
		params: [BoundaryKind.I32],
		nullables: [false],
		elements: [BoundaryKind.Void],
		modes: [BoundaryMode.Copied],
		enums: [null],
		result: BoundaryKind.I32,
		resultEnum: null,
		resultNullable: false,
		resultAwaited: false,
		objects: [tested[0].name],
		held: { cls: "", access: HeldAccess.Kind, name: "" },
		signature: "i_i",
	};
	plan.calls.push({
		modulePath,
		name: "msbKind",
		exported: false,
		native: `((v) => ${chain}0)(#)`,
		callback,
	});
}

export interface JsStub {
	modulePath: string;
	exported: boolean;
	name: string;
	source: string;
}

export interface JsCallPlan {
	calls: JsCall[];
	errors: BoundaryRefusal[];
	stubs: JsStub[];
}

export function planJsCalls(
	instantiation: InstantiationState,
	reached: JsOnlyDecl[],
	entryPath: string,
	wasmNamesOf: (modulePath: string) => Result<string[], string>,
	jsObjectOf: JsObjectOf | null = null,
	exportsOf: (modulePath: string) => ExportedSymInfo[] = (modulePath: string): ExportedSymInfo[] => [],
	uses: HeldUse[] = [],
	finder: JsObjectFinder | null = null,
): JsCallPlan {
	const plan: JsCallPlan = { calls: [], errors: [], stubs: [] };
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
		if (finder != null && sym != null && finder!.heldOf(sym!) != null) continue;
		if (!isExternFunction(r.decl) || sym == null) {
			refuse(
				"js-only",
				`'${name}' in '${r.modulePath}' cannot cross the JS/wasm boundary: `
					+ (isJsOnlyFile(r.modulePath)
						? "wasm-placed code uses it, and its module is JS-only by its file, "
							+ "where wasm calls only an extern function: declare it for the wasm "
							+ "half in a '.cms' or '.ms' sibling of the module, make it an extern "
							+ "function, or use it from JS-side code"
						: "wasm-placed code uses it, and its 'when' declares it for JS only, "
							+ "where wasm calls only an extern function: declare it for the wasm "
							+ "half in the same 'when' chain, or use it from JS-side code"),
			);
			continue;
		}
		const shape = jsCallShape(instantiation, r.modulePath, entryPath, sym!, at, jsObjectOf, isJsOnlyFile(r.modulePath) ? [] : exportsOf(r.modulePath));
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
	if (finder != null) {
		for (const o of finder!.found) {
			if (!GLUE_NAMES.includes(o.name) && !o.name.startsWith("msb")) continue;
			const at = o.sym.declNode!.location;
			plan.errors.push({ file: o.modulePath, code: "js-object-name", message: `'${o.name}' is a JS class wasm-placed code holds, and the wasm half names the class it makes for it '${o.name}' beside its own helpers: rename the declaration`, line: at.line, column: at.column, endLine: at.endLine, endColumn: at.endColumn });
		}
		planHeldCalls(instantiation, plan, uses, finder!, entryPath);
		const views = objectViews(finder!);
		if (finder!.found.length > 0) planKindCall(plan, views, finder!.found[0].modulePath);
	}
	return plan;
}

function copiesOnly(c: BoundaryCallback): boolean {
	return c.resultAwaited != true
		&& (c.closures == null || c.closures!.every((k) => k == null));
}

const STUBBABLE_FLAGS = ["extern", "overload", "inline", "noinline"];

function isWordChar(ch: string): boolean {
	return ch == "_" || ch == "$" || (ch >= "0" && ch <= "9") || (ch >= "a" && ch <= "z") || (ch >= "A" && ch <= "Z");
}

function isPlainName(text: string, allowRest: boolean): boolean {
	const word = allowRest && text.startsWith("...") ? text.slice(3) : text;
	if (word == "" || (word.charAt(0) >= "0" && word.charAt(0) <= "9")) return false;
	for (let i = 0; i < word.length; i += 1) if (!isWordChar(word.charAt(i))) return false;
	return true;
}

function typeDeclName(decl: Node): string {
	return match (decl.kind) {
		NodeKind.ClassDecl => (decl.data as ClassDeclData).className,
		NodeKind.TypeAliasDecl => (decl.data as TypeAliasDeclData).aliasName,
		NodeKind.EnumDecl => (decl.data as EnumDeclData).enumName,
		NodeKind.InterfaceDecl | NodeKind.StructDecl => (decl.data as InterfaceDeclData).interfaceName,
		_ => "",
	};
}

function stubSource(d: JsOnlyDecl): string | null {
	const data = d.decl.data as FunctionDeclData;
	if (!isPlainName(data.fnName, false)) return null;
	let generics = "";
	for (const flag of data.fnFlags.split("|")) {
		if (flag.startsWith("gen:") && flag.indexOf(":", 4) < 0) generics = `<${flag.slice(4)}>`;
		else if (!STUBBABLE_FLAGS.includes(flag)) return null;
	}
	const params: string[] = [];
	for (let i = 0; i < data.params.length; i += 1) {
		if (!isPlainName(data.params[i], true)) return null;
		const optional = i < data.fnDefaults.length && data.fnDefaults[i] != null;
		const type = data.fnParamTypes[i];
		params.push(`${data.params[i]}${optional ? "?" : ""}${type != "" ? ": " + type : ""}`);
	}
	const result = data.fnReturnType != "" ? data.fnReturnType : "void";
	return `${d.exported ? "export " : ""}function ${data.fnName}${generics}(${params.join(", ")}): ${result} { throw new Error("'${data.fnName}' is declared for JS only, and wasm-placed code cannot call it"); }`;
}

export function planNamedJsCalls(
	instantiation: InstantiationState,
	plan: JsCallPlan,
	named: JsOnlyDecl[],
	entryPath: string,
	wasmNamesOf: (modulePath: string) => Result<string[], string>,
	exportsOf: (modulePath: string) => ExportedSymInfo[],
	finder: JsObjectFinder | null = null,
	isNamed: (decl: Node) => boolean = (decl: Node): boolean => true,
): void {
	const ordered = named.slice();
	ordered.sort((a, b) => a.modulePath != b.modulePath ? (a.modulePath < b.modulePath ? -1 : 1)
		: a.decl.location.line != b.decl.location.line ? a.decl.location.line - b.decl.location.line
		: a.decl.location.column - b.decl.location.column);
	const stubbed: JsOnlyDecl[] = [];
	for (const d of ordered) {
		const sym = d.decl.resolvedSym;
		if (!isExternFunction(d.decl) || sym == null) continue;
		const name = declName(d.decl);
		const twice = named.some((o) => o != d && o.modulePath == d.modulePath && declName(o.decl) == name);
		if (plan.calls.some((c) => c.modulePath == d.modulePath && c.name == name)) continue;
		const inWasm = wasmNamesOf(d.modulePath);
		if (!inWasm.ok || inWasm.value.includes(name)) continue;
		if (!twice) {
			const shape = jsCallShape(instantiation, d.modulePath, entryPath, sym!, d.decl.location, null, isJsOnlyFile(d.modulePath) ? [] : exportsOf(d.modulePath));
			if (shape.callback != null && shape.errors.length == 0 && copiesOnly(shape.callback!)) {
				plan.calls.push({
					modulePath: d.modulePath,
					name,
					exported: d.exported,
					native: sym!.nativeName,
					callback: shape.callback!,
				});
				continue;
			}
		}
		stubbed.push(d);
	}
	const byDecl = new HashMap<Node, JsOnlyDecl>();
	for (const o of named) byDecl.set(o.decl, o);
	const classStubbed = (o: JsOnlyDecl): boolean => plan.stubs.some((s) => s.modulePath == o.modulePath && s.name == typeDeclName(o.decl));
	for (const d of stubbed) {
		const data = d.decl.data as FunctionDeclData;
		if (!stubbed.some((o) => o.modulePath == d.modulePath && declName(o.decl) == data.fnName && isNamed(o.decl))) continue;
		const source = stubSource(d);
		if (source == null) continue;
		const syms: Symbol[] = [];
		typeSyms(d.decl.resolvedSym!.symbolType, syms, [], 0);
		const jsTypes: JsOnlyDecl[] = [];
		let stubbable = true;
		for (const t of syms) {
			const decl = t.declNode;
			if (decl == null || !byDecl.has(decl!)) continue;
			if (finder != null && finder!.heldOf(t) != null) continue;
			const o = byDecl.get(decl!)!;
			const own = wasmNamesOf(o.modulePath);
			if (o.decl.kind != NodeKind.ClassDecl || !own.ok || own.value.includes(typeDeclName(o.decl))) stubbable = false;
			else jsTypes.push(o);
		}
		if (!stubbable) continue;
		for (const o of jsTypes) {
			if (classStubbed(o)) continue;
			plan.stubs.push({ modulePath: o.modulePath, exported: o.exported, name: typeDeclName(o.decl), source: `${o.exported ? "export " : ""}class ${typeDeclName(o.decl)} {}` });
		}
		plan.stubs.push({ modulePath: d.modulePath, exported: d.exported, name: data.fnName, source });
	}
}

function typeSyms(t: Type | null, out: Symbol[], seen: Type[], depth: int32): void {
	if (t == null || depth > 32 || seen.includes(t!)) return;
	seen.push(t!);
	if (t!.sym != null && !out.includes(t!.sym!)) out.push(t!.sym!);
	for (const c of t!.typeChildren) typeSyms(c, out, seen, depth + 1);
	typeSyms(t!.typeReturn, out, seen, depth + 1);
	typeSyms(t!.typeExtra, out, seen, depth + 1);
	typeSyms(t!.typeInst, out, seen, depth + 1);
}

export interface JsSideModule {
	path: string;
	program: Node;
}

export function jsOnlyDeclsNamedBy(modules: JsSideModule[]): HashSet<Node> {
	const named = new HashSet<Node>();
	const note = (sym: Symbol | null): void => {
		if (sym == null) return;
		if (sym!.declNode != null) named.add(sym!.declNode!);
		for (const o of sym!.overloads) if (o.declNode != null) named.add(o.declNode!);
	};
	const visit = (node: Node): void => {
		if (node.kind == NodeKind.Identifier || node.kind == NodeKind.CallExpr) note(node.resolvedSym);
		forEachChild(node, visit);
	};
	for (const m of modules) {
		if (isJsOnlyFile(m.path)) continue;
		for (const stmt of (m.program.data as ProgramData).programStmts) {
			if (stmt.flags.has(NodeFlag.WhenPicked)) continue;
			const decl = bareDecl(stmt).decl;
			if (decl.kind == NodeKind.FunctionDecl || decl.kind == NodeKind.ClassDecl || decl.kind == NodeKind.VariableDecl) visit(decl);
		}
	}
	return named;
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
const CREATE_TAG = "@create";

export function jsCallAppends(
	calls: JsCall[],
	callsModule: string,
	objects: JsObjectClass[] = [],
	stubs: JsStub[] = [],
): PlanAppend[] {
	const appends: PlanAppend[] = [];
	const add = (declaredIn: string, text: string): void => {
		const modulePath = wasmPlaceOf(declaredIn).path;
		const own = appends.find((a) => a.modulePath == modulePath);
		if (own != null) own!.source += " " + text;
		else appends.push({ modulePath, source: text });
	};
	const bind = (declaredIn: string, exported: boolean, from: string, name: string): void => {
		add(declaredIn, `${exported ? "export" : "import"} { ${from} as ${name} } from "${callsModule}";`);
	};
	for (const o of objects) bind(o.modulePath, o.exported, viewClassOf(o.name), o.name);
	for (let i = 0; i < calls.length; i += 1) {
		if (calls[i].callback.held != null) continue;
		bind(calls[i].modulePath, calls[i].exported, jsCallName(i as int32), calls[i].name);
	}
	for (const stub of stubs) add(stub.modulePath, stub.source);
	return appends;
}

export function jsCallCreates(calls: JsCall[], objects: JsObjectClass[] = [], stubs: JsStub[] = []): string[] {
	const paths: string[] = [];
	for (const declaredIn of [...objects.map((o) => o.modulePath), ...calls.map((c) => c.modulePath), ...stubs.map((s) => s.modulePath)]) {
		const place = wasmPlaceOf(declaredIn);
		if (place.created && !paths.includes(place.path)) paths.push(place.path);
	}
	return paths;
}

export function encodeCreates(paths: string[]): string {
	let text = "";
	for (const p of paths) text += `${CREATE_TAG}\t${p}\n`;
	return text;
}

export function encodeAppends(appends: PlanAppend[]): string {
	let text = "";
	for (const a of appends) text += `${APPEND_TAG}\t${a.modulePath}\t${a.source}\n`;
	return text;
}

export interface WasmPlan {
	thunks: string;
	appends: PlanAppend[];
	creates: string[];
}

export function splitPlan(text: string): WasmPlan {
	const plan: WasmPlan = { thunks: "", appends: [], creates: [] };
	for (const line of text.split("\n")) {
		if (line.startsWith(CREATE_TAG + "\t")) {
			plan.creates.push(line.slice(CREATE_TAG.length + 1));
			continue;
		}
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

import { MapEntry, createMapProvider, loadModuleGraphWithConfig, canonicalModulePath } from "../../module/loader";
import { checkModuleGraph } from "../../checker/orchestrator";
import { resetBuildState } from "../buildSession";
import { lookupModuleProgram, lookupModuleCtx } from "../../checker/instantiate";
import { resolveRuntimeDir } from "../../utils/path";
import { join } from "std/fs/path";
import { installJsOnly, runsJs } from "../../checker/effects";
import { CheckerContext } from "../../checker/context";

function declNamed(program: Node, name: string): Node {
	for (const stmt of (program.data as ProgramData).programStmts) {
		const decl = bareDecl(stmt).decl;
		if (decl.kind == NodeKind.FunctionDecl && (decl.data as FunctionDeclData).fnName == name) return decl;
	}
	throw new Error("internal: test source lacks " + name);
}

function reachOf(main: string, others: MapEntry[] = []): (name: string) => boolean {
	resetBuildState();
	const entryPath = canonicalModulePath(null, "src/m.ms");
	const entries: MapEntry[] = [{ entryPath, entrySource: main }];
	for (const o of others) entries.push({ entryPath: canonicalModulePath(null, o.entryPath), entrySource: o.entrySource });
	const provider = createMapProvider(entries);
	provider.useFileSystem = true;
	const root = resolveRuntimeDir();
	const stdPath = root != "" ? join(root, "std") : "std";
	const graph = loadModuleGraphWithConfig(entryPath, provider, createDefaultConfig(Backend.C, stdPath));
	checkModuleGraph(graph, stdPath);
	const program = lookupModuleProgram(graph.dispatchRegistry.instantiation, entryPath)!;
	const ctx: CheckerContext = lookupModuleCtx(graph.dispatchRegistry.instantiation, entryPath)!;
	if (ctx.errors.length > 0) throw new Error(ctx.errors.map((e) => e.message).join("; "));
	const now = declNamed(program, "now");
	installJsOnly(ctx.dispatchRegistry, (decl: Node): boolean => decl == now);
	return (name: string): boolean => runsJs(ctx, declNamed(program, name).resolvedSym!) != null;
}

const EXTERN_NOW = 'extern function now(): float64 from "performance.now()";';

test "a function reaches a JS call only through its own call chain" {
	const reaches = reachOf([
		EXTERN_NOW,
		"function helper(): float64 { return now(); }",
		"function deeper(): float64 { return helper() + 1; }",
		"function twice(x: float64): float64 { return x * 2; }",
		"function pure(x: float64): float64 { return twice(x) + twice(x); }",
		"function direct(): float64 { return now(); }",
		"function chained(): float64 { return deeper(); }",
		"function sums(xs: float64[]): float64 { let t: float64 = 0; for (let i = 0; i < xs.length; i += 1) t += xs[i]; return t; }",
	].join("\n"));
	assert !reaches("pure") && !reaches("sums");
	assert reaches("direct") && reaches("chained") && reaches("helper");
}

test "a function value, a passed routine and an async start count as reaching JS" {
	const reaches = reachOf([
		EXTERN_NOW,
		"let hook = (): float64 => 1;",
		"function viaVariable(): float64 { return hook(); }",
		"function viaParameter(f: () => float64): float64 { return f(); }",
		"function viaLambda(): float64 { const g = (): float64 => 1; return g(); }",
		"function apply(f: () => float64): float64 { return f(); }",
		"function helper(): float64 { return now(); }",
		"function passes(): float64 { return apply(helper); }",
		"async function later(): Promise<float64> { return 1; }",
		"function starts(): void { later(); }",
		"function plain(x: float64): float64 { return x + 1; }",
	].join("\n"));
	assert reaches("viaVariable") && reaches("passes") && reaches("starts");
	assert !reaches("plain");
}

test "an override that runs JS is reached by a call through its base, imported under an alias" {
	const reaches = reachOf([
		'import { Base as B } from "./b";',
		EXTERN_NOW,
		"class Sub extends B { run(): float64 { return now(); } }",
		"function viaBase(b: B): float64 { return b.run(); }",
		"function plain(x: float64): float64 { return x + 1; }",
	].join("\n"), [{ entryPath: "src/b.ms", entrySource: "export class Base { run(): float64 { return 1; } }" }]);
	assert reaches("viaBase") && !reaches("plain");
}

test "a getter, a constructor, a field initializer and a lifecycle hook that run JS are reached" {
	const reaches = reachOf([
		EXTERN_NOW,
		"class Gets { get v(): float64 { return now(); } }",
		"function reads(g: Gets): float64 { return g.v; }",
		"class Builds { n: float64 = now(); }",
		"function builds(): float64 { return new Builds().n; }",
		"class Drops { n: int32 = 0; onDestroy(): void { now(); } }",
		"function drops(): int32 { const d = new Drops(); return d.n; }",
		"class Quiet { n: int32 = 0; }",
		"function quiet(): int32 { const q = new Quiet(); return q.n; }",
	].join("\n"));
	assert reaches("reads") && reaches("builds") && reaches("drops");
	assert !reaches("quiet");
}

function jmsPlan(domSource: string, reachedNames: string[], wasmNames: string[], bindNamed: boolean = false, reversed: boolean = false, isNamed: (decl: Node) => boolean = (decl: Node): boolean => true): JsCallPlan {
	resetBuildState();
	const entryPath = canonicalModulePath(null, "src/m.ms");
	const domPath = canonicalModulePath(null, "src/dom.jms");
	const provider = createMapProvider([
		{ entryPath, entrySource: 'import { hyp } from "./dom";' },
		{ entryPath: domPath, entrySource: domSource },
	]);
	provider.useFileSystem = true;
	const root = resolveRuntimeDir();
	const stdPath = root != "" ? join(root, "std") : "std";
	const graph = loadModuleGraphWithConfig(entryPath, provider, createDefaultConfig(Backend.JS, stdPath));
	checkModuleGraph(graph, stdPath);
	const program = lookupModuleProgram(graph.dispatchRegistry.instantiation, domPath)!;
	const noted = new HashMap<Node, JsOnlyDecl>();
	noteJsOnlyDecls(program, domPath, noted);
	const reached = reachedNames.map((n: string): JsOnlyDecl => noted.get(declNamed(program, n))!);
	const wasmNamesOf = (modulePath: string): Result<string[], string> => Result.ok(wasmNames);
	const plan = planJsCalls(graph.dispatchRegistry.instantiation, reached, entryPath, wasmNamesOf);
	const named = noted.values();
	if (reversed) named.reverse();
	if (bindNamed) planNamedJsCalls(graph.dispatchRegistry.instantiation, plan, named, entryPath, wasmNamesOf, (modulePath: string): ExportedSymInfo[] => [], null, isNamed);
	return plan;
}

const HYP_AND_NOW = [
	'export extern function hyp(a: float64, b: float64): float64 from "Math.hypot(#, #)";',
	'export extern function now(): float64 from "Date.now()";',
].join("\n");

test "a JS-only extern no wasm-placed code calls is bound after the reached ones when its values cross as copies" {
	const plan = jmsPlan(HYP_AND_NOW, ["hyp"], [], true);
	assert plan.errors.length == 0;
	assert plan.calls.length == 2 && plan.calls[0].name == "hyp" && plan.calls[1].name == "now" && plan.calls[1].exported;
}

test "unreached JS-only externs are bound in declaration order whatever order they are found in" {
	const source = ["c", "a", "d", "b"].map((n) => `export extern function ${n}(): int32 from "(1)";`).join("\n");
	for (const reversed of [false, true]) {
		const plan = jmsPlan(source, [], [], true, reversed);
		assert plan.calls.map((c) => c.name).join(",") == "c,a,d,b";
	}
}

test "an unreached JS-only extern declared twice under one name gets a stub per signature and no glue call" {
	const plan = jmsPlan([
		'export extern function f(x: int32): int32 from "a(#)";',
		'export extern function f(x: string): int32 from "b(#)";',
	].join("\n"), [], [], true);
	assert plan.errors.length == 0 && plan.calls.length == 0;
	assert plan.stubs.length == 2;
	assert plan.stubs[0].source.startsWith("export function f(x: int32): int32 { throw new Error(");
	assert plan.stubs[1].source.startsWith("export function f(x: string): int32 { throw new Error(");
}

test "an unreached JS-only extern the wasm half declares itself is not bound" {
	const plan = jmsPlan(HYP_AND_NOW, ["hyp"], ["now"], true);
	assert plan.errors.length == 0 && plan.calls.length == 1 && plan.calls[0].name == "hyp";
}

test "an unreached JS-only extern that takes a closure, returns a Promise or cannot cross gets a throwing stub with its own signature" {
	const plan = jmsPlan([
		'export extern function hyp(a: float64, b: float64): float64 from "Math.hypot(#, #)";',
		'export extern function each(n: int32, f: (i: int32) => void): void from "each(#, #)";',
		'export extern function later(): Promise<int32> from "later()";',
		'export extern function table(m: Map<string, int32>, k?: string): void from "table(#)";',
	].join("\n"), [], [], true);
	assert plan.errors.length == 0;
	assert plan.calls.length == 1 && plan.calls[0].name == "hyp";
	assert plan.stubs.map((s) => s.name).join(",") == "each,later,table";
	assert plan.stubs[0].source.includes("function each(n: int32, f: (i: int32) => void): void { throw new Error(");
	assert plan.stubs[1].source.includes("function later(): Promise<int32> {");
	assert plan.stubs[2].source.includes("function table(m: Map<string, int32>, k"), plan.stubs[2].source;
	assert plan.stubs[0].source.includes("'each' is declared for JS only");
}

test "a stub for a signature naming a JS-only class declares that class beside it, once" {
	const plan = jmsPlan([
		"export extern class Bag {}",
		'export extern function bag(): Bag from "({})";',
		'export extern function hits(b: Bag): int32 from "(#).hits";',
	].join("\n"), [], [], true);
	assert plan.errors.length == 0 && plan.calls.length == 0;
	assert plan.stubs.map((s) => s.source.split(" ").slice(0, 3).join(" ")).join(",") == "export class Bag,export function bag():,export function hits(b:";
}

test "a stub whose signature names a JS-only type it cannot declare is not made" {
	const plan = jmsPlan([
		"export type Mode = 1 | 2;",
		'export extern function pick(m: Mode, f: () => void): void from "pick(#, #)";',
	].join("\n"), [], [], true);
	assert plan.errors.length == 0 && plan.calls.length == 0 && plan.stubs.length == 0;
}

test "an unbound JS-only extern no JS-side code names gets no stub, and naming one overload stubs the whole set" {
	const source = [
		'export extern function each(n: int32, f: (i: int32) => void): void from "each(#, #)";',
		'export extern function f(x: int32): int32 from "a(#)";',
		'export extern function f(x: string): int32 from "b(#)";',
	].join("\n");
	assert jmsPlan(source, [], [], true, false, (decl: Node): boolean => false).stubs.length == 0;
	let first: Node | null = null;
	const only = (decl: Node): boolean => {
		if (first == null && (decl.data as FunctionDeclData).fnName == "f") first = decl;
		return decl == first;
	};
	const plan = jmsPlan(source, [], [], true, false, only);
	assert plan.stubs.map((s) => s.name).join(",") == "f,f";
}

test "the plan appends a stub to the module the wasm half builds from" {
	const appends = jsCallAppends([], "./glue.mjs", [], [{ modulePath: "/p/dom.jms", exported: true, name: "f", source: "export function f(): void { throw new Error(\"x\"); }" }]);
	assert appends.length == 1 && appends[0].modulePath == "/p/dom.ms" && appends[0].source.startsWith("export function f()");
}

test "an extern function of a module that is JS-only by its file becomes a JS call" {
	const plan = jmsPlan('export extern function hyp(a: float64, b: float64): float64 from "Math.hypot(#, #)";', ["hyp"], []);
	assert plan.errors.length == 0;
	assert plan.calls.length == 1 && plan.calls[0].name == "hyp" && plan.calls[0].exported;
	assert plan.calls[0].modulePath.endsWith("src/dom.jms");
}

test "a sibling that declares the name for the wasm half takes the call from the .jms" {
	const plan = jmsPlan('export extern function hyp(a: float64, b: float64): float64 from "Math.hypot(#, #)";', ["hyp"], ["hyp"]);
	assert plan.errors.length == 0 && plan.calls.length == 0;
}

test "a function with a body in a .jms module reached by wasm is refused with the fix named" {
	const plan = jmsPlan("export function hyp(a: float64, b: float64): float64 { return a + b; }", ["hyp"], []);
	assert plan.calls.length == 0 && plan.errors.length == 1;
	assert plan.errors[0].code == "js-only";
	assert plan.errors[0].message.includes("JS-only by its file");
	assert plan.errors[0].message.includes("'.cms' or '.ms' sibling");
}

test "a .jms extern with a nullable string result and a string parameter crosses, a sibling lacking the name still gets the call" {
	const source = 'export extern function label(s: string, n: float64): string | null from "lookup(#, #)";';
	const plan = jmsPlan(source, ["label"], ["other"]);
	assert plan.errors.length == 0 && plan.calls.length == 1;
	assert plan.calls[0].callback.params.length == 2;
	assert plan.calls[0].callback.resultNullable == true;
}

test "the wasm half resolves a .jms to its sibling, or to a module the plan creates beside it" {
	const only = (have: string[]) => (path: string): boolean => have.includes(path);
	assert wasmPlaceOf("/p/dom.jms", only([])).path == "/p/dom.ms";
	assert wasmPlaceOf("/p/dom.jms", only([])).created;
	assert wasmPlaceOf("/p/dom.jms", only(["/p/dom.ms", "/p/dom.cms"])).path == "/p/dom.cms";
	assert !wasmPlaceOf("/p/dom.jms", only(["/p/dom.ms"])).created;
	assert wasmPlaceOf("/p/dom.jms", only(["/p/dom.ts"])).path == "/p/dom.ts";
	assert wasmPlaceOf("/p/dom.jms", only(["/p/dom.cms", "/p/dom.wms"])).path == "/p/dom.wms";
	assert wasmPlaceOf("/p/a.ms", only([])).path == "/p/a.ms" && !wasmPlaceOf("/p/a.ms", only([])).created;
}

test "a plan carries the modules the wasm half must create" {
	const text = encodeCreates(["/p/dom.ms"]) + "/p/m.ms\t0\tx\t0\t\n";
	const plan = splitPlan(text);
	assert plan.creates.length == 1 && plan.creates[0] == "/p/dom.ms";
	assert plan.thunks == "/p/m.ms\t0\tx\t0\t\n\n";
}

test "a function parameter of a JS extern is a closure lent for the call, with its own shape and key" {
	const source = 'export extern function each(n: int32, f: (i: int32, s: string | null) => string | null): void from "each(#, #)";';
	const plan = jmsPlan(source, ["each"], []);
	assert plan.errors.length == 0, plan.errors.map((e) => e.message).join("; ");
	const cb = plan.calls[0].callback;
	assert cb.params.length == 2 && cb.params[1] == BoundaryKind.I32 && cb.signature == "v_ii";
	assert cb.closures != null && cb.closures![0] == null && cb.closures![1] != null;
	const lent = cb.closures![1]!;
	assert lent.params.join(",") == [BoundaryKind.I32, BoundaryKind.String].join(",");
	assert lent.nullables.join(",") == "false,true" && lent.resultNullable == true;
	assert closureKeyOf(lent) == "StringN_I32_NString";
	assert cb.closureNames![1] == "f";
}

test "a closure parameter a JS function cannot lend is refused by name with what is allowed" {
	const refused = (type: string, part: string): void => {
		const plan = jmsPlan(`export extern function run(f: ${type}): void from "run(#)";`, ["run"], []);
		assert plan.calls.length == 0 && plan.errors.length == 1, type;
		assert plan.errors[0].message.includes("'run' in") && plan.errors[0].message.includes(part), plan.errors[0].message;
	};
	refused("((i: int32) => void) | null", "a closure lent to a JS function cannot be null");
	refused("(ref i: int32) => void", "a closure lent to a JS function cannot write a variable");
	refused("(g: () => void) => void", "a closure lent to a JS function takes only bool, integer, float and string parameters");
	refused("(s: Span<int32>) => void", "a closure lent to a JS function takes only bool, integer, float and string parameters");
	refused("(i: int32) => Promise<void>", "a closure lent to a JS function returns void, bool, integer, float or string");
	refused("() => () => void", "a closure lent to a JS function returns only void, bool, integer, float and string");
	const awaited = jmsPlan('export extern function run(f: (i: int32) => void): Promise<int32> from "run(#)";', ["run"], []);
	assert awaited.errors.length == 1 && awaited.errors[0].message.includes("a JS function that returns a Promise takes no closure parameter");
}
