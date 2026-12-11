import { expansionOf, markExpansion } from "../../checker/visibility";
import { macroParamNames } from "../../ast/macroParams";
import {
	Node, NodeKind, NodeFlag, SymbolKind, SourceLocation, Symbol, Type, TypeKind, createNodeAt,
	ProgramData, ExportDeclData, ClassDeclData, ActorDeclData, DecoratedDeclData,
	MacroInvocationData, MacroDeclData, MethodDeclData, PropertyDeclData, FunctionDeclData,
	BlockStmtData, VariableDeclData, ArrowFunctionData, CallExprData, IdentifierData,
	ConstructorDeclData, ExprStmtData, BinaryExprData, MemberExprData, BuiltinKind, backEdges } from "../../ast/node";
import { markUsedIn, CheckerContext, Severity, addError, createContext, sgSortRecords } from "../../checker/context";
import { lookupSymbol, makeSymbol, hasFlag, SymbolFlag, ScopeKind } from "../../checker/symbol";
import { collectOneDirective } from "../../checker/checkPass";
import { registerApplyDecorators, registerDecoratorDefers, registerApplyDecoratedStmt } from "../../checker/checkerCallbacks";
import { collectOneStatement, collectTopLevel, getDeclName } from "../../checker/collectPass";
import { isBuiltinDirective, isIntrinsicDecorator, intrinsicOnly, recordFieldDecorators, resolveDecoratorSymbol } from "../../checker/decoratorHelpers";
import { expandAutoAccessor, expandAutoAccessors, isAutoAccessorField, autoAccessorStorageName } from "../../checker/autoAccessor";
import { ensureShaped, fillForwardSymbol, declaredParentClass, resolveAnnotation } from "../../checker/resolvePass";
import { declaringModuleCtx } from "../../checker/instantiate";
import { cloneNodeForCheck } from "../../monomorphize/clone";
import { fieldInitAssignment } from "../../transform/lowering/ctorLower";
import { parseSource } from "../../parser/statements/validation";
import { sgQueryAtPosition } from "../../checker/suggest";
import { callMacroEngineCompiler, callMacroBodyPreparer, pushActiveMetaCtx, popActiveMetaCtx } from "./callbacks";
import {
	RaiserValue, RaiserValueKind, RaiserObjectHeap, RaiserArrayHeap,
	heapAllocString, heapAllocStoredString, heapStringText, raiserBool, raiserNil, raiserArray,
	heapAllocArray, heapArrayPush, heapArrayLen, heapArrayGet, heapObjectGetField,
} from "../../raiser/value";
import { callWithComptimeHostPolicy } from "./hostPolicy";
import { vmReleaseHeaps } from "../../raiser/vm";
import { nodeToValue, valueToExpansion, takeWireRefusals } from "./bridge";
import { nextQuoteGensymSuffix } from "../../checker/template";
import { forEachChild } from "../../ast/visitor";
import { metaNodeType, metaNodeKindType } from "./stdTags";

// The names the wrapper binds; a decorator body placed inside it must not see them.
const wrapperBindings = ["value", "kind", "name", "isStatic", "isPrivate", "metaKeys", "metaValues", "inheritedKeys", "inheritedValues", "init", "sink", "get", "set", "has", "__dec", "r0", "r"];
const decoratorBodyName = "$dec:__dec";

function wrapperName(name: string): string {
	return wrapperBindings.includes(name) ? "$dec:" + name : name;
}

function gensymWrapper(node: Node): void {
	if (node == null) return;
	if (node.kind == NodeKind.Identifier) {
		const id = node.data as IdentifierData;
		id.name = wrapperName(id.name);
	} else if (node.kind == NodeKind.VariableDecl) {
		const vd = node.data as VariableDeclData;
		vd.declName = wrapperName(vd.declName);
	} else if (node.kind == NodeKind.FunctionDecl) {
		const fd = node.data as FunctionDeclData;
		fd.params = fd.params.map((p: string): string => wrapperName(p));
	}
	forEachChild(node, gensymWrapper);
}

function rebaseLocations(node: Node, loc: SourceLocation): void {
	if (node == null) return;
	node.location = loc;
	forEachChild(node, (child: Node): void => { rebaseLocations(child, loc); });
}

const applyFnName = "__decoratorApply";
const shapeVoid: int32 = 0;
const shapeNode: int32 = 1;
const shapeTransformer: int32 = 2;

interface MemberInits {
	fieldName: string;
	isStatic: boolean;
	stmts: Node[];
}

interface ClassPlan {
	classNode: Node;
	className: string;
	isActor: boolean;
	metaKeys: string[];
	metaValues: Node[];
	inheritedKeys: string[];
	inheritedValues: Node[];
	seeded: boolean;
	memberInits: MemberInits[];
	activeInits: MemberInits;
	staticInits: Node[];
	accessorParts: Node[];
}

interface TargetInfo {
	kind: string;
	name: string;
	isStatic: boolean;
}

function hasUserDecorator(ctx: CheckerContext, decorators: Node[]): boolean {
	for (const d of decorators) {
		if (d.kind != NodeKind.MacroInvocation) continue;
		const md = d.data as MacroInvocationData;
		if (isBuiltinDirective(md.macroName) || isIntrinsicDecorator(ctx, md.macroName)) continue;
		return true;
	}
	return false;
}

function memberCarriesDecorator(ctx: CheckerContext, body: Node[]): boolean {
	for (const m of body) {
		if (m == null || m.kind != NodeKind.DecoratedDecl) continue;
		if (hasUserDecorator(ctx, (m.data as DecoratedDeclData).decorators)) return true;
	}
	return false;
}

export function decoratorRewritesStmt(ctx: CheckerContext, stmt: Node): boolean {
	let node = stmt;
	if (node != null && node.kind == NodeKind.DecoratedDecl) {
		const dd = node.data as DecoratedDeclData;
		if (hasUserDecorator(ctx, dd.decorators)) return true;
		node = dd.decoratedNode;
	}
	const decl = unwrapExport(node);
	if (decl == null) return false;
	if (decl.kind == NodeKind.ClassDecl) return memberCarriesDecorator(ctx, (decl.data as ClassDeclData).classBody);
	if (decl.kind == NodeKind.ActorDecl) return memberCarriesDecorator(ctx, (decl.data as ActorDeclData).actorBody);
	return false;
}

let _pendingStmts: Node[] = [];
let _pendingDone: boolean[] = [];
let _pendingResults: Node[] = [];
let _pendingExtras: Node[][] = [];

function applyStatementAt(ctx: CheckerContext, index: int32): void {
	if (_pendingDone[index]) return;
	_pendingDone[index] = true;
	const stmt = _pendingStmts[index];
	const after: Node[] = [];
	const deferred = decoratorRewritesStmt(ctx, stmt);
	const originalName = deferred ? deferredDeclName(stmt) : "";
	const rewritten = applyToStatement(ctx, stmt, after);
	if (deferred) finishDeferredStatement(ctx, originalName, rewritten);
	_pendingResults[index] = rewritten;
	_pendingExtras[index] = after;
}

function applyPendingClass(ctx: CheckerContext, sym: Symbol): void {
	for (let i = 0; i < _pendingStmts.length; i += 1) {
		if (_pendingDone[i]) continue;
		const decl = deferredDeclOf(_pendingStmts[i]);
		if (decl == null || decl.resolvedSym != sym) continue;
		applyStatementAt(ctx, i);
		return;
	}
}

