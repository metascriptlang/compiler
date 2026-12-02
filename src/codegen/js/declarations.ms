// JavaScript Codegen — Declaration Emitters

import {
	Node, NodeKind, NodeFlag, DeclKind, TypeKind, FunctionDeclData, EnumDeclData, ClassDeclData, MethodDeclData, IdentifierData,
	ConstructorDeclData, ImportDeclData, ExportDeclData, VariableDeclData, DecoratedDeclData, PropertyDeclData, ActorDeclData, ExprStmtData, createNodeAt,
} from "../../ast/node";
import { emit, emitNode, emitIndent, emitNewline, emitBlockInline, markNamed, JSGenerator, convertImportPath, emitJoinedSafeStrings, emitJoinedSafeParams, emitBodyOrEmpty, lookupImportSpec, needsAutoAsync, escapeJSString, declareBinding, jsPropertyKey } from "./emit";
import { safeJsName, exportedBindingName, jsSymbolName, jsMethodMemberName, JS_ACTOR_CALL_PREFIX, isVoidMessage, jsExportedFunctionName, jsEnumMemberName, classEmitsNoJs, ctorBodyMark } from "./expressions";
import { ctorBodiesOf, ctorBodyPosition } from "../../checker/ctorRoutine";
import { anyDescendant, Visit } from "../../ast/visitor";
import { ACTOR_EXIT_STOP, useActorRuntime } from "./actorMailbox";
import { hasEffect } from "../../transform/walkEffects";
import { hasGenericParams, runtimeClassSym, unwrapRef } from "../../checker/types";
import { isGenericFn, routineKindFlag, isExtensionRoutine } from "../../checker/context";
import { jsDefaultValue, emitCopyOnRead, valueCopyFnName } from "./valueCopy";
import { mangleQualified, mangleModuleName, buildModuleNameRoots } from "../c/names";
import { monoInstanceName } from "../../monomorphize/registry";
import { hasFlag, SymbolFlag, RoutineFlag, routineFlagSet } from "../../checker/symbol";
import { DeclPatternPiece, declPatternPieces } from "../../checker/decoratorHelpers";
import { declaredVariable } from "./statements";

// ===== Function Declaration =====

function emitFunctionDeclInner(gen: JSGenerator, node: Node): void {
	const d = node.data as FunctionDeclData;
	const declPattern = node.resolvedSym != null ? node.resolvedSym.codegenDecl : "";
	const fnEmitted = jsSymbolName(gen, node.resolvedSym, d.fnName);
	declareBinding(gen, fnEmitted);
	const savedThisName = gen.thisName;
	if (d.params.length > 0 && d.params[0] == "this") { gen.thisName = "$this"; }
	if (declPattern != "") {
		for (const piece of declaredPieces(declPattern, 3, fnEmitted)) {
			if (piece.part == 1) emitFunctionName(gen, node, fnEmitted, d.fnName);
			else if (piece.part == 2) emitJoinedSafeParams(gen, node, d.params, ", ", receiverSafeJsName);
			else if (piece.part < 0) emit(gen, piece.text);
		}
		emit(gen, " ");
	} else {
		const autoAsync = needsAutoAsync(d.fnFlags, d.fnBody);
		match (routineKindFlag(d.fnFlags)) {
			"async" => { emit(gen, "async function "); },
			"generator" => { emit(gen, autoAsync ? "async function* " : "function* "); },
			"async_generator" => { emit(gen, "async function* "); },
			_ => { emit(gen, autoAsync ? "async function " : "function "); },
		};
		emitFunctionName(gen, node, fnEmitted, d.fnName);
		emit(gen, "(");
		emitJoinedSafeParams(gen, node, d.params, ", ", receiverSafeJsName);
		emit(gen, ") ");
	}
	emitBodyOrEmpty(gen, d.fnBody);
	gen.thisName = savedThisName;
	emitNewline(gen);
}

function emitFunctionName(gen: JSGenerator, node: Node, emitted: string, written: string): void {
	if (emitted != written) markNamed(gen, node, written);
	emit(gen, emitted);
}

export function declaredPieces(declPattern: string, partCount: int32, name: string): DeclPatternPiece[] {
	const pieces = declPatternPieces(declPattern, partCount);
	if (!pieces.ok) throw new Error(`internal: the @codegenDecl of '${name}' reached JS codegen unchecked: ${pieces.error}`);
	return pieces.value;
}

