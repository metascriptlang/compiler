import { Node, NodeKind, NodeData, createNodeAt, ProgramData, ClassDeclData, MethodDeclData, ConstructorDeclData, DecoratedDeclData, ExportDeclData, ActorDeclData, SymbolKind, Type } from "../../ast/node";
import { TransformContext, keepOutOfTree } from "../context";
import { setFlag, SymbolFlag, initFnName, makeSymbol } from "../../checker/symbol";
import { newSym, isGenericFn } from "../../checker/context";
import { ctorVariantIndex } from "../../checker/ctorRoutine";
import { createFunction, voidType, noneType } from "../../checker/types";
import { declGenericParams } from "../../checker/types";
import { classInitCName, mangledTypeName, buildModuleNameRoots } from "../../codegen/c/names";

// ===== Synthesize FunctionDecl from MethodDecl =====
//
// `collectClassMethod` already prepended "this" to methodParams + methodParamTypes
// for non-static methods, and aligned methodDefaults the same way (Bug 8 fix).
// The method's resolvedSym name is `<className>_<methodName>` with all
// mutatedParams / defaultParams / nativeName / declNode / state already wired —
// re-use it as-is on the synthesized FunctionDecl so codegen, default-fill,
// and cross-module lookup all behave identically.
export function methodToFunctionDecl(methodNode: Node, classGenerics: string): Node {
	const md = methodNode.data as MethodDeclData;
	// Method's resolvedSym already has the mangled name `<class>_<method>`.
	// Caller side (after extensionMethodLower) issues `<class>_<method>(receiver, args)`;
	// FunctionDecl mangling reads sym.name through resolvedSym, so using sym.name
	// keeps the call/decl pair in sync.
	const fnName = methodNode.resolvedSym != null && methodNode.resolvedSym.name != ""
		? methodNode.resolvedSym.name
		: md.methodName;
	const fnData: NodeData = {
		fnName: fnName,
		params: md.methodParams,
		fnParamTypes: md.methodParamTypes,
		fnBody: md.methodBody,
		fnFlags: templateFlags(md.methodFlags, md.methodIsStatic ? "" : classGenerics),
		fnReturnType: md.methodReturnType,
		fnDefaults: md.methodDefaults != null ? md.methodDefaults : [],
		nativeName: md.nativeName,
		nameLocation: md.nameLocation,
	};
	const fnNode = createNodeAt(NodeKind.FunctionDecl, fnData, methodNode.location);
	// Carry over checker-stamped state so downstream passes see a fully-shaped
	// FunctionDecl (typed signature, indirectParams analysis, defaultParams).
	fnNode.nodeType = methodNode.nodeType;
	fnNode.resolvedSym = methodNode.resolvedSym;
	fnNode.flags = methodNode.flags;
	fnNode.variantSlot = methodNode.variantSlot;
	fnNode.paramLocations = methodNode.paramLocations;
	fnNode.paramSyms = methodNode.paramSyms;
	fnNode.typeExpr = methodNode.typeExpr;
	fnNode.typeExprs = methodNode.typeExprs;
	return fnNode;
}

function templateFlags(flags: string, classGenerics: string): string {
	if (classGenerics == "" || isGenericFn(flags)) return flags;
	return flags != "" ? `${flags}|gen:${classGenerics}` : `gen:${classGenerics}`;
}

// Synthesize a `<Class>_init(this, ...)` FunctionDecl from a ConstructorDecl.
// The ctor body becomes the function body; `this` is prepended as the first
// parameter so the function shape mirrors any other instance method.
function ctorToInitFunction(classNode: Node, classGenerics: string, ctorNode: Node, ctx: TransformContext): Node {
	const cd = ctorNode.data as ConstructorDeclData;
	const className = (classNode.data as ClassDeclData).className;
	const initName = initFnName(className);
	const receiverType = classGenerics != "" ? `${className}<${classGenerics}>` : className;
	const newParams: string[] = ["this"];
	const newParamTypes: string[] = [receiverType];
	for (const p of cd.ctorParams) { newParams.push(p); }
	for (const t of cd.ctorParamTypes) { newParamTypes.push(t); }
	// Receiver-align defaults (same pattern Bug 8 fix uses for method defaults):
	// fillDefaults expects defaults[0] to be the (always-null) receiver slot.
	let defaults: Node[] = [];
	if (cd.ctorDefaults != null && cd.ctorDefaults.length > 0) {
		defaults.push(null as unknown as Node);
		for (const def of cd.ctorDefaults) { defaults.push(def); }
	}
	const fnData: NodeData = {
		fnName: initName,
		params: newParams,
		fnParamTypes: newParamTypes,
		fnBody: cd.ctorBody,
		fnFlags: templateFlags("", classGenerics),
		fnReturnType: "void",
		fnDefaults: defaults,
		nativeName: "",
		nameLocation: ctorNode.location,
	};
	const fnNode = createNodeAt(NodeKind.FunctionDecl, fnData, ctorNode.location);
	// Carry the resolved Function type from the ConstructorDecl (set in
	// resolveConstructorType). The signature already excludes the receiver
	// — codegen's genFunctionDecl reads the param list from `fnData.params`
	// (which DOES include "this") and types from `fnNode.nodeType.typeChildren`
	// (which doesn't), so we widen typeChildren by prepending the receiver
	// type to keep the two indexes aligned.
	if (ctorNode.nodeType != null && ctorNode.nodeType.typeChildren != null) {
		const ctorType = ctorNode.nodeType;
		// Receiver type is the class's declared type (Ref<Struct>). Widening
		// typeChildren with the right `this` type keeps `genFunctionDecl` /
		// `shouldIndirectParam` honest — without it, `this` codegens as `void*`.
		const classType = classNode.nodeType != null ? classNode.nodeType : noneType();
		const widenedChildren: Type[] = [classType];
		for (const t of ctorType.typeChildren) { widenedChildren.push(t); }
		const widenedNames: string[] = ["this"];
		for (const n of ctorType.typeNames) { widenedNames.push(n); }
		fnNode.nodeType = createFunction(widenedChildren, widenedNames, voidType());
		fnNode.nodeType.callConv = ctorType.callConv;
	} else {
		fnNode.nodeType = createFunction([], newParams, voidType());
	}
	const initSym = ctorNode.resolvedSym;
	if (initSym == null) throw new Error(`internal: constructor of '${className}' reached lowering without its routine symbol`);
	initSym.symbolType = fnNode.nodeType;
	setFlag(initSym, SymbolFlag.Exported);
	setFlag(initSym, SymbolFlag.ClassInit);
	if (classNode.resolvedSym != null) initSym.exportName = classInitCName(mangledTypeName(buildModuleNameRoots(), classNode.resolvedSym, className), ctorVariantIndex(initSym));
	initSym.location = ctorNode.location;
	initSym.declNode = fnNode;
	fnNode.resolvedSym = initSym;
	fnNode.flags = ctorNode.flags;
	fnNode.variantSlot = ctorNode.variantSlot;
	fnNode.paramLocations = ctorNode.paramLocations;
	fnNode.paramSyms = ctorNode.paramSyms;
	fnNode.typeExpr = ctorNode.typeExpr;
	fnNode.typeExprs = ctorNode.typeExprs;
	return fnNode;
}