export function applyDecorators(ctx: CheckerContext, program: Node): void {
	if (program.kind != NodeKind.Program) return;
	const pd = program.data as ProgramData;
	const stmts = pd.programStmts;
	const outerStmts = _pendingStmts;
	const outerDone = _pendingDone;
	const outerResults = _pendingResults;
	const outerExtras = _pendingExtras;
	_pendingStmts = stmts;
	_pendingDone = [];
	_pendingResults = [];
	_pendingExtras = [];
	for (const stmt of stmts) {
		_pendingDone.push(false);
		_pendingResults.push(stmt);
		_pendingExtras.push([]);
	}
	for (let i = 0; i < stmts.length; i += 1) applyStatementAt(ctx, i);
	const out: Node[] = [];
	for (let i = 0; i < stmts.length; i += 1) {
		out.push(_pendingResults[i]);
		for (const s of _pendingExtras[i]) out.push(s);
	}
	pd.programStmts = out;
	_pendingStmts = outerStmts;
	_pendingDone = outerDone;
	_pendingResults = outerResults;
	_pendingExtras = outerExtras;
}

function deferredDeclOf(stmt: Node): Node {
	let node = stmt;
	if (node != null && node.kind == NodeKind.DecoratedDecl) {
		node = (node.data as DecoratedDeclData).decoratedNode;
	}
	const decl = unwrapExport(node);
	if (decl == null) return null as unknown as Node;
	if (decl.kind != NodeKind.ClassDecl && decl.kind != NodeKind.ActorDecl) return null as unknown as Node;
	return decl;
}

function deferredDeclName(stmt: Node): string {
	const decl = deferredDeclOf(stmt);
	if (decl == null) return "";
	return getDeclName(decl);
}

function replacementKeepsName(ctx: CheckerContext, originalName: string, decl: Node): boolean {
	if (originalName == "" || getDeclName(decl) == originalName) return true;
	addError(ctx, `decorator replacement must keep the name '${originalName}'`, decl.location.line, decl.location.column);
	return false;
}

export function applyDecoratedStmt(ctx: CheckerContext, stmt: Node, after: Node[]): Node {
	const originalName = deferredDeclName(stmt);
	const rewritten = applyToStatement(ctx, stmt, after);
	const decl = deferredDeclOf(rewritten);
	if (decl != null && !replacementKeepsName(ctx, originalName, decl)) return stmt;
	return rewritten;
}

function finishDeferredStatement(ctx: CheckerContext, originalName: string, rewritten: Node): void {
	const decl = deferredDeclOf(rewritten);
	if (decl == null) {
		collectOneStatement(ctx, rewritten);
		return;
	}
	if (!replacementKeepsName(ctx, originalName, decl)) return;
	const sym = decl.resolvedSym;
	if (sym == null) {
		collectOneStatement(ctx, rewritten);
		return;
	}
	if (!hasFlag(sym, SymbolFlag.Forward)) return;
	sym.declNode = decl;
	fillForwardSymbol(ctx, sym);
}

function unwrapExport(node: Node): Node {
	if (node != null && node.kind == NodeKind.ExportDecl) {
		const ed = node.data as ExportDeclData;
		if (ed.exportedDecl != null) return ed.exportedDecl;
	}
	return node;
}

function applyToStatement(ctx: CheckerContext, stmt: Node, after: Node[]): Node {
	let node = stmt;
	let wrapper: Node = null as unknown as Node;
	if (node.kind == NodeKind.DecoratedDecl) {
		wrapper = node;
		node = (wrapper.data as DecoratedDeclData).decoratedNode;
		if (node == null || node.kind == NodeKind.BlockStmt) return stmt;
		for (const dec of (wrapper.data as DecoratedDeclData).decorators) collectOneDirective(ctx, dec);
	}
	const decl = unwrapExport(node);
	if (decl == null) return node;
	const isClass = decl.kind == NodeKind.ClassDecl;
	const isActor = decl.kind == NodeKind.ActorDecl;
	if (!isClass && !isActor) {
		if (wrapper == null) return node;
		const wd = wrapper.data as DecoratedDeclData;
		if (!isStructGetter(decl)) {
			runDecorators(ctx, wd.decorators, decl, null as unknown as ClassPlan);
			return node;
		}
		const getter = decorateStructGetter(ctx, wd.decorators, decl);
		if (node.kind == NodeKind.ExportDecl) (node.data as ExportDeclData).exportedDecl = getter;
		else node = getter;
		const kept = intrinsicOnly(ctx, wd.decorators);
		if (kept.length == 0) return node;
		wd.decorators = kept;
		wd.decoratedNode = node;
		return wrapper;
	}
	const plan = newPlan(ctx, decl, isActor);
	applyToMembers(ctx, plan);
	let finalDecl = decl;
	if (wrapper != null) {
		finalDecl = runDecorators(ctx, (wrapper.data as DecoratedDeclData).decorators, decl, plan);
	}
	if (finalDecl != decl) plan.classNode = finalDecl;
	finishPlan(ctx, plan, after);
	if (finalDecl != decl) {
		if (node.kind == NodeKind.ExportDecl) {
			(node.data as ExportDeclData).exportedDecl = finalDecl;
		} else {
			node = finalDecl;
		}
	}
	return node;
}

function isStructGetter(node: Node): boolean {
	return node.kind == NodeKind.FunctionDecl && node.flags.has(NodeFlag.Accessor);
}

function decorateStructGetter(ctx: CheckerContext, decorators: Node[], getter: Node): Node {
	const plan = newPlan(ctx, getter, false);
	const decorated = runDecorators(ctx, decorators, getter, plan);
	const label = accessorLabel((getter.data as FunctionDeclData).fnName);
	if (plan.staticInits.length > 0) {
		addError(ctx, `addInitializer on struct ${label} is not supported: a struct has no constructor to run it`, getter.location.line, getter.location.column);
	}
	if (plan.metaKeys.length > 0) {
		addError(ctx, `context.metadata on struct ${label} is not supported: a struct keeps no decorator metadata`, getter.location.line, getter.location.column);
	}
	return decorated;
}

function newPlan(ctx: CheckerContext, decl: Node, isActor: boolean): ClassPlan {
	const name = getDeclName(decl);
	const metaKeys: string[] = [];
	const metaValues: Node[] = [];
	const inheritedKeys: string[] = [];
	const inheritedValues: Node[] = [];
	const memberInits: MemberInits[] = [];
	const staticInits: Node[] = [];
	return {
		classNode: decl,
		className: name,
		isActor: isActor,
		metaKeys: metaKeys,
		metaValues: metaValues,
		inheritedKeys: inheritedKeys,
		inheritedValues: inheritedValues,
		seeded: false,
		memberInits: memberInits,
		activeInits: null as unknown as MemberInits,
		staticInits: staticInits,
		accessorParts: [] as Node[],
	};
}

function addInheritedPair(plan: ClassPlan, key: string, value: Node): void {
	for (const k of plan.inheritedKeys) {
		if (k == key) return;
	}
	plan.inheritedKeys.push(key);
	plan.inheritedValues.push(value);
}