function receiverSafeJsName(name: string): string {
	return name == "this" ? "$this" : safeJsName(name);
}

function isGenericRoutine(node: Node, flags: string): boolean {
	return isGenericFn(flags) || (node.nodeType != null && hasGenericParams(node.nodeType));
}

function isGenericClass(node: Node): boolean {
	return node.nodeType != null && hasGenericParams(node.nodeType);
}

function isStaticClassState(member: Node): boolean {
	if (member.kind == NodeKind.BlockStmt) return true;
	return member.kind == NodeKind.PropertyDecl && (member.data as PropertyDeclData).propIsStatic;
}

// A generic class's instances are emitted per instantiation; the declaration itself
// keeps only what is shared by every instance: its static state, as a class that holds it.
function classEmitsShell(node: Node): boolean {
	if (!isGenericClass(node)) return true;
	for (const member of (node.data as ClassDeclData).classBody) {
		if (isStaticClassState(member)) return true;
	}
	return false;
}

function emittableFunctionDecl(node: Node): boolean {
	const d = node.data as FunctionDeclData;
	if (routineFlagSet(d.fnFlags).has(RoutineFlag.Extern) || routineFlagSet(d.fnFlags).has(RoutineFlag.Overload) || isGenericFn(d.fnFlags)) return false;
	if (node.resolvedSym != null && hasFlag(node.resolvedSym, SymbolFlag.CompileTime)) return false;
	return node.nodeType == null || !hasGenericParams(node.nodeType);
}

export function emitFunctionDecl(gen: JSGenerator, node: Node): void {
	if (!emittableFunctionDecl(node)) return;
	emitIndent(gen);
	emitFunctionDeclInner(gen, node);
}

// ===== Enum Declaration =====

function enumMemberValue(d: EnumDeclData, i: number): number {
	return (d.enumValues != null && i < d.enumValues.length) ? d.enumValues[i] : i;
}

export function jsEnumObject(local: string, d: EnumDeclData): string {
	let out = `const ${local} = {};\n`;
	for (let i = 0; i < d.enumMembers.length; i += 1) {
		const name = escapeJSString(d.enumMembers[i]);
		out = out + `${local}[${local}["${name}"] = ${enumMemberValue(d, i)}] = "${name}";\n`;
	}
	return out;
}

function emitEnumDeclInner(gen: JSGenerator, node: Node): void {
	const d = node.data as EnumDeclData;
	// Flat constants matching the checker's `EnumName_Member` rewrite, in both
	// bundle and non-bundle output. The IIFE `E.Member` object form is never
	// referenced — the checker lowers every `E.Member` access to `E_Member`.
	// Honor explicit values (enumValues), else fall back to ordinal index.
	for (let i = 0; i < d.enumMembers.length; i += 1) {
		if (i > 0) emitIndent(gen);
		const member = jsEnumMemberName(gen, node.resolvedSym, d.enumName, d.enumMembers[i]);
		declareBinding(gen, member);
		emit(gen, `var ${member} = ${enumMemberValue(d, i)};\n`);
	}
}

export function emitEnumDecl(gen: JSGenerator, node: Node): void {
	emitIndent(gen);
	emitEnumDeclInner(gen, node);
}

// ===== Class Declaration =====

function jsBaseClassName(gen: JSGenerator, node: Node, declaredName: string): string {
	const sym = node.resolvedSym;
	if (sym == null || sym.symbolType == null) return safeJsName(declaredName);
	let inner = sym.symbolType;
	if (inner.kind == TypeKind.Ref && inner.typeReturn != null) inner = inner.typeReturn;
	if (inner.typeExtra == null) return safeJsName(declaredName);
	const parentType = unwrapRef(inner.typeExtra);
	const parent = parentType.kind == TypeKind.GenericInstance || inner.typeExtra.sym == null ? runtimeClassSym(parentType) : inner.typeExtra.sym;
	if (parent == null) return safeJsName(declaredName);
	if (parentType.kind == TypeKind.GenericInstance && !hasGenericParams(parentType)) return jsSymbolName(gen, parent, monoInstanceName(parentType));
	return jsSymbolName(gen, parent, parent.name);
}

function fieldKey(name: string): string {
	const key = jsPropertyKey(name);
	return key == name ? safeJsName(name) : key;
}