// Re-wrap a lifted FunctionDecl in the original DecoratedDecl shell so the
// decorator info (name + args) keeps applying post-lift. genDecl reads the
// wrapper, so keeping it preserves `@decorator` semantics.
function rewrapDecorated(member: Node, dd: DecoratedDeclData, liftedFn: Node): Node {
	const newDecorated = createNodeAt(NodeKind.DecoratedDecl, {
		decorators: dd.decorators,
		decoratedNode: liftedFn,
	}, member.location);
	newDecorated.flags = member.flags;
	newDecorated.variantSlot = member.variantSlot;
	newDecorated.resolvedSym = liftedFn.resolvedSym;
	return newDecorated;
}

// Walk `class` / `actor` body, pull out every MethodDecl + ConstructorDecl
// (including DecoratedDecl wrappers), produce FunctionDecls. Returns the new
// body (PropertyDecl + non-callable DecoratedDecls only) plus the collected
// functions to insert at module top-level.
function liftMethodsFromClassBody(classNode: Node, body: Node[], ctx: TransformContext): { body: Node[], lifted: Node[] } {
	const newBody: Node[] = [];
	const lifted: Node[] = [];
	// Methods + ctors built before resolution need the class generics to render
	// the receiver type as `Foo<T>` rather than `Foo`.
	const classGenerics = classNode.kind == NodeKind.ClassDecl ? declGenericParams(classNode) : "";
	for (const member of body) {
		match (member.kind) {
			NodeKind.MethodDecl => {
				keepOutOfTree(ctx, member);
				lifted.push(methodToFunctionDecl(member, classGenerics));
			},
			NodeKind.ConstructorDecl => {
				lifted.push(ctorToInitFunction(classNode, classGenerics, member, ctx));
			},
			NodeKind.DecoratedDecl => {
				const dd = member.data as DecoratedDeclData;
				const inner = dd.decoratedNode;
				if (inner != null && inner.kind == NodeKind.MethodDecl) {
					keepOutOfTree(ctx, member);
					lifted.push(rewrapDecorated(member, dd, methodToFunctionDecl(inner, classGenerics)));
				} else if (inner != null && inner.kind == NodeKind.ConstructorDecl) {
					lifted.push(rewrapDecorated(member, dd, ctorToInitFunction(classNode, classGenerics, inner, ctx)));
				} else {
					newBody.push(member);
				}
			},
			_ => { newBody.push(member); },
		};
	}
	return { body: newBody, lifted };
}

// ===== Entry Point =====

export function lowerMethodToFunction(program: Node, ctx: TransformContext): Node {
	if (program.kind != NodeKind.Program) return program;
	const pd = program.data as ProgramData;
	const newStmts: Node[] = [];
	for (const stmt of pd.programStmts) {
		// Class / Actor at top level — possibly wrapped in ExportDecl. The
		// wrapper itself stays in `programStmts`; we only mutate the inner
		// classBody/actorBody in place and append the lifted FunctionDecls.
		let target = stmt;
		if (target.kind == NodeKind.ExportDecl) {
			target = (target.data as ExportDeclData).exportedDecl;
		}
		if (target == null) {
			newStmts.push(stmt);
			continue;
		}
		if (target.kind == NodeKind.ClassDecl) {
			const cd = target.data as ClassDeclData;
			const result = liftMethodsFromClassBody(target, cd.classBody, ctx);
			cd.classBody = result.body;
			newStmts.push(stmt);
			for (const fn of result.lifted) { newStmts.push(fn); }
			continue;
		}
		if (target.kind == NodeKind.ActorDecl) {
			// Actors register their methods as extension functions too; lifting
			// them gives the same uniform top-level FunctionDecl shape. The
			// `actorLower` transform has already rewritten send/call sites, so
			// no method users remain on the actor body.
			const ad = target.data as ActorDeclData;
			const result = liftMethodsFromClassBody(target, ad.actorBody, ctx);
			ad.actorBody = result.body;
			newStmts.push(stmt);
			for (const fn of result.lifted) { newStmts.push(fn); }
			continue;
		}
		newStmts.push(stmt);
	}
	pd.programStmts = newStmts;
	return program;
}