function seedInheritedMetadata(ctx: CheckerContext, plan: ClassPlan): void {
	if (plan == null || plan.seeded) return;
	plan.seeded = true;
	if (plan.classNode.kind != NodeKind.ClassDecl) return;
	let cls = planClassSymbol(plan);
	let depth = 0;
	while (depth < 64) {
		const parentSym = declaredParentClass(ctx, cls);
		if (parentSym == null || parentSym.symbolKind != SymbolKind.Class) return;
		applyPendingClass(ctx, parentSym);
		for (let i = 0; i < parentSym.metaKeys.length; i += 1) {
			addInheritedPair(plan, parentSym.metaKeys[i], parentSym.metaValues[i]);
		}
		cls = parentSym;
		depth += 1;
	}
}

function planBody(plan: ClassPlan): Node[] {
	if (plan.isActor) return (plan.classNode.data as ActorDeclData).actorBody;
	return (plan.classNode.data as ClassDeclData).classBody;
}

function memberCategory(member: Node): int32 {
	if (member.kind == NodeKind.MethodDecl) {
		return (member.data as MethodDeclData).methodIsStatic ? 0 : 1;
	}
	if (isAutoAccessorField(member)) return 1;
	if (member.kind == NodeKind.PropertyDecl) {
		return (member.data as PropertyDeclData).propIsStatic ? 2 : 3;
	}
	return 4;
}

function applyToMembers(ctx: CheckerContext, plan: ClassPlan): void {
	if (!plan.isActor) {
		const cd = plan.classNode.data as ClassDeclData;
		cd.classBody = expandAutoAccessors(cd.classBody);
	}
	let body = planBody(plan);
	for (let category = 0; category < 5; category += 1) {
		for (let i = 0; i < body.length; i += 1) {
			const member = body[i];
			if (member == null || member.kind != NodeKind.DecoratedDecl) continue;
			const dd = member.data as DecoratedDeclData;
			const inner = dd.decoratedNode;
			if (inner == null || memberCategory(inner) != category) continue;
			const accessor = isAutoAccessorField(inner);
			if (accessor) plan.accessorParts = expandAutoAccessor(inner);
			else recordFieldDecorators(ctx, planClassSymbol(plan), dd);
			const stmts: Node[] = [];
			const initsField = accessor ? autoAccessorStorageName((inner.data as PropertyDeclData).propName)
				: inner.kind == NodeKind.PropertyDecl ? (inner.data as PropertyDeclData).propName : "";
			const inits: MemberInits = { fieldName: initsField, isStatic: category == 0 || category == 2, stmts: stmts };
			plan.activeInits = inits;
			const rewritten = runDecorators(ctx, dd.decorators, inner, plan);
			plan.activeInits = null as unknown as MemberInits;
			if (stmts.length > 0) plan.memberInits.push(inits);
			const kept = intrinsicOnly(ctx, dd.decorators);
			if (accessor) {
				if (kept.length > 0) {
					addError(ctx, `Accessor field '${(inner.data as PropertyDeclData).propName}': a compiler intrinsic decorator does not apply to an accessor field`, inner.location.line, inner.location.column);
				}
				const parts = plan.accessorParts;
				plan.accessorParts = [] as Node[];
				body = withAccessorParts(body, i, parts);
				(plan.classNode.data as ClassDeclData).classBody = body;
				i += 2;
			} else if (kept.length == 0) {
				body[i] = rewritten;
			} else {
				dd.decorators = kept;
				dd.decoratedNode = rewritten;
			}
		}
	}
}

function withAccessorParts(body: Node[], at: int32, parts: Node[]): Node[] {
	const out: Node[] = [];
	for (let k = 0; k < body.length; k += 1) {
		if (k != at) {
			out.push(body[k]);
			continue;
		}
		for (const p of parts) out.push(p);
	}
	return out;
}

function decoratorPositionValid(target: Node): boolean {
	return target.kind == NodeKind.ClassDecl
		|| target.kind == NodeKind.ActorDecl
		|| target.kind == NodeKind.MethodDecl
		|| target.kind == NodeKind.PropertyDecl
		|| isStructGetter(target);
}

function runDecorators(ctx: CheckerContext, decorators: Node[], target: Node, plan: ClassPlan): Node {
	let current = target;
	for (let i = decorators.length - 1; i >= 0; i -= 1) {
		const dec = decorators[i];
		if (dec.kind != NodeKind.MacroInvocation) continue;
		const md = dec.data as MacroInvocationData;
		if (isIntrinsicDecorator(ctx, md.macroName, dec)) continue;
		if (plan == null || current == null || !decoratorPositionValid(current)) {
			addError(ctx, "Decorators are not valid here", dec.location.line, dec.location.column);
			if (current != null) current.flags = current.flags.incl(NodeFlag.DecoratorRefused);
			continue;
		}
		current = runDecorator(ctx, dec, md, current, plan);
	}
	return current;
}

function targetInfo(target: Node): TargetInfo {
	if (target.kind == NodeKind.MethodDecl) {
		const md = target.data as MethodDeclData;
		if (target.flags.has(NodeFlag.Accessor)) {
			return { kind: md.methodName.startsWith("get_") ? "getter" : "setter", name: md.methodName.slice(4, md.methodName.length), isStatic: md.methodIsStatic };
		}
		return { kind: "method", name: md.methodName, isStatic: md.methodIsStatic };
	}
	if (isStructGetter(target)) {
		const fd = target.data as FunctionDeclData;
		return { kind: "getter", name: fd.fnName.slice(4, fd.fnName.length), isStatic: false };
	}
	if (target.kind == NodeKind.PropertyDecl) {
		const pd = target.data as PropertyDeclData;
		return { kind: isAutoAccessorField(target) ? "accessor" : "field", name: pd.propName, isStatic: pd.propIsStatic };
	}
	if (target.kind == NodeKind.ActorDecl) {
		return { kind: "class", name: (target.data as ActorDeclData).actorName, isStatic: false };
	}
	return { kind: "class", name: (target.data as ClassDeclData).className, isStatic: false };
}

function accessorLabel(methodName: string): string {
	if (methodName.startsWith("get_")) return `getter '${methodName.slice(4, methodName.length)}'`;
	if (methodName.startsWith("set_")) return `setter '${methodName.slice(4, methodName.length)}'`;
	return `method '${methodName}'`;
}

function routineName(routine: Node): string {
	if (routine.kind == NodeKind.FunctionDecl) return (routine.data as FunctionDeclData).fnName;
	return (routine.data as MethodDeclData).methodName;
}

function routineIdentity(routine: Node): string {
	if (routine.kind == NodeKind.FunctionDecl) return `${(routine.data as FunctionDeclData).fnName} ${(routine.data as FunctionDeclData).fnFlags}`;
	return routineName(routine);
}

function kindLabel(kind: NodeKind): string {
	if (kind == NodeKind.ClassDecl) return "class";
	if (kind == NodeKind.ActorDecl) return "actor";
	if (kind == NodeKind.MethodDecl) return "method";
	if (kind == NodeKind.PropertyDecl) return "field";
	return "node";
}