// Instance fields are assigned by the constructor, so only a static one carries
// an initializer that nothing else would ever run.
function emitStaticPropertyDecl(gen: JSGenerator, member: Node): void {
	const d = member.data as PropertyDeclData;
	if (!d.propIsStatic || d.propInitializer == null) return;
	emitIndent(gen);
	emit(gen, "static ");
	emit(gen, fieldKey(d.propName));
	emit(gen, " = ");
	emitNode(gen, d.propInitializer);
	emit(gen, ";\n");
}

function emitClassDeclInner(gen: JSGenerator, node: Node, assigned: boolean = false): void {
	const d = node.data as ClassDeclData;
	if (classEmitsNoJs(node)) return;
	if (!classEmitsShell(node)) {
		for (const member of d.classBody) {
			if (member.kind == NodeKind.MethodDecl && (member.data as MethodDeclData).methodIsStatic) emitStaticMethodFn(gen, d.className, member);
		}
		return;
	}
	const generic = isGenericClass(node);
	const name = jsSymbolName(gen, node.resolvedSym, d.className);
	declareBinding(gen, name);
	emit(gen, assigned ? `${name} = class ` : "class ");
	emit(gen, name);
	if (d.classExtends != "") {
		emit(gen, " extends ");
		emit(gen, jsBaseClassName(gen, node, d.classExtends));
	}
	emit(gen, " {\n");
	gen.indentLevel = gen.indentLevel + 1;
	if (d.classDisplayName == "") throw new Error(`internal: class '${d.className}' has no source display name`);
	emitIndent(gen);
	emit(gen, `static get "metascript.typeDisplayName"() { return "${escapeJSString(d.classDisplayName)}"; }\n`);
	const staticMethods: Node[] = [];
	const bodies = rankedCtorBodies(node);
	for (const member of d.classBody) {
		if (generic && !isStaticClassState(member) && !(member.kind == NodeKind.MethodDecl && (member.data as MethodDeclData).methodIsStatic)) continue;
		match (member.kind) {
			NodeKind.MethodDecl => {
				if ((member.data as MethodDeclData).methodIsStatic) { staticMethods.push(member); }
				else if (gen.actorHandle != null && isActorMessage(member)) { emitActorMessageMethod(gen, member); }
				else { emitMethodDecl(gen, member); }
			},
			NodeKind.ConstructorDecl => {
				if (bodies.length == 0) emitConstructorDecl(gen, member);
				else if (member == bodies[0]) emitConstructorBodies(gen, bodies);
			},
			NodeKind.PropertyDecl => {
				const pd = member.data as PropertyDeclData;
				if (pd.propIsStatic) {
					emitStaticPropertyDecl(gen, member);
				} else if (gen.actorHandle != null) {
					// Actor instance fields emit as JS class fields, in
					// declaration order, running before any constructor body —
					// the same defaults-then-ctor order as the C runtime.
					emitIndent(gen);
					if (member == gen.actorHandle) {
						// Synthetic registration field (see emitActorDecl).
						// Self-bootstrapping: a program may use actors WITHOUT
						// importing std/actor, so the registrar installs itself
						// on first construction. std/actor's stop() reads the
						// same globalThis registry and posts exit signals
						// through the mailbox runtime installed here.
						emit(gen, "pid = (globalThis.__msActorRegister || (globalThis.__msActorRegister = (function () {\n");
						for (const line of ACTOR_EXIT_STOP) {
							emitIndent(gen);
							emit(gen, `\t${line}\n`);
						}
						useActorRuntime(gen);
						emitIndent(gen);
						emit(gen, "\tmsActorRt();\n");
						emitIndent(gen);
						emit(gen, "\treturn function (a) {\n");
						emitIndent(gen);
						emit(gen, "\t\tvar g = globalThis.__msActors || (globalThis.__msActors = { next: 1n, live: new globalThis.Map() });\n");
						emitIndent(gen);
						emit(gen, "\t\tg.live.set(g.next, a);\n");
						emitIndent(gen);
						emit(gen, "\t\treturn g.next++;\n");
						emitIndent(gen);
						emit(gen, "\t};\n");
						emitIndent(gen);
						emit(gen, "})()))(this);\n");
					} else if (pd.propInitializer != null) {
						emit(gen, `${fieldKey(pd.propName)} = `);
						emitNode(gen, pd.propInitializer);
						emit(gen, ";\n");
					}
				} else {
					const zero = jsDefaultValue(member.nodeType);
					if (zero != "") {
						emitIndent(gen);
						emit(gen, `${jsPropertyKey(pd.propName)} = ${zero};\n`);
					}
				}
			},
			NodeKind.BlockStmt => {
				emitIndent(gen);
				emit(gen, "static ");
				emitBlockInline(gen, member);
				emitNewline(gen);
			},
			_ => { emitNode(gen, member); },
		};
	}
	gen.indentLevel = gen.indentLevel - 1;
	emitIndent(gen);
	emit(gen, assigned ? "};\n" : "}\n");
	if (assigned) return;
	for (const member of staticMethods) {
		emitStaticMethodFn(gen, d.className, member);
	}
}