function declaringCtx(ctx: CheckerContext, sym: Symbol): CheckerContext {
	const declCtx = declaringModuleCtx(ctx, sym);
	if (declCtx == null) throw new Error(`internal: decorator '${sym.name}' is declared in '${sym.modulePath}', which has no checked scope`);
	return declCtx;
}

function arrowReturnText(t: string): string {
	let depth: int32 = 0;
	for (let i = 0; i < t.length; i += 1) {
		const two = t.slice(i, i + 2);
		if (two == "=>" && depth == 0) return t.slice(i + 2, t.length);
		const c = t.slice(i, i + 1);
		if (c == "(" || c == "<" || c == "[" || c == "{") depth += 1;
		else if (c == ")" || c == "]" || c == "}") depth -= 1;
		else if (c == ">" && two != "=>") depth -= 1;
	}
	return "";
}

function trimText(t: string): string {
	let start: int32 = 0;
	let end: int32 = t.length;
	while (start < end && (t.slice(start, start + 1) == " " || t.slice(start, start + 1) == "\t")) start += 1;
	while (end > start && (t.slice(end - 1, end) == " " || t.slice(end - 1, end) == "\t")) end -= 1;
	return t.slice(start, end);
}

function macroDeclNode(sym: Symbol): Node {
	if (sym.declNode == null || sym.declNode.kind != NodeKind.MacroDecl) {
		throw new Error(`internal: macro '${sym.name}' reaches the decorator expander without its declaration node`);
	}
	return sym.declNode;
}

function macroDeclReturnRaw(decl: Node): string {
	if (decl == null) return "";
	return (decl.data as MacroDeclData).macroDeclReturnType;
}

function arrowParamCount(t: string): int32 {
	let depth: int32 = 0;
	let count: int32 = 0;
	let started = false;
	let sawAny = false;
	let i: int32 = 0;
	while (i < t.length) {
		const two = t.slice(i, i + 2);
		if (two == "=>") { i += 2; continue; }
		const c = t.slice(i, i + 1);
		i += 1;
		if (!started) {
			if (c == "(") { started = true; depth = 1; }
			continue;
		}
		if (c == "(" || c == "<" || c == "[" || c == "{") depth += 1;
		else if (c == ")" || c == ">" || c == "]" || c == "}") {
			depth -= 1;
			if (depth == 0) return sawAny ? count + 1 : 0;
		} else if (c == "," && depth == 1) count += 1;
		else if (c != " " && c != "\t") sawAny = true;
	}
	return sawAny ? count + 1 : 0;
}

function decoratorArity(sym: Symbol, decl: Node, isMacro: boolean, isFactory: boolean): int32 {
	if (isMacro) {
		if (isFactory) return arrowParamCount(macroDeclReturnRaw(decl));
		return decl == null ? 0 : (decl.data as MacroDeclData).macroDeclParams.length;
	}
	const t = sym.symbolType;
	if (t == null || t.kind != TypeKind.Function) return 0;
	if (!isFactory) return t.typeChildren.length;
	const r = t.typeReturn;
	if (r == null || r.kind != TypeKind.Function) return 0;
	return r.typeChildren.length;
}

function peelAliases(t: Type | null): Type | null {
	let peeled = t;
	while (peeled != null && peeled.kind == TypeKind.Alias) peeled = peeled.typeReturn;
	return peeled;
}

function macroReturnType(regCtx: CheckerContext, decl: Node, isFactory: boolean, loc: SourceLocation): Type | null {
	const text = trimText(macroDeclReturnRaw(decl));
	if (text == "") return null;
	let t = peelAliases(resolveAnnotation(text, regCtx, loc.line, loc.column));
	if (isFactory) {
		if (t == null || t.kind != TypeKind.Function) return null;
		t = t.typeReturn;
	}
	return t;
}

function functionReturnType(sym: Symbol, isFactory: boolean): Type | null {
	const t = sym.symbolType;
	if (t == null || t.kind != TypeKind.Function) return null;
	let r = t.typeReturn;
	if (isFactory) {
		if (r == null || r.kind != TypeKind.Function) return null;
		r = r.typeReturn;
	}
	return r;
}

function classifyType(declared: Type | null): int32 {
	const t = peelAliases(declared);
	if (t == null || t.kind == TypeKind.Void) return shapeVoid;
	if (t.kind == TypeKind.Function) return shapeTransformer;
	return shapeNode;
}

function wrapperSource(isMacro: boolean, signature: string, shape: int32, arity: int32, accessor: boolean, accessorType: string): string {
	const memberExprKind = NodeKind.MemberExpr as int32;
	const binaryExprKind = NodeKind.BinaryExpr as int32;
	const boolLitKind = NodeKind.BooleanLiteral as int32;
	const nodeT = metaNodeType;
	const kindT = metaNodeKindType;
	let s = `function __decoratorApply(value: ${nodeT}, kind: string, name: string, isStatic: boolean, isPrivate: boolean, metaKeys: string[], metaValues: ${nodeT}[], inheritedKeys: string[], inheritedValues: ${nodeT}[], init: ${nodeT}` + (accessor ? `, accGet: ${nodeT}, accSet: ${nodeT}` : ``) + `) {\n`;
	s = s + `\tconst sink: ${nodeT}[] = [];\n`;
	s = s + `\tconst get = (recv: ${nodeT}): ${nodeT} => ({ kind: ${memberExprKind} as ${kindT}, line: recv.line, column: recv.column, object: recv, property: name, isOptional: false });\n`;
	s = s + `\tconst set = (recv: ${nodeT}, v: ${nodeT}): ${nodeT} => ({ kind: ${binaryExprKind} as ${kindT}, line: recv.line, column: recv.column, operator: "=", left: get(recv), right: v });\n`;
	s = s + `\tconst has = (recv: ${nodeT}): ${nodeT} => ({ kind: ${boolLitKind} as ${kindT}, line: recv.line, column: recv.column, boolValue: true });\n`;
	if (isMacro) s = s + `\tconst __dec = ${signature} => {};\n`;
	const contextArg = arity >= 2
		? `, { kind: kind, name: name, static: isStatic, private: isPrivate, metadata: { keys: metaKeys, values: metaValues, inheritedKeys: inheritedKeys, inheritedValues: inheritedValues }, addInitializer: (stmt: ${nodeT}): void => { sink.push(stmt); }, access: { get: get, set: set, has: has } }`
		: "";
	if (accessor) s = s + "\tconst target" + (accessorType != "" ? ": " + accessorType : "") + " = { get: accGet, set: accSet };\n";
	const call = "__callee__(" + (accessor ? "target" : "value") + contextArg + ")";
	if (accessor && shape != shapeVoid) {
		s = s + "\tconst r = " + call + ";\n\tconst ri = r.init;\n";
		s = s + "\treturn { result: null, accGet: r.get, accSet: r.set, accInit: ri == null ? init : ri(init), initializers: sink, metaKeys: metaKeys, metaValues: metaValues };\n}\n";
		return s;
	}
	if (shape == shapeTransformer) {
		s = s + "\tconst r0 = " + call + ";\n\tconst r = r0(init);\n";
	} else {
		s = s + "\tconst r = " + call + ";\n";
	}
	s = s + "\treturn { result: r, initializers: sink, metaKeys: metaKeys, metaValues: metaValues };\n}\n";
	return s;
}