export function classEvaluatesStatics(node: Node): boolean {
	return classHasStatics(node, false);
}

export function classStaticsHaveEffect(node: Node): boolean {
	return classHasStatics(node, true);
}

function classHasStatics(node: Node, effectsOnly: boolean): boolean {
	if (node.kind != NodeKind.ClassDecl || classEmitsNoJs(node) || !classEmitsShell(node)) return false;
	for (const member of (node.data as ClassDeclData).classBody) {
		if (member.kind == NodeKind.BlockStmt) return true;
		if (member.kind != NodeKind.PropertyDecl || !(member.data as PropertyDeclData).propIsStatic) continue;
		const initializer = (member.data as PropertyDeclData).propInitializer;
		if (initializer != null && (!effectsOnly || hasEffect(initializer))) return true;
	}
	return false;
}

export function emitDeferredClassBinding(gen: JSGenerator, node: Node): void {
	const d = node.data as ClassDeclData;
	emitIndent(gen);
	emit(gen, `let ${jsSymbolName(gen, node.resolvedSym, d.className)};\n`);
	for (const member of d.classBody) {
		if (member.kind == NodeKind.MethodDecl && (member.data as MethodDeclData).methodIsStatic) emitStaticMethodFn(gen, d.className, member);
	}
}

export function emitDeferredClassValue(gen: JSGenerator, node: Node): void {
	emitIndent(gen);
	emitClassDeclInner(gen, node, true);
}

function emitStaticMethodFn(gen: JSGenerator, className: string, member: Node): void {
	const d = member.data as MethodDeclData;
	if (routineFlagSet(d.methodFlags).has(RoutineFlag.Extern)) return;
	if (routineFlagSet(d.methodFlags).has(RoutineFlag.Overload)) return;
	if (isGenericRoutine(member, d.methodFlags)) return;
	emitIndent(gen);
	const autoAsync = needsAutoAsync(d.methodFlags, d.methodBody);
	match (routineKindFlag(d.methodFlags)) {
		"async" => { emit(gen, "async function "); },
		"generator" => { emit(gen, autoAsync ? "async function* " : "function* "); },
		"async_generator" => { emit(gen, "async function* "); },
		_ => { emit(gen, autoAsync ? "async function " : "function "); },
	};
	const fnEmitted = jsSymbolName(gen, member.resolvedSym, className + "_" + d.methodName);
	declareBinding(gen, fnEmitted);
	emit(gen, fnEmitted);
	emit(gen, "(");
	emitJoinedSafeParams(gen, member, skipThisParams(d.methodParams), ", ", safeJsName);
	emit(gen, ") ");
	emitBodyOrEmpty(gen, d.methodBody);
	emitNewline(gen);
}

export function emitClassDecl(gen: JSGenerator, node: Node): void {
	if (classEmitsNoJs(node)) return;
	emitIndent(gen);
	emitClassDeclInner(gen, node);
}

// ===== Actor Declaration =====

// Same adapter shape the C backend's actorLower uses to build its state class.
export function emitActorDecl(gen: JSGenerator, node: Node): void {
	if (node.flags.has(NodeFlag.ExternC)) return;
	const d = node.data as ActorDeclData;
	// Tier-1 actor surface: the synthesized class carries a synthetic `pid`
	// field FIRST (before user field defaults — a default may read state, so
	// registration must already have run). The field body is emitted raw by
	// emitClassDeclInner's PropertyDecl arm (globalThis registry — a node-form
	// call would miss the bundle's module-qualified name mangling).
	const pidField = createNodeAt(NodeKind.PropertyDecl, {
		propName: "pid",
		propType: "int64",
		propIsStatic: false,
		propIsReadonly: true,
		propVisibility: "",
		propInitializer: null as unknown as Node,
	} as PropertyDeclData, node.location);
	const body: Node[] = [pidField];
	for (const m of d.actorBody) body.push(m);
	const cls = createNodeAt(NodeKind.ClassDecl, {
		className: d.actorName,
		classDisplayName: d.actorName,
		classExtends: "",
		classBody: body,
		nameLocation: d.nameLocation,
		classImplements: [],
	} as ClassDeclData, node.location);
	cls.resolvedSym = node.resolvedSym;
	gen.actorHandle = pidField;
	emitIndent(gen);
	emitClassDeclInner(gen, cls);
	gen.actorHandle = null;
}