function calleeName(call: Node): string {
	const cd = call.data as CallExprData;
	if (cd.callee != null && cd.callee.kind == NodeKind.Identifier) return (cd.callee.data as IdentifierData).name;
	return "";
}

function buildCallee(sym: Symbol, md: MacroInvocationData, isMacro: boolean, isFactory: boolean, loc: SourceLocation): Node {
	let callee: Node = createNodeAt(NodeKind.Identifier, { name: isMacro ? decoratorBodyName : sym.name }, loc);
	if (isFactory) {
		const factoryArgs: Node[] = [];
		for (const a of md.macroArgs) factoryArgs.push(cloneNodeForCheck(a));
		callee = createNodeAt(NodeKind.CallExpr, {
			callee: callee, arguments: factoryArgs, isDirectCall: true, resolvedOverloadIdx: -1,
		}, loc);
	}
	return callee;
}

function buildWrapper(ctx: CheckerContext, sym: Symbol, decl: Node, md: MacroInvocationData, isFactory: boolean, shape: int32, accessor: boolean, loc: SourceLocation): Node {
	const isMacro = sym.symbolKind == SymbolKind.Macro;
	let paramList = "";
	let accessorType = "";
	let macroBody: Node = null as unknown as Node;
	if (isMacro) {
		if (decl == null) {
			addError(ctx, `macro '${sym.name}' has no declaration in its declaring module`, loc.line, loc.column);
			return null as unknown as Node;
		}
		const macroDecl = decl.data as MacroDeclData;
		const params = macroParamNames(macroDecl);
		const types = macroDecl.macroDeclParamTypes;
		for (let i = 0; i < params.length; i += 1) {
			if (i > 0) paramList = paramList + ", ";
			paramList = paramList + params[i];
			if (i < types.length && types[i] != "") paramList = paramList + ": " + types[i];
		}
		if (!isFactory && types.length > 0) accessorType = types[0];
		macroBody = callMacroBodyPreparer(cloneNodeForCheck(macroDecl.macroDeclBody), ctx, sym, sym.name);
	}
	const arity = decoratorArity(sym, decl, isMacro, isFactory);
	const returnType = macroDeclReturnRaw(decl);
	const signature = "(" + paramList + ")" + (returnType != "" ? ": " + returnType : "");
	const pr = parseSource(wrapperSource(isMacro, signature, shape, arity, accessor, accessorType));
	if (!pr.ok) {
		addError(ctx, `decorator '${sym.name}': wrapper parse failed: ${pr.error}`, loc.line, loc.column);
		return null as unknown as Node;
	}
	const program = pr.value;
	rebaseLocations(program, loc);
	gensymWrapper(program);
	const fn = (program.data as ProgramData).programStmts[0];
	const stmts = ((fn.data as FunctionDeclData).fnBody.data as BlockStmtData).statements;
	for (const st of stmts) {
		if (st.kind != NodeKind.VariableDecl) continue;
		const vd = st.data as VariableDeclData;
		if (vd.declName == decoratorBodyName && macroBody != null && vd.initializer != null && vd.initializer.kind == NodeKind.ArrowFunction) {
			(vd.initializer.data as ArrowFunctionData).arrowBody = macroBody;
		} else if (vd.initializer != null && vd.initializer.kind == NodeKind.CallExpr && calleeName(vd.initializer) == "__callee__") {
			(vd.initializer.data as CallExprData).callee = buildCallee(sym, md, isMacro, isFactory, loc);
		}
	}
	return program;
}

function readStrings(arrHeap: RaiserArrayHeap, v: RaiserValue): string[] {
	const out: string[] = [];
	if (v.kind != RaiserValueKind.Array) return out;
	const len = heapArrayLen(arrHeap, v.intVal) as int32;
	for (let i = 0; i < len; i += 1) {
		out.push(heapStringText(arrHeap, heapArrayGet(arrHeap, v.intVal, i)));
	}
	return out;
}

function readNodes(objHeap: RaiserObjectHeap, arrHeap: RaiserArrayHeap, v: RaiserValue, loc: SourceLocation, gensym: string): Node[] {
	const out: Node[] = [];
	if (v.kind != RaiserValueKind.Array) return out;
	const len = heapArrayLen(arrHeap, v.intVal) as int32;
	for (let i = 0; i < len; i += 1) {
		const item = heapArrayGet(arrHeap, v.intVal, i);
		if (item.kind == RaiserValueKind.Nil) continue;
		out.push(valueToExpansion(item, objHeap, arrHeap, loc, gensym));
	}
	return out;
}

function adoptReplacement(old: Node, replacement: Node): void {
	replacement.resolvedSym = old.resolvedSym;
	if (old.resolvedSym != null && old.resolvedSym.declNode == old) old.resolvedSym.declNode = replacement;
}

function runDecorator(ctx: CheckerContext, dec: Node, md: MacroInvocationData, target: Node, plan: ClassPlan): Node {
	const loc = dec.location;
	const name = md.macroName;
	const sym = resolveDecoratorSymbol(ctx, name);
	if (sym == null) {
		addError(ctx, `Cannot find name '${name}'`, loc.line, loc.column);
		return target;
	}
	if (sym.symbolKind != SymbolKind.Function && sym.symbolKind != SymbolKind.Macro) {
		addError(ctx, `'${name}' is not callable as a decorator`, loc.line, loc.column);
		return target;
	}
	markUsedIn(ctx, sym);
	const isMacro = sym.symbolKind == SymbolKind.Macro;
	const isFactory = md.macroHasParens;
	const regCtx = declaringCtx(ctx, sym);
	const decl = isMacro ? macroDeclNode(sym) : (null as unknown as Node);
	if (!isMacro && (sym.symbolType == null || sym.symbolType.kind != TypeKind.Function)) ensureShaped(sym, regCtx);
	const shape = isMacro
		? classifyType(macroReturnType(regCtx, decl, isFactory, loc))
		: classifyType(functionReturnType(sym, isFactory));
	const info = targetInfo(target);
	const accessor = info.kind == "accessor";
	if (shape == shapeTransformer && info.kind != "field" && !accessor) {
		addError(ctx, `decorator '${name}' returns an initializer function, which only a field decorator may do`, loc.line, loc.column);
		return target;
	}
	const program = buildWrapper(ctx, sym, decl, md, isFactory, shape, accessor, loc);
	if (program == null) return target;
	const decoratorSourcePath = sym.modulePath != "" ? sym.modulePath : regCtx.modulePath;
	const result = callMacroEngineCompiler(program, ctx, applyFnName, regCtx);
	if (result == null) {
		addError(ctx, `decorator '${name}' evaluator unavailable`, loc.line, loc.column);
		return target;
	}
	let broken = false;
	for (const e of result.errors) {
		if (e.severity != Severity.Error) continue;
		addError(ctx, `decorator '${name}': ${e.message}`, e.line, e.column);
		broken = true;
	}
	if (broken || result.funcIdx < 0) {
		if (!broken) addError(ctx, `decorator '${name}' evaluator unavailable`, loc.line, loc.column);
		return target;
	}
	const vm = result.vm;
	const objHeap = vm.objectHeap;
	const arrHeap = vm.arrayHeap;
	seedInheritedMetadata(ctx, plan);
	const keysHandle = heapAllocArray(arrHeap);
	for (const k of plan.metaKeys) heapArrayPush(arrHeap, keysHandle, heapAllocStoredString(arrHeap, k));
	const valuesHandle = heapAllocArray(arrHeap);
	for (const v of plan.metaValues) heapArrayPush(arrHeap, valuesHandle, nodeToValue(v, objHeap, arrHeap));
	const inheritedKeysHandle = heapAllocArray(arrHeap);
	for (const k of plan.inheritedKeys) heapArrayPush(arrHeap, inheritedKeysHandle, heapAllocStoredString(arrHeap, k));
	const inheritedValuesHandle = heapAllocArray(arrHeap);
	for (const v of plan.inheritedValues) heapArrayPush(arrHeap, inheritedValuesHandle, nodeToValue(v, objHeap, arrHeap));
	let initVal = raiserNil();
	const initField = accessor ? plan.accessorParts[0] : target;
	if (initField.kind == NodeKind.PropertyDecl) {
		const pd = initField.data as PropertyDeclData;
		if (pd.propInitializer != null) initVal = nodeToValue(pd.propInitializer, objHeap, arrHeap);
	}
	const args: RaiserValue[] = [
		accessor ? raiserNil() : nodeToValue(target, objHeap, arrHeap),
		heapAllocString(arrHeap, info.kind), heapAllocString(arrHeap, info.name), raiserBool(info.isStatic), raiserBool(false),
		raiserArray(keysHandle), raiserArray(valuesHandle),
		raiserArray(inheritedKeysHandle), raiserArray(inheritedValuesHandle), initVal,
	];
	if (accessor) {
		args.push(nodeToValue(plan.accessorParts[1], objHeap, arrHeap));
		args.push(nodeToValue(plan.accessorParts[2], objHeap, arrHeap));
	}
	let res = raiserNil();
	{
		pushActiveMetaCtx(ctx, loc.line, loc.column);
		defer popActiveMetaCtx();
		res = callWithComptimeHostPolicy(vm, result.funcIdx, args, decoratorSourcePath);
	}
	if (vm.error != "") {
		addError(ctx, `decorator '${name}' failed: ${vm.error}`, loc.line, loc.column);
		vmReleaseHeaps(vm);
		return target;
	}
	if (vm.diagMessage != "") {
		const diagMsg = vm.diagMessage;
		const diagLine = vm.diagLine > 0 ? vm.diagLine as int32 : loc.line;
		const diagCol = vm.diagColumn > 0 ? vm.diagColumn as int32 : loc.column;
		vm.diagMessage = "";
		addError(ctx, `decorator '${name}': ${diagMsg}`, diagLine, diagCol);
		vmReleaseHeaps(vm);
		return target;
	}
	if (res.kind != RaiserValueKind.Object) {
		addError(ctx, `decorator '${name}' produced no result object`, loc.line, loc.column);
		vmReleaseHeaps(vm);
		return target;
	}
	const h = res.intVal;
	const gensym = nextQuoteGensymSuffix();
	plan.metaKeys = readStrings(arrHeap, heapObjectGetField(arrHeap, objHeap, h, "metaKeys"));
	plan.metaValues = readNodes(objHeap, arrHeap, heapObjectGetField(arrHeap, objHeap, h, "metaValues"), loc, gensym);
	const inits = readNodes(objHeap, arrHeap, heapObjectGetField(arrHeap, objHeap, h, "initializers"), loc, gensym);
	const friends = isMacro ? expansionOf(ctx, target, sym.modulePath) : ([] as string[]);
	for (const s of inits) markExpansion(ctx, s, friends);
	for (const s of inits) {
		if (info.kind == "class" || plan.activeInits == null) plan.staticInits.push(s);
		else plan.activeInits.stmts.push(s);
	}
	const rv = heapObjectGetField(arrHeap, objHeap, h, "result");
	let outNode = target;
	if (accessor) {
		if (shape != shapeVoid) {
			const parts = plan.accessorParts;
			for (let slot = 1; slot <= 2; slot += 1) {
				const v = heapObjectGetField(arrHeap, objHeap, h, slot == 1 ? "accGet" : "accSet");
				if (v.kind == RaiserValueKind.Nil) continue;
				const part = valueToExpansion(v, objHeap, arrHeap, loc, gensym);
				const wantName = (parts[slot].data as MethodDeclData).methodName;
				if (part == null || part.kind != NodeKind.MethodDecl || (part.data as MethodDeclData).methodName != wantName) {
					const got = part == null ? "nothing" : part.kind == NodeKind.MethodDecl ? accessorLabel((part.data as MethodDeclData).methodName) : kindLabel(part.kind);
					addError(ctx, `decorator '${name}' on accessor '${info.name}' must return a ${accessorLabel(wantName)} as '${slot == 1 ? "get" : "set"}', got ${got}`, loc.line, loc.column);
					continue;
				}
				part.flags = part.flags.incl(NodeFlag.Accessor);
				markExpansion(ctx, part, friends);
				parts[slot] = part;
			}
			const iv = heapObjectGetField(arrHeap, objHeap, h, "accInit");
			(parts[0].data as PropertyDeclData).propInitializer = iv.kind == RaiserValueKind.Nil ? (null as unknown as Node) : valueToExpansion(iv, objHeap, arrHeap, loc, gensym);
			markExpansion(ctx, parts[0], friends);
		}
	} else if (shape == shapeTransformer) {
		const pd = target.data as PropertyDeclData;
		pd.propInitializer = rv.kind == RaiserValueKind.Nil ? (null as unknown as Node) : valueToExpansion(rv, objHeap, arrHeap, loc, gensym);
		markExpansion(ctx, target, friends);
	} else if (shape == shapeNode && rv.kind != RaiserValueKind.Nil) {
		const replacement = valueToExpansion(rv, objHeap, arrHeap, loc, gensym);
		const accessorMethod = target.flags.has(NodeFlag.Accessor);
		const renamed = accessorMethod && replacement != null && replacement.kind == target.kind
			&& routineIdentity(replacement) != routineIdentity(target);
		if (replacement == null || replacement.kind != target.kind || renamed) {
			const got = replacement == null ? "nothing" : renamed ? accessorLabel(routineName(replacement)) : kindLabel(replacement.kind);
			const want = accessorMethod ? `${info.kind} '${info.name}'` : kindLabel(target.kind);
			const article = want == "actor" ? "an" : "a";
			addError(ctx, `decorator '${name}' on ${article} ${want} must return ${article} ${want} or nothing, got ${got}`, loc.line, loc.column);
		} else {
			if (accessorMethod) replacement.flags = replacement.flags.incl(NodeFlag.Accessor);
			adoptReplacement(target, replacement);
			markExpansion(ctx, replacement, friends);
			outNode = replacement;
		}
	}
	for (const refusal of takeWireRefusals()) {
		const at = refusal.location.line > 0 ? refusal.location : loc;
		addError(ctx, `decorator '${name}': ${refusal.message}`, at.line, at.column);
	}
	vmReleaseHeaps(vm);
	return outNode;
}

function isSuperCall(stmt: Node): boolean {
	if (stmt.kind != NodeKind.ExprStmt) return false;
	const e = (stmt.data as ExprStmtData).expr;
	if (e == null || e.kind != NodeKind.CallExpr) return false;
	return calleeName(e) == "super";
}