// ===== Method Declaration =====

// Strip leading "this" from param list — JS class methods have implicit this.
function skipThisParams(params: string[]): string[] {
	if (params.length > 0 && params[0] == "this") {
		const result: string[] = [];
		for (let i = 1; i < params.length; i += 1) { result.push(params[i]); }
		return result;
	}
	return params;
}

export function emitMethodDecl(gen: JSGenerator, node: Node): void {
	const d = node.data as MethodDeclData;
	emitMethodDeclNamed(gen, node, jsMethodMemberName(d.methodName, node.resolvedSym));
}

function emitMethodDeclNamed(gen: JSGenerator, node: Node, memberName: string): void {
	const d = node.data as MethodDeclData;
	if (routineFlagSet(d.methodFlags).has(RoutineFlag.Extern)) return;
	if (routineFlagSet(d.methodFlags).has(RoutineFlag.Overload)) return;
	if (isGenericRoutine(node, d.methodFlags)) return;
	emitIndent(gen);
	if (d.methodIsStatic) { emit(gen, "static "); }
	const autoAsync = needsAutoAsync(d.methodFlags, d.methodBody);
	match (routineKindFlag(d.methodFlags)) {
		"async" => { emit(gen, "async "); },
		"generator" => { emit(gen, autoAsync ? "async *" : "*"); },
		"async_generator" => { emit(gen, "async *"); },
		_ => { if (autoAsync) emit(gen, "async "); },
	};
	emit(gen, memberName);
	emit(gen, "(");
	emitJoinedSafeParams(gen, node, skipThisParams(d.methodParams), ", ", safeJsName);
	emit(gen, ") ");
	emitBodyOrEmpty(gen, d.methodBody);
	emitNewline(gen);
}

function isActorMessage(node: Node): boolean {
	const d = node.data as MethodDeclData;
	if (routineFlagSet(d.methodFlags).has(RoutineFlag.Extern) || routineFlagSet(d.methodFlags).has(RoutineFlag.Overload)) return false;
	return d.methodName != "onTerminate" && d.methodName != "onExit" && d.methodName != "onDown" && d.methodName != "onIdle";
}

function emitActorMessageMethod(gen: JSGenerator, node: Node): void {
	const d = node.data as MethodDeclData;
	useActorRuntime(gen);
	const memberName = jsMethodMemberName(d.methodName, node.resolvedSym);
	const implName = "$impl_" + memberName;
	emitMethodDeclNamed(gen, node, implName);
	const params = skipThisParams(d.methodParams);
	emitActorMessageEntry(gen, node, memberName, implName, params, isVoidMessage(d) ? "send" : "call");
	if (isVoidMessage(d)) emitActorMessageEntry(gen, node, JS_ACTOR_CALL_PREFIX + memberName, implName, params, "call");
}

// A void method's `send` entry is what an unawaited call reaches; an awaited call reaches its
// `call` entry, which settles when the method has run.
function emitActorMessageEntry(gen: JSGenerator, node: Node, entryName: string, implName: string, params: string[], verb: string): void {
	const d = node.data as MethodDeclData;
	emitIndent(gen);
	emit(gen, entryName);
	emit(gen, "(");
	emitJoinedSafeParams(gen, node, params, ", ", safeJsName);
	emit(gen, ") { ");
	const skipped = d.methodParams.length - params.length;
	for (let i = 0; i < params.length; i += 1) {
		const sym = node.paramSyms != null && i + skipped < node.paramSyms.length ? node.paramSyms[i + skipped] : null;
		const copyFn = sym != null ? valueCopyFnName(gen, sym.symbolType) : "";
		if (copyFn != "") emit(gen, `${safeJsName(params[i])} = ${copyFn}(${safeJsName(params[i])}); `);
	}
	emit(gen, verb == "send" ? "msActorRt().send(this, () => this." : "return msActorRt().call(this, () => this.");
	emit(gen, implName);
	emit(gen, "(");
	emitJoinedSafeParams(gen, node, params, ", ", safeJsName);
	emit(gen, ")); }\n");
}