function bareMember(member: Node): Node {
	if (member != null && member.kind == NodeKind.DecoratedDecl) {
		const dd = member.data as DecoratedDeclData;
		if (dd.decoratedNode != null) return dd.decoratedNode;
	}
	return member;
}

function instanceFieldNames(body: Node[]): string[] {
	const names: string[] = [];
	for (const m of body) {
		const member = bareMember(m);
		if (member.kind != NodeKind.PropertyDecl) continue;
		const pd = member.data as PropertyDeclData;
		if (!pd.propIsStatic) names.push(pd.propName);
	}
	return names;
}

function instanceInitStatements(plan: ClassPlan): Node[] {
	const body = planBody(plan);
	const fields = instanceFieldNames(body);
	const out: Node[] = [];
	for (const inits of plan.memberInits) {
		if (inits.isStatic) continue;
		let declaredField = false;
		for (const name of fields) {
			if (name == inits.fieldName) declaredField = true;
		}
		if (declaredField) continue;
		for (const s of inits.stmts) out.push(s);
	}
	for (const m of body) {
		const member = bareMember(m);
		if (member.kind != NodeKind.PropertyDecl) continue;
		const pd = member.data as PropertyDeclData;
		if (pd.propIsStatic) continue;
		if (pd.propInitializer != null) out.push(fieldInitAssignment(member, null, null));
		for (const inits of plan.memberInits) {
			if (inits.isStatic || inits.fieldName != pd.propName) continue;
			for (const s of inits.stmts) out.push(s);
		}
	}
	return out;
}

function injectIntoConstructor(plan: ClassPlan, stmts: Node[]): void {
	const cd = plan.classNode.data as ClassDeclData;
	let ctor: Node = null as unknown as Node;
	for (const m of cd.classBody) {
		if (m.kind == NodeKind.ConstructorDecl) ctor = m;
	}
	if (ctor == null) {
		const loc = plan.classNode.location;
		const noParams: string[] = [];
		const noTypes: string[] = [];
		const noDefaults: Node[] = [];
		const statements: Node[] = [];
		const body = createNodeAt(NodeKind.BlockStmt, { statements: statements }, loc);
		ctor = createNodeAt(NodeKind.ConstructorDecl, {
			ctorParams: noParams, ctorParamTypes: noTypes, ctorBody: body, ctorDefaults: noDefaults, ctorVisibility: "", ctorParamProps: [], ctorFlags: cd.classExtends == "" ? "" : "implicitDerivedConstructor",
		}, loc);
		cd.classBody.push(ctor);
	}
	const body = (ctor.data as ConstructorDeclData).ctorBody.data as BlockStmtData;
	let at: int32 = 0;
	if (body.statements.length > 0 && isSuperCall(body.statements[0])) at = 1;
	const merged: Node[] = [];
	for (let i = 0; i < at; i += 1) merged.push(body.statements[i]);
	for (const s of stmts) merged.push(s);
	for (let i = at; i < body.statements.length; i += 1) merged.push(body.statements[i]);
	body.statements = merged;
}

function planClassSymbol(plan: ClassPlan): Symbol {
	const sym = plan.classNode.resolvedSym;
	if (sym == null) throw new Error(`internal: class '${plan.className}' reached decorator application without its symbol`);
	return sym;
}

function finishPlan(ctx: CheckerContext, plan: ClassPlan, after: Node[]): void {
	if (plan.metaKeys.length > 0) {
		const sym = planClassSymbol(plan);
		if (sym != null) {
			sym.metaKeys = plan.metaKeys;
			for (const value of plan.metaValues) ctx.outOfTree.push(value);
			sym.metaValues = backEdges(plan.metaValues);
		}
	}
	if (plan.memberInits.length > 0) {
		if (plan.isActor) {
			addError(ctx, `addInitializer on actor members is not supported`, plan.classNode.location.line, plan.classNode.location.column);
		} else {
			const instanceInits = instanceInitStatements(plan);
			if (instanceInits.length > 0) injectIntoConstructor(plan, instanceInits);
		}
	}
	if (plan.isActor || !declaredAtModuleScope(ctx)) {
		for (const inits of plan.memberInits) {
			if (!inits.isStatic) continue;
			for (const s of inits.stmts) after.push(s);
		}
		for (const s of plan.staticInits) after.push(s);
		return;
	}
	insertStaticInitBlocks(plan);
}

function declaredAtModuleScope(ctx: CheckerContext): boolean {
	const k = ctx.table.current.scopeKind;
	return k == ScopeKind.Module || k == ScopeKind.Global;
}

function staticInitBlock(plan: ClassPlan, stmts: Node[]): Node {
	return createNodeAt(NodeKind.BlockStmt, { statements: stmts }, plan.classNode.location);
}

function insertStaticInitBlocks(plan: ClassPlan): void {
	let hasStatic = plan.staticInits.length > 0;
	for (const inits of plan.memberInits) {
		if (inits.isStatic) hasStatic = true;
	}
	if (!hasStatic) return;
	const cd = plan.classNode.data as ClassDeclData;
	const merged: Node[] = [];
	for (const inits of plan.memberInits) {
		if (inits.isStatic && inits.fieldName == "") merged.push(staticInitBlock(plan, inits.stmts));
	}
	for (const m of cd.classBody) {
		merged.push(m);
		const member = bareMember(m);
		if (member.kind != NodeKind.PropertyDecl) continue;
		const pd = member.data as PropertyDeclData;
		if (!pd.propIsStatic) continue;
		for (const inits of plan.memberInits) {
			if (!inits.isStatic || inits.fieldName != pd.propName) continue;
			merged.push(staticInitBlock(plan, inits.stmts));
		}
	}
	if (plan.staticInits.length > 0) merged.push(staticInitBlock(plan, plan.staticInits));
	const body = cd.classBody;
	body.length = 0;
	for (const m of merged) body.push(m);
}

registerApplyDecorators(applyDecorators);
registerDecoratorDefers(decoratorRewritesStmt);
registerApplyDecoratedStmt(applyDecoratedStmt);

test "intrinsic decorator definitions survive function and distinct wrapper consumption" {
	const pr = parseSource("@builtin(\"delegate\") export extern function delegate(): void;\nstruct Data { value: int32; }\nfunction read(this data: Data): int32 { return data.value; }\ntype Wrapped = distinct Data;\n@delegate function read(this data: Wrapped): int32;\n@delegate type Fields = distinct Data;\n");
	assert pr.ok;
	const ctx = createContext();
	ctx.modulePath = "/delegate-navigation.ms";
	collectTopLevel(ctx, pr.value);
	applyDecorators(ctx, pr.value);
	sgSortRecords(ctx.symRecords);
	const declaration = lookupSymbol(ctx.table, "delegate");
	assert declaration != null;
	const routine = sgQueryAtPosition(ctx, 5, 3);
	assert routine != null;
	assert routine.sym == declaration;
	assert routine.modulePath == "/delegate-navigation.ms";
	assert routine.location.line == 1;
	const fields = sgQueryAtPosition(ctx, 6, 3);
	assert fields != null;
	assert fields.sym == declaration;
	assert fields.modulePath == "/delegate-navigation.ms";
	assert fields.location.line == 1;
	assert sgQueryAtPosition(ctx, 5, 1) == null;
	assert sgQueryAtPosition(ctx, 5, 10) == null;
}