// ===== Constructor Declaration =====

export function emitConstructorDecl(gen: JSGenerator, node: Node): void {
	const d = node.data as ConstructorDeclData;
	emitIndent(gen);
	emit(gen, "constructor(");
	emitJoinedSafeParams(gen, node, d.ctorParams, ", ", safeJsName);
	emit(gen, ") ");
	emitBodyOrEmpty(gen, d.ctorBody);
	emitNewline(gen);
}

function rankedCtorBodies(classNode: Node): Node[] {
	const sym = classNode.resolvedSym;
	if (sym == null || ctorBodiesOf(sym.instantiatedFrom ?? sym).length < 2) return [];
	return (classNode.data as ClassDeclData).classBody.filter((m: Node): boolean => m.kind == NodeKind.ConstructorDecl);
}

function ctorArgsName(bodies: Node[]): string {
	const spells = (name: string): boolean => bodies.some((ctor: Node): boolean => {
		const d = ctor.data as ConstructorDeclData;
		if (d.ctorParams.some((p: string): boolean => safeJsName(p) == name)) return true;
		return d.ctorBody != null && anyDescendant(d.ctorBody, (x: Node): Visit => x.kind == NodeKind.Identifier && (x.data as IdentifierData).name == name ? Visit.Hit : Visit.Descend);
	});
	let name = "$args";
	let n = 0;
	while (spells(name)) {
		n += 1;
		name = `$args${n}`;
	}
	return name;
}

function emitConstructorBodies(gen: JSGenerator, bodies: Node[]): void {
	const args = ctorArgsName(bodies);
	emitIndent(gen);
	emit(gen, `constructor(...${args}) {\n`);
	gen.indentLevel = gen.indentLevel + 1;
	let first: Node | null = null;
	for (const body of bodies) {
		const position = ctorBodyPosition(body.resolvedSym);
		if (position == 0) {
			first = body;
			continue;
		}
		emitIndent(gen);
		emit(gen, `if (${args}[0] === ${ctorBodyMark(gen, position)}) `);
		emitConstructorBody(gen, body, args, true);
	}
	if (first != null) {
		emitIndent(gen);
		emitConstructorBody(gen, first, args, false);
	}
	gen.indentLevel = gen.indentLevel - 1;
	emitIndent(gen);
	emit(gen, "}\n");
}

function emitConstructorBody(gen: JSGenerator, node: Node, args: string, marked: boolean): void {
	const d = node.data as ConstructorDeclData;
	emit(gen, "{\n");
	gen.indentLevel = gen.indentLevel + 1;
	if (d.ctorParams.length > 0) {
		emitIndent(gen);
		emit(gen, marked ? "let [, " : "let [");
		emitJoinedSafeParams(gen, node, d.ctorParams, ", ", safeJsName);
		emit(gen, `] = ${args};\n`);
	}
	emitIndent(gen);
	emitBodyOrEmpty(gen, d.ctorBody);
	emitNewline(gen);
	if (marked) {
		emitIndent(gen);
		emit(gen, "return;\n");
	}
	gen.indentLevel = gen.indentLevel - 1;
	emitIndent(gen);
	emit(gen, "}\n");
}

// ===== Import Declaration =====

export function emitImportDecl(gen: JSGenerator, node: Node): void {
	const d = node.data as ImportDeclData;
	// std/meta is the compile-time AST/macro API — no runtime JS counterpart.
	if (d.importSource == "std/meta" || (d.importSource.length >= 9 && d.importSource.slice(0, 9) == "std/meta/")) return;
	// Bundle: every module shares one flat scope and names carry module
	// identity, so cross-module references need no binding statement.
	if (gen.bundleMode || node.flags.has(NodeFlag.TypeOnlyImport)) return;
	// Multi-file: named bindings are derived from actual references
	// (recordNeededImport), so the source import contributes only module
	// evaluation order — a bare side-effect import.
	if (gen.multiFile) {
		const spec = lookupImportSpec(gen, d.importSource);
		if (spec == "") return;
		if (d.importNames.length == 1 && d.importNames[0] == "*") {
			gen.moduleRequests = gen.moduleRequests + `import * as ${d.importAliases[0]} from "${spec}";\n`;
		} else {
			gen.moduleRequests = gen.moduleRequests + `import "${spec}";\n`;
		}
		return;
	}
	// Non-bundle mode: ES module import
	emitIndent(gen);
	if (d.importNames.length == 0) {
		emit(gen, "import \"");
		emit(gen, convertImportPath(d.importSource));
		emit(gen, "\";\n");
		return;
	}
	// Namespace import: import * as ns from "path"
	if (d.importNames.length == 1 && d.importNames[0] == "*") {
		emit(gen, "import * as ");
		emit(gen, d.importAliases[0]);
		emit(gen, " from \"");
		emit(gen, convertImportPath(d.importSource));
		emit(gen, "\";\n");
		return;
	}
	emit(gen, "import { ");
	for (let i = 0; i < d.importNames.length; i += 1) {
		if (i > 0) emit(gen, ", ");
		emit(gen, d.importNames[i]);
		if (i < d.importAliases.length && d.importAliases[i] != "" && d.importAliases[i] != d.importNames[i]) {
			emit(gen, " as ");
			emit(gen, d.importAliases[i]);
		}
	}
	emit(gen, " } from \"");
	emit(gen, convertImportPath(d.importSource));
	emit(gen, "\";\n");
}

// ===== Export Declaration =====

function recordBundleExport(gen: JSGenerator, name: string, local: string): void {
	gen.exportedNames.push(name);
	gen.bundleExportLocals.push(local);
}

function bundleDefaultLocal(gen: JSGenerator): string {
	return mangleQualified("default", mangleModuleName(buildModuleNameRoots(), gen.sourceFile));
}

function emitBundleDefaultExport(gen: JSGenerator, exprStmt: Node, declaration: string): void {
	const local = bundleDefaultLocal(gen);
	emitIndent(gen);
	emit(gen, `${declaration}${local} = `);
	emitCopyOnRead(gen, (exprStmt.data as ExprStmtData).expr);
	emit(gen, ";\n");
	recordBundleExport(gen, "default", local);
}

export function emitDeferredDefaultExport(gen: JSGenerator, node: Node): void {
	gen.staticSlots.push(`let ${bundleDefaultLocal(gen)};\n`);
	emitBundleDefaultExport(gen, (node.data as ExportDeclData).exportedDecl, "");
}