test "an intrinsic member wrapper is consumed into the method symbol before the apply pass" {
	const pr = parseSource("class Calc {\n\t@builtin(\"Echo\") loud(): int32 { return 1; }\n\tn: int32 = 1;\n}\n");
	assert pr.ok;
	const ctx = createContext();
	collectTopLevel(ctx, pr.value);
	applyDecorators(ctx, pr.value);
	const cls = (pr.value.data as ProgramData).programStmts[0];
	assert cls.kind == NodeKind.ClassDecl;
	const body = (cls.data as ClassDeclData).classBody;
	assert body[0].kind == NodeKind.MethodDecl;
	assert body[0].resolvedSym != null;
	assert body[0].resolvedSym.builtinKind == BuiltinKind.Echo;
}

test "an intrinsic member wrapper beside a user decorator is consumed by the fill after the apply pass" {
	const pr = parseSource("macro keep(value: Node): Node { return value; }\n@keep\nclass Calc {\n\t@builtin(\"Echo\") loud(): int32 { return 1; }\n}\n");
	assert pr.ok;
	const ctx = createContext();
	collectTopLevel(ctx, pr.value);
	const cls = (pr.value.data as ProgramData).programStmts[1];
	assert cls.kind == NodeKind.DecoratedDecl;
	const inner = (cls.data as DecoratedDeclData).decoratedNode;
	assert inner.kind == NodeKind.ClassDecl;
	assert (inner.data as ClassDeclData).classBody[0].kind == NodeKind.DecoratedDecl;
	const sym = lookupSymbol(ctx.table, "Calc");
	assert sym != null && hasFlag(sym, SymbolFlag.Forward);
	sym.declNode = inner;
	fillForwardSymbol(ctx, sym);
	const body = (inner.data as ClassDeclData).classBody;
	assert body[0].kind == NodeKind.MethodDecl;
	assert body[0].resolvedSym != null;
	assert body[0].resolvedSym.builtinKind == BuiltinKind.Echo;
}

test "an intrinsic field wrapper is recorded on the class symbol before it is stripped" {
	const pr = parseSource("class Doc {\n\t@exportName(\"doc_id\") id: string = \"\";\n\t@builtin(\"DocLoud\") loud(): int32 { return 1; }\n\tname: string = \"\";\n}\n");
	assert pr.ok;
	const ctx = createContext();
	collectTopLevel(ctx, pr.value);
	const cls = (pr.value.data as ProgramData).programStmts[0];
	const body = (cls.data as ClassDeclData).classBody;
	assert body[0].kind == NodeKind.PropertyDecl;
	const sym = lookupSymbol(ctx.table, "Doc");
	assert sym != null;
	assert sym.fieldDecoratorNames.length == 1;
	assert sym.fieldDecoratorNames[0] == "id";
	assert sym.fieldDecorators[0].length == 1;
	assert (sym.fieldDecorators[0][0].data as MacroInvocationData).macroName == "exportName";
}

function exprStmtProperty(stmt: Node): string {
	if (stmt.kind != NodeKind.ExprStmt) return "";
	const e = (stmt.data as ExprStmtData).expr;
	if (e == null || e.kind != NodeKind.BinaryExpr) return "";
	const left = (e.data as BinaryExprData).left;
	if (left == null || left.kind != NodeKind.MemberExpr) return "";
	return (left.data as MemberExprData).property;
}

test "member initializers land in the constructor in tsc order" {
	const pr = parseSource("class C {\n\ta: int32 = 1;\n\tm(): void { }\n\tb: int32 = 2;\n\tc: int32;\n\tconstructor() { }\n}\n");
	assert pr.ok;
	const ctx = createContext();
	const cls = (pr.value.data as ProgramData).programStmts[0];
	const body = (cls.data as ClassDeclData).classBody;
	const plan = newPlan(ctx, cls, false);
	const loc = cls.location;
	const mInit = createNodeAt(NodeKind.ExprStmt, { expr: createNodeAt(NodeKind.Identifier, { name: "mInit" }, loc) }, loc);
	const bInit = createNodeAt(NodeKind.ExprStmt, { expr: createNodeAt(NodeKind.Identifier, { name: "bInit" }, loc) }, loc);
	plan.memberInits.push({ fieldName: "b", isStatic: false, stmts: [bInit] });
	plan.memberInits.push({ fieldName: "", isStatic: false, stmts: [mInit] });
	const after: Node[] = [];
	finishPlan(ctx, plan, after);
	const ctor = (body[4].data as ConstructorDeclData).ctorBody.data as BlockStmtData;
	assert ctor.statements.length == 4;
	assert ctor.statements[0] == mInit;
	assert exprStmtProperty(ctor.statements[1]) == "a";
	assert exprStmtProperty(ctor.statements[2]) == "b";
	assert ctor.statements[3] == bInit;
	assert (body[0].data as PropertyDeclData).propInitializer == null;
	assert (body[2].data as PropertyDeclData).propInitializer == null;
	assert after.length == 0;
}

test "a class without member initializers keeps its field initializers in place" {
	const pr = parseSource("class D {\n\ta: int32 = 1;\n\tconstructor() { }\n}\n");
	assert pr.ok;
	const ctx = createContext();
	const cls = (pr.value.data as ProgramData).programStmts[0];
	const body = (cls.data as ClassDeclData).classBody;
	const plan = newPlan(ctx, cls, false);
	const after: Node[] = [];
	finishPlan(ctx, plan, after);
	assert (body[0].data as PropertyDeclData).propInitializer != null;
	assert ((body[1].data as ConstructorDeclData).ctorBody.data as BlockStmtData).statements.length == 0;
}

test "collect mints a decorated class in place" {
	const pr = parseSource("@x\nclass A {\n\tm(): void { }\n}\n\nfunction f(): void { }\n");
	assert pr.ok;
	const ctx = createContext();
	collectTopLevel(ctx, pr.value);
	const sym = lookupSymbol(ctx.table, "A");
	assert sym != null;
	assert sym.symbolKind == SymbolKind.Class;
	let classIdx = -1;
	let fnIdx = -1;
	let idx = 0;
	for (const s of ctx.table.current.symbols.values()) {
		if (s.name == "A") classIdx = idx;
		if (s.name == "f") fnIdx = idx;
		idx += 1;
	}
	assert classIdx >= 0;
	assert fnIdx >= 0;
	assert classIdx < fnIdx;
}

test "apply fills the minted class symbol exactly once" {
	const pr = parseSource("@x\nclass B {\n\tm(v: int32): void { }\n}\n");
	assert pr.ok;
	const ctx = createContext();
	collectTopLevel(ctx, pr.value);
	const before = lookupSymbol(ctx.table, "B");
	assert before != null;
	applyDecorators(ctx, pr.value);
	const after = lookupSymbol(ctx.table, "B");
	assert after == before;
	const cls = (pr.value.data as ProgramData).programStmts[0];
	assert cls.kind == NodeKind.ClassDecl;
	const md = (cls.data as ClassDeclData).classBody[0].data as MethodDeclData;
	let thisCount = 0;
	for (const p of md.methodParams) {
		if (p == "this") thisCount += 1;
	}
	assert thisCount == 1;
}