export function emitExportDecl(gen: JSGenerator, node: Node): void {
	const d = node.data as ExportDeclData;
	const inner = d.exportedDecl;
	// Star re-export: export * from "path"
	if (inner.kind == NodeKind.ImportDecl) {
		if (inner.flags.has(NodeFlag.TypeOnlyImport)) return;
		const imp = inner.data as ImportDeclData;
		const star = imp.importNames.length == 1 && imp.importNames[0] == "*" && imp.importAliases[0] != "*" ? `* as ${imp.importAliases[0]}` : "*";
		if (gen.multiFile) {
			const spec = lookupImportSpec(gen, imp.importSource);
			if (spec == "") return;
			let clause = star;
			if (imp.importNames.length != 1 || imp.importNames[0] != "*") {
				const bindings: string[] = [];
				for (let i = 0; i < imp.importNames.length; i += 1) {
					const name = exportedBindingName(imp.importNames[i]);
					const alias = exportedBindingName(imp.importAliases[i]);
					bindings.push(name == alias ? name : `${name} as ${alias}`);
				}
				clause = `{ ${bindings.join(", ")} }`;
			}
			gen.moduleRequests = gen.moduleRequests + `export ${clause} from "${spec}";\n`;
			return;
		}
		if (imp.importNames.length == 1 && imp.importNames[0] == "*") {
			if (!gen.bundleMode) {
				emitIndent(gen);
				emit(gen, `export ${star} from "`);
				emit(gen, convertImportPath(imp.importSource));
				emit(gen, "\";\n");
			}
			return;
		}
	}
	// Skip type-only exports (no JS output)
	if (inner.kind == NodeKind.InterfaceDecl) return;
	if (inner.kind == NodeKind.StructDecl) return;
	if (inner.kind == NodeKind.TypeAliasDecl) return;
	if (inner.kind == NodeKind.ExternDecl) return;
	// Compile-time-only — no runtime JS (mirrors the bare-decl skip in jsgen.ms)
	if (inner.kind == NodeKind.MacroDecl) return;
	if (inner.kind == NodeKind.ComptimeBlock) return;
	if (inner.kind == NodeKind.FunctionDecl && !emittableFunctionDecl(inner)) return;
	if (inner.kind == NodeKind.ClassDecl && !classEmitsShell(inner)) { emitClassDecl(gen, inner); return; }
	const isDefault = node.flags.has(NodeFlag.ExportDefault);
	if (gen.bundleMode) {
		if (isDefault && inner.kind == NodeKind.ExprStmt) {
			emitBundleDefaultExport(gen, inner, "const ");
			return;
		}
		let declName = "";
		if (inner.kind == NodeKind.FunctionDecl && !isExtensionRoutine((inner.data as FunctionDeclData).fnFlags)) { declName = (inner.data as FunctionDeclData).fnName; }
		else if (inner.kind == NodeKind.VariableDecl) { declName = (inner.data as VariableDeclData).declName; }
		else if (inner.kind == NodeKind.ClassDecl) { declName = (inner.data as ClassDeclData).className; }
		const before = gen.buf.length;
		emitNode(gen, inner);
		if (declName != "" && gen.buf.length > before) recordBundleExport(gen, isDefault ? "default" : declName, jsSymbolName(gen, inner.resolvedSym, declName));
		return;
	}
	// Non-bundle: ES module export
	if (inner.kind == NodeKind.ClassDecl && classEmitsNoJs(inner)) return;
	if (inner.kind == NodeKind.ActorDecl && inner.flags.has(NodeFlag.ExternC)) return;
	if (gen.multiFile && !isDefault && inner.kind == NodeKind.FunctionDecl && inner.resolvedSym != null) {
		const fnName = (inner.data as FunctionDeclData).fnName;
		const own = jsSymbolName(gen, inner.resolvedSym, fnName);
		const exported = jsExportedFunctionName(gen, inner.resolvedSym, fnName);
		if (own != exported) {
			gen.exportedNames.push(exported);
			gen.aliasedExports.push(`${own} as ${exported}`);
			emitIndent(gen);
			emitFunctionDeclInner(gen, inner);
			return;
		}
	}
	if (gen.multiFile && inner.kind == NodeKind.EnumDecl) {
		const ed = inner.data as EnumDeclData;
		emitIndent(gen);
		emitEnumDeclInner(gen, inner);
		gen.exportedNames.push(safeJsName(ed.enumName));
		emitIndent(gen);
		emit(gen, `export ${jsEnumObject(safeJsName(ed.enumName), ed)}`);
		return;
	}
	emitIndent(gen);
	emit(gen, isDefault ? "export default " : "export ");
	if (isDefault && inner.kind == NodeKind.ExprStmt) {
		emitCopyOnRead(gen, (inner.data as ExprStmtData).expr);
		emit(gen, ";\n");
		return;
	}
	match (inner.kind) {
		NodeKind.FunctionDecl => {
			if (gen.multiFile) { gen.exportedNames.push(jsSymbolName(gen, inner.resolvedSym, (inner.data as FunctionDeclData).fnName)); }
			emitFunctionDeclInner(gen, inner);
		},
		NodeKind.VariableDecl => {
			const vd = inner.data as VariableDeclData;
			if (gen.multiFile) { gen.exportedNames.push(safeJsName(vd.declName)); }
			emit(gen, declaredVariable(inner.resolvedSym, vd.declKind, safeJsName(vd.declName)));
			if (vd.initializer != null) {
				emit(gen, " = ");
				emitNode(gen, vd.initializer);
			}
			emit(gen, ";\n");
		},
		NodeKind.EnumDecl => { emitEnumDeclInner(gen, inner); },
		NodeKind.ClassDecl => {
			if (gen.multiFile) { gen.exportedNames.push(jsSymbolName(gen, inner.resolvedSym, (inner.data as ClassDeclData).className)); }
			emitClassDeclInner(gen, inner);
		},
		NodeKind.ActorDecl => {
			if (gen.multiFile) { gen.exportedNames.push(jsSymbolName(gen, inner.resolvedSym, (inner.data as ActorDeclData).actorName)); }
			emitActorDecl(gen, inner);
		},
		_ => { emitNode(gen, inner); },
	};
}

// ===== Decorated Declaration =====

export function emitDecoratedDecl(gen: JSGenerator, node: Node): void {
	const d = node.data as DecoratedDeclData;
	// Skip decorators, just emit the inner declaration
	emitNode(gen, d.decoratedNode);
}
