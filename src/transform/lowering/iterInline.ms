import {
	Node, NodeKind, NodeFlag, DeclKind, Symbol, SymbolKind, SymbolFlag, SourceLocation, Type, TypeKind,
	ProgramData, IfStmtData, ForOfStmtData, ForInStmtData, ForStmtData, WhileStmtData, DoWhileStmtData, CallExprData,
	MemberExprData, MethodDeclData, ClassDeclData, UnaryExprData, NewExprData, ArrayLiteralData, ArrayAccessData, HiddenStdConvData, FunctionDeclData, ExprStmtData, YieldExprData, ReturnStmtData,
	TryCatchStmtData, BinaryExprData, UpdateExprData, ConditionalExprData, InlineFrame,
	HiddenDerefData, OutExprData, BreakStmtData, ContinueStmtData, IdentifierData,
	ArrayPatternData, BlockStmtData, VariableDeclData, TypeAssertionData, ArrowFunctionData, FunctionExprData,
	NumberLiteralData, ObjectLiteralData, StringLiteralData, BooleanLiteralData, createNode,
	DecoratedDeclData, ConstructorDeclData,
} from "../../ast/node";
import { InstantiationState } from "../../checker/instantiationState";
import { TransformContext, freshTempSym, freshOwnedSym, newLoweredSym, transformInstantiation } from "../context";
import { walkNode, mapChildren, hasEffect } from "../walker";
import { forEachChild } from "../../ast/visitor";
import { cloneNodeKeepSem } from "../../monomorphize/clone";
import { isLoopKind } from "./jumpRetarget";
import { isRoutineOrTestNode } from "../../ast/shape";
import { isAssignOp } from "../../ast/operators";
import { hasFlag, hasSymbolKey, symbolKey, overloadRoutine } from "../../checker/symbol";
import { placedInstanceOf, placedInstances, declaresUserHook } from "../../checker/instantiate";
import { DispatchRegistry, GcMode, dispatchEntryFor, dispatchOverridesFor, stdPathOf } from "../../checker/context";
import { methodToFunctionDecl } from "./methodToFunction";
import { ctorInitStatements } from "./ctorLower";
import { lowerMovedFieldInitTruthiness } from "../coercion/stringTruthiness";
import { isSuperReceiver } from "../../checker/visibility";
import { isStaticExtensionFlag } from "../../checker/context";
import { bodyIsErrorBlind } from "../../checker/raises";
import { isIterator, isSteppedIterator, isMaybeType, peelTransparentInstance, destrPositionalElemType, getIteratorYieldType, isFloatType, isIntegerType, isNumeric, isNarrowingIntConv, isWideningInt64Conv, peelToRepr, withoutUnowned, booleanType, declGenericParams } from "../../checker/types";
import { expandArrayRet, expandObjectRet } from "../desugar/destructuringLower";
import { Spiller, lowerAssign, lowerOperandList } from "./operandOrder";
import { sameType, numericConvRefuses } from "../../checker/compat";
import {
	makeBlock, makeVarDecl, makeIdentResolved, makeBreak, makeSwitchWrapper, makeExprStmt, makeHiddenDeref,
	extractBodyStmts, boolToDeclKind, makeNull, makeAssign, makeBinary, makeWhile, syntheticToken,
	makeIf, makeUnary, makeTypedIdentResolved, makeBool,
} from "../util";
import { parseInput, getStmts, makeCtx, makeJsCtx } from "../testUtil";
import { checkProgram, checkProgramJs } from "../../checker/checkPass";
import { recordBodyRead } from "../../checker/bodyReads";
import { lowerNodeDigest, lowerReadsOn, recordLowerRead } from "../../compiler/transam/lowerReads";
import { hostRoutineKey } from "../../module/tiers";
import { HostRoutines, lookupHostIn } from "../../raiser/hostRegistry";

interface InlineState {
	ctx: TransformContext;
	generators: HashMap<Symbol, Node>;
	ownConsumers: HashMap<Symbol, Node>;
	ownForwarders: HashMap<Symbol, Node>;
	leafTakers: HashMap<Symbol, Node>;
	recursive: HashSet<Symbol>;
	expanding: HashSet<Symbol>;
	fromCaller: HashSet<Node>;
	localNames: HashSet<string>;
	stored: HashMap<Symbol, StoredChain>;
}

interface PathReads {
	ended: int32;
	through: int32;
}

interface StoredChain {
	init: Node;
	prelude: Node[];
	loc: SourceLocation;
	used: boolean;
}

interface InlineCall {
	decl: Node;
	args: Node[];
	foreign: boolean;
	pure?: boolean;
	construct?: Node;
}

interface CallTarget {
	sym: Symbol;
	args: Node[];
	isStatic: boolean;
}

interface ConsumerExpansion {
	stmts: Node[];
	result: Symbol | null;
}

interface JumpPlan {
	endLabel: string;
	contLabel: string;
	loopLabel: string;
	contUsed: boolean;
}


const ZIP_KEY = "std/core/array/iteratorBase.zip";

class ModuleOffers {
	generators: HashMap<string, Node> = new HashMap<string, Node>();
	consumers: HashMap<string, Node> = new HashMap<string, Node>();
	forwarders: HashMap<string, Node> = new HashMap<string, Node>();
	waiting: PublishedOffers | null = null;
}

function offerKeys(offers: ModuleOffers, kind: int32): string[] {
	if (offers.waiting != null) return offers.waiting!.keys[kind];
	const keys: string[] = [];
	for (const key of [offers.generators, offers.consumers, offers.forwarders][kind].keys()) keys.push(key);
	return keys;
}

// A loaded unit's offered bodies stay in its rows until a lookup wants one; their keys and digests answer every read before that.
function offerTable(offers: ModuleOffers, modulePath: string, kind: OfferKind): HashMap<string, Node> {
	const waiting = offers.waiting;
	if (waiting != null) {
		offers.waiting = null;
		waiting.decode!();
		const tables = [offers.generators, offers.consumers, offers.forwarders];
		for (let k = 0; k < 3; k += 1) {
			if (waiting.bodies[k].length != waiting.keys[k].length) throw new Error(`internal: the lowered unit of ${modulePath} decodes ${waiting.bodies[k].length} offered bodies of kind ${k} for ${waiting.keys[k].length} keys`);
			for (let i = 0; i < waiting.keys[k].length; i += 1) {
				const key = waiting.keys[k][i];
				const sym = waiting.bodies[k][i].resolvedSym;
				if (sym == null || key.substring(0, key.indexOf(".")) != sym.name) throw new Error(`internal: offered body '${key}' of ${modulePath} names no routine of that key`);
				tables[k].set(key, waiting.bodies[k][i]);
			}
		}
	}
	return kind == OfferKind.Generator ? offers.generators : kind == OfferKind.Consumer ? offers.consumers : offers.forwarders;
}

function offeredDigest(offers: ModuleOffers, modulePath: string, kind: OfferKind, key: string): string {
	const waiting = offers.waiting;
	if (waiting != null) {
		const at = waiting.keys[kind as int32].indexOf(key);
		return at >= 0 ? waiting.digests[kind as int32][at] : "none";
	}
	const body = offerTable(offers, modulePath, kind).get(key);
	return body != null ? lowerNodeDigest(body) : "none";
}

const _offers = new HashMap<string, ModuleOffers>();
const _offerHomes = new HashMap<string, string[]>();
const _offerNames = new HashSet<string>();

export function offerIterBodies(program: Node, ctx: TransformContext): void {
	const modulePath = ownModule(ctx);
	const generators = new HashMap<Symbol, Node>();
	const consumers = new HashMap<Symbol, Node>();
	const forwarders = new HashMap<Symbol, Node>();
	collectInlinable(program, ctx, generators, consumers, forwarders);
	const previous = _offers.get(modulePath);
	if (previous != null) {
		for (let kind = 0; kind < 3; kind += 1) for (const key of offerKeys(previous, kind as int32)) dropHome(key, modulePath);
	}
	const offers = new ModuleOffers();
	offerBodies(generators, offers.generators, modulePath);
	offerBodies(consumers, offers.consumers, modulePath);
	offerBodies(forwarders, offers.forwarders, modulePath);
	_offers.set(modulePath, offers);
}

export class PublishedOffers {
	keys: string[][] = [[], [], []];
	bodies: Node[][] = [[], [], []];
	digests: string[][] = [[], [], []];
	decode: (() => void) | null = null;
}

export function publishedOffers(modulePath: string): PublishedOffers {
	const out = new PublishedOffers();
	const held = _offers.get(modulePath);
	if (held == null) return out;
	offerTable(held, modulePath, OfferKind.Generator);
	const tables = [held.generators, held.consumers, held.forwarders];
	for (let kind = 0; kind < 3; kind += 1) {
		const keys: string[] = [];
		for (const key of tables[kind].keys()) keys.push(key);
		keys.sort();
		for (const key of keys) {
			out.keys[kind].push(key);
			out.bodies[kind].push(tables[kind].get(key)!);
		}
	}
	return out;
}

export function replayOffers(modulePath: string, offered: PublishedOffers): void {
	const previous = _offers.get(modulePath);
	if (previous != null) {
		for (let kind = 0; kind < 3; kind += 1) for (const key of offerKeys(previous, kind as int32)) dropHome(key, modulePath);
	}
	const offers = new ModuleOffers();
	const tables = [offers.generators, offers.consumers, offers.forwarders];
	if (offered.decode != null) offers.waiting = offered;
	for (let kind = 0; kind < 3; kind += 1) {
		for (let i = 0; i < offered.keys[kind].length; i += 1) {
			const key = offered.keys[kind][i];
			if (offered.decode != null) {
				if (key.indexOf(".") <= 0) throw new Error(`internal: offered body '${key}' of ${modulePath} names no routine of that key`);
				_offerNames.add(key.substring(0, key.indexOf(".")));
			} else {
				const body = offered.bodies[kind][i];
				const sym = body.resolvedSym;
				if (sym == null || !key.startsWith(`${sym.name}.`)) throw new Error(`internal: offered body '${key}' of ${modulePath} names no routine of that key`);
				tables[kind].set(key, body);
				_offerNames.add(sym.name);
			}
			const homes = _offerHomes.get(key);
			if (homes == null) _offerHomes.set(key, [modulePath]);
			else if (!homes.includes(modulePath)) homes.push(modulePath);
		}
	}
	_offers.set(modulePath, offers);
}

function ownModule(ctx: TransformContext): string {
	return ctx.checkerCtx != null ? ctx.checkerCtx.modulePath : "";
}

function offerKey(sym: Symbol): string | null {
	if (sym.modulePath == "" || hasFlag(sym, SymbolFlag.Anon) || hasFlag(sym, SymbolFlag.StaticLocal)) return null;
	return symbolKey(sym);
}

function dropHome(key: string, modulePath: string): void {
	const homes = _offerHomes.get(key);
	if (homes == null) return;
	const at = homes.indexOf(modulePath);
	if (at >= 0) homes.splice(at, 1);
}

function offerBodies(decls: HashMap<Symbol, Node>, offered: HashMap<string, Node>, modulePath: string): void {
	for (const sym of decls.keys()) {
		const key = offerKey(sym);
		if (key == null) continue;
		offered.set(key, keptBody(decls.get(sym)!));
		_offerNames.add(sym.name);
		const homes = _offerHomes.get(key);
		if (homes == null) _offerHomes.set(key, [modulePath]);
		else if (!homes.includes(modulePath)) homes.push(modulePath);
	}
}

function keptBody(decl: Node): Node {
	const copy = cloneNodeKeepSem(decl);
	copyLabels(decl, copy);
	return copy;
}

function seesModule(ctx: TransformContext, modulePath: string): boolean {
	return ctx.importClosure == null || modulePath == ownModule(ctx) || ctx.importClosure!.has(modulePath);
}

function offersGenerators(ctx: TransformContext): boolean {
	for (const modulePath of _offers.keys()) {
		if (offerKeys(_offers.get(modulePath)!, OfferKind.Generator as int32).length > 0 && seesModule(ctx, modulePath)) {
			if (lowerReadsOn()) recordLowerRead(modulePath, "iterOffersAny", "generators", "true");
			return true;
		}
	}
	if (lowerReadsOn()) recordLowerRead("", "iterOffersAny", "generators", "false");
	return false;
}

enum OfferKind { Generator, Consumer, Forwarder }

// What a recorded read of the offers returns now, for a module whose import closure is `closure`: the digest the read recorded, so a unit whose reads all still return theirs lowers as it did.
export function offerReadNow(kind: string, key: string, modulePath: string, closure: Readonly<HashSet<string>>): string {
	const sees = (m: string): boolean => m == modulePath || closure.has(m);
	if (kind == "iterOffersAny") {
		for (const m of _offers.keys()) if (offerKeys(_offers.get(m)!, OfferKind.Generator as int32).length > 0 && sees(m)) return "true";
		return "false";
	}
	const colon = key.indexOf(":");
	const offerKind = parseInt(key.substring(0, colon)) as OfferKind;
	const symKey = key.substring(colon + 1);
	if (!_offerNames.has(symKey.substring(0, symKey.indexOf(".")))) return "none";
	const homes = _offerHomes.get(symKey);
	if (homes == null) return "none";
	let home = "";
	for (const m of homes) if (sees(m) && (home == "" || m < home)) home = m;
	if (home == "") return "none";
	return `${home}#${offeredDigest(_offers.get(home)!, home, offerKind, symKey)}`;
}

function offeredBody(sym: Symbol, kind: OfferKind, st: InlineState): Node | null {
	recordBodyRead(sym.modulePath);
	if (!_offerNames.has(sym.name)) {
		if (lowerReadsOn() && hasSymbolKey(sym) && offerKey(sym) != null) recordLowerRead(sym.modulePath, "iterOffer", `${kind as number}:${offerKey(sym)!}`, "none");
		return null;
	}
	const key = offerKey(sym);
	const homes = key != null ? _offerHomes.get(key!) : null;
	if (homes == null) {
		if (key != null && lowerReadsOn()) recordLowerRead(sym.modulePath, "iterOffer", `${kind as number}:${key!}`, "none");
		return null;
	}
	let home = "";
	for (const modulePath of homes) {
		if (seesModule(st.ctx, modulePath) && (home == "" || modulePath < home)) home = modulePath;
	}
	if (home == "") {
		if (lowerReadsOn()) recordLowerRead(sym.modulePath, "iterOffer", `${kind as number}:${key!}`, "none");
		return null;
	}
	recordBodyRead(home);
	if (st.ctx.reloadableModules.indexOf(home) >= 0) return null;
	const body = offerTable(_offers.get(home)!, home, kind).get(key!);
	if (lowerReadsOn()) recordLowerRead(home, "iterOffer", `${kind as number}:${key!}`, `${home}#${body != null ? lowerNodeDigest(body) : "none"}`);
	return body;
}

export function lowerIterInline(program: Node, ctx: TransformContext): Node {
	const generators = new HashMap<Symbol, Node>();
	const consumers = new HashMap<Symbol, Node>();
	const forwarders = new HashMap<Symbol, Node>();
	const inlines = new HashMap<Symbol, Node>();
	collectInlinable(program, ctx, generators, consumers, forwarders, ctx.jsBackend ? null : inlines);
	if (generators.size == 0 && inlines.size == 0 && !offersGenerators(ctx)) return program;
	const localNames = new HashSet<string>();
	if (ctx.jsBackend) collectLocalNames(program, true, localNames);
	const ownConsumers = new HashMap<Symbol, Node>();
	const ownForwarders = new HashMap<Symbol, Node>();
	for (const sym of consumers.keys()) ownConsumers.set(sym, keptBody(consumers.get(sym)!));
	for (const sym of forwarders.keys()) ownForwarders.set(sym, keptBody(forwarders.get(sym)!));
	const leafTakers = new HashMap<Symbol, Node>();
	for (const sym of inlines.keys()) leafTakers.set(sym, keptBody(inlines.get(sym)!));
	const st: InlineState = {
		ctx, generators, ownConsumers, ownForwarders, leafTakers, recursive: recursiveGenerators(generators), expanding: new HashSet<Symbol>(), fromCaller: new HashSet<Node>(),
		localNames, stored: new HashMap<Symbol, StoredChain>(),
	};
	collectStored(program, st);
	return walkNode(program, (node: Node): Node => inlineStmt(node, st));
}

function collectStored(node: Node, st: InlineState): void {
	if (node.kind == NodeKind.Program) collectStoredIn((node.data as ProgramData).programStmts, st);
	else if (node.kind == NodeKind.BlockStmt) collectStoredIn((node.data as BlockStmtData).statements, st);
	forEachChild(node, (child: Node): void => { collectStored(child, st); });
}

function collectStoredIn(stmts: Node[], st: InlineState): void {
	for (let i = 0; i < stmts.length; i += 1) {
		const s = stmts[i];
		if (singleUseChain(stmts, i, st)) {
			const init = (s.data as VariableDeclData).initializer;
			st.stored.set(s.resolvedSym!, { init, prelude: [], loc: s.location, used: false });
		}
	}
}

function singleUseChain(stmts: Node[], at: int32, st: InlineState): boolean {
	const s = stmts[at];
	const sym = s.resolvedSym;
	if (s.kind != NodeKind.VariableDecl || sym == null || hasFlag(sym, SymbolFlag.Exported)) return false;
	const d = s.data as VariableDeclData;
	const init = d.initializer;
	if (d.declKind != DeclKind.Const || init == null || !sameType(sym.symbolType, init.nodeType)) return false;
	if (matchIterable(init, st) == null) return false;
	let reads: int32 = 0;
	let once = false;
	for (let i = 0; i < stmts.length; i += 1) {
		const n = readCount(stmts[i], sym);
		reads += n;
		if (i > at && n == 1) once = readOutsideLoops(stmts[i], sym);
	}
	return reads == 1 && once;
}

function storedRead(arg: Node, st: InlineState): StoredChain | null {
	const sym = arg.kind == NodeKind.Identifier ? arg.resolvedSym : null;
	return sym != null ? st.stored.get(sym) : null;
}

function collectInlinable(
	node: Node,
	ctx: TransformContext,
	generators: HashMap<Symbol, Node>,
	consumers: HashMap<Symbol, Node>,
	forwarders: HashMap<Symbol, Node>,
	inlines: HashMap<Symbol, Node> | null = null,
): void {
	if (node.kind == NodeKind.FunctionDecl) classifyRoutine(node, generators, consumers, forwarders, inlines);
	if (node.kind == NodeKind.ClassDecl) {
		const generics = declGenericParams(node);
		for (const member of (node.data as ClassDeclData).classBody) {
			if (member.kind == NodeKind.MethodDecl && !(member.data as MethodDeclData).methodIsStatic) {
				classifyRoutine(methodToFunctionDecl(member, generics), generators, consumers, forwarders, inlines);
			}
		}
		const ctor = constructorRoutine(node, ctx);
		if (ctor != null) classifyRoutine(ctor, generators, consumers, forwarders, inlines);
	}
	forEachChild(node, (child: Node): void => { collectInlinable(child, ctx, generators, consumers, forwarders, inlines); });
}

// A class's one written constructor as a routine with its receiver first, after the field initializers
// it runs, when it takes an iterator and the expansion can allocate the instance and run its body in
// place. A class that extends another, a generic class, an overloaded or decorated constructor, and a
// constructor that lets `this` out of a field access stay a call, so the half-built instance is only
// ever read through its own fields.
function constructorRoutine(classNode: Node, ctx: TransformContext): Node | null {
	const cd = classNode.data as ClassDeclData;
	if (ctx.jsBackend || cd.classExtends != "" || declGenericParams(classNode) != "") return null;
	let ctor: Node | null = null;
	for (const member of cd.classBody) {
		const inner = member.kind == NodeKind.DecoratedDecl ? (member.data as DecoratedDeclData).decoratedNode : member;
		if (inner == null || inner.kind != NodeKind.ConstructorDecl) continue;
		if (ctor != null || inner != member) return null;
		ctor = inner;
	}
	if (ctor == null || ctor.resolvedSym == null || ctor.paramSyms == null) return null;
	const cdata = ctor.data as ConstructorDeclData;
	if (cdata.ctorBody == null || cdata.ctorBody.kind != NodeKind.BlockStmt || ctor.paramSyms.length != cdata.ctorParams.length + 1) return null;
	const names: string[] = ["this"];
	const types: string[] = [""];
	for (const name of cdata.ctorParams) {
		names.push(name);
		types.push("");
	}
	const data = {
		fnName: ctor.resolvedSym.name, params: names, fnParamTypes: types, fnBody: cdata.ctorBody, fnFlags: "", fnReturnType: "void",
		fnDefaults: [], nativeName: "", nameLocation: ctor.location,
	} as FunctionDeclData;
	const view = createNode(NodeKind.FunctionDecl, data, syntheticToken(ctor.location));
	view.paramSyms = ctor.paramSyms;
	view.resolvedSym = ctor.resolvedSym;
	if (!takesIterator(view)) return null;
	const inits = ctorInitStatements(classNode, ctor, true);
	const lowered = makeBlock(inits, ctor.location);
	lowerMovedFieldInitTruthiness(lowered, ctx, initializerValues(inits));
	const statements = (lowered.data as BlockStmtData).statements.concat((cdata.ctorBody.data as BlockStmtData).statements);
	data.fnBody = makeBlock(statements, ctor.location);
	return leaksThis(data.fnBody, ctor.paramSyms[0]) ? null : view;
}

function initializerValues(inits: Node[]): Node[] {
	const values: Node[] = [];
	for (const s of inits) { values.push(((s.data as ExprStmtData).expr.data as BinaryExprData).right); }
	return values;
}

function leaksThis(node: Node, self: Symbol): boolean {
	if (node.kind == NodeKind.MemberExpr) {
		const object = derefed((node.data as MemberExprData).object);
		if (object.kind == NodeKind.Identifier && object.resolvedSym == self) return false;
	}
	if (node.kind == NodeKind.Identifier && node.resolvedSym == self) return true;
	let leaks = false;
	forEachChild(node, (child: Node): void => {
		if (!leaks && leaksThis(child, self)) leaks = true;
	});
	return leaks;
}

function classifyRoutine(
	node: Node,
	generators: HashMap<Symbol, Node>,
	consumers: HashMap<Symbol, Node>,
	forwarders: HashMap<Symbol, Node>,
	inlines: HashMap<Symbol, Node> | null,
): void {
	if (node.resolvedSym == null) return;
	const sym = node.resolvedSym;
	const fd = node.data as FunctionDeclData;
	const generator = fd.fnFlags.indexOf("generator") >= 0;
	const plain = fd.fnFlags.indexOf("async") < 0 && fd.fnFlags.indexOf("gen:") < 0;
	if (plain && generator) generators.set(sym, node);
	const fn = plain && !generator && fd.fnBody != null;
	if (fn && returnsIterator(node)) forwarders.set(sym, node);
	else if (fn && takesIterator(node)) consumers.set(sym, node);
	else if (fn && inlines != null && (hasFlag(sym, SymbolFlag.Inline) || (sym.instantiatedFrom != null && hasFlag(sym.instantiatedFrom, SymbolFlag.Inline)))) inlines.set(sym, node);
}

function isIteratorType(t: Type | null): boolean {
	return t != null && isIterator(peelTransparentInstance(t));
}

function takesIterator(decl: Node): boolean {
	if (decl.paramSyms == null) return false;
	for (const p of decl.paramSyms) {
		if (isIteratorType(p.symbolType)) return true;
	}
	return false;
}

function returnsIterator(decl: Node): boolean {
	const t = decl.resolvedSym!.symbolType;
	return t != null && isIteratorType(t.typeReturn);
}

function collectLocalNames(node: Node, moduleLevel: boolean, out: HashSet<string>): void {
	if (!moduleLevel || node.kind != NodeKind.VariableDecl) {
		match (node.kind) {
			NodeKind.VariableDecl => { out.add((node.data as VariableDeclData).declName); },
			NodeKind.TryCatchStmt => { out.add((node.data as TryCatchStmtData).catchName); },
			NodeKind.ForOfStmt => { out.add((node.data as ForOfStmtData).forOfBinding); },
			NodeKind.ForInStmt => { out.add((node.data as ForInStmtData).forInBinding); },
			NodeKind.FunctionDecl => { for (const p of (node.data as FunctionDeclData).params) { out.add(p); } },
			NodeKind.ArrowFunction => { for (const p of (node.data as ArrowFunctionData).arrowParams) { out.add(p); } },
			NodeKind.FunctionExpr => { for (const p of (node.data as FunctionExprData).funcExprParams) { out.add(p); } },
			_ => {},
		};
	}
	const isRoot = node.kind == NodeKind.Program;
	forEachChild(node, (child: Node): void => { collectLocalNames(child, isRoot, out); });
}

function collectBound(node: Node, out: HashSet<Symbol>): void {
	if (declaresSymbol(node) && node.resolvedSym != null) out.add(node.resolvedSym);
	if (node.paramSyms != null) {
		for (const p of node.paramSyms) { out.add(p); }
	}
	forEachChild(node, (child: Node): void => { collectBound(child, out); });
}

function holdsFreeName(node: Node, bound: HashSet<Symbol>, names: HashSet<string>): boolean {
	if (node.kind == NodeKind.Identifier) {
		const sym = node.resolvedSym;
		if ((sym == null || !bound.has(sym)) && names.has((node.data as IdentifierData).name)) return true;
	}
	let found = false;
	forEachChild(node, (child: Node): void => {
		if (!found && holdsFreeName(child, bound, names)) found = true;
	});
	return found;
}

function capturesLocalName(decl: Node, names: HashSet<string>): boolean {
	const bound = new HashSet<Symbol>();
	for (const p of decl.paramSyms!) { bound.add(p); }
	const body = (decl.data as FunctionDeclData).fnBody;
	collectBound(body, bound);
	return holdsFreeName(body, bound, names);
}

function recursiveGenerators(generators: HashMap<Symbol, Node>): HashSet<Symbol> {
	const recursive = new HashSet<Symbol>();
	for (const sym of generators.keys()) {
		const seen = new HashSet<Symbol>();
		const pending: Symbol[] = [sym];
		while (pending.length > 0) {
			const at = pending.pop()!;
			const decl = generators.get(at);
			if (decl == null) continue;
			const called: Symbol[] = [];
			collectCalled((decl.data as FunctionDeclData).fnBody, generators, called);
			for (const callee of called) {
				if (callee == sym) recursive.add(sym);
				if (!seen.has(callee)) {
					seen.add(callee);
					pending.push(callee);
				}
			}
		}
	}
	return recursive;
}

function collectCalled(node: Node, generators: HashMap<Symbol, Node>, out: Symbol[]): void {
	const sym = node.resolvedSym;
	const names = node.kind == NodeKind.Identifier || node.kind == NodeKind.CallExpr;
	if (names && sym != null && generators.has(sym)) out.push(sym);
	forEachChild(node, (child: Node): void => { collectCalled(child, generators, out); });
}

function inlineStmt(node: Node, st: InlineState): Node {
	match (node.kind) {
		NodeKind.ForOfStmt => {
			const d = node.data as ForOfStmtData;
			const zipped = zipFor(node, d, st);
			if (zipped != null) return zipped;
			const call = matchCall(d, st);
			if (call != null && storedRead(d.forOfIterable, st) != null) {
				d.forOfIterable = boundSource(d.forOfIterable, call, [], st, node.location);
				return inlineStmt(node, st);
			}
			if (call != null && isGenerator(call.decl)) return expand(node, d, unrolledRest(call, st) ?? call, st);
			if (call != null) return forwardFor(node, d, call, st);
		},
		NodeKind.ExprStmt => {
			const e = (node.data as ExprStmtData).expr;
			const stored = assignsLocal(e);
			const call = underProjections(stored ? (e.data as BinaryExprData).right : e);
			const consumer = matchConsumer(call, st);
			if (consumer != null && stored && (e.data as BinaryExprData).operator != "=") {
				const pre: Node[] = [];
				lowerAssign(consumerSpiller(call, consumer, st), e, pre);
				pre.push(node);
				return makeBlock(pre, node.location);
			}
			if (consumer != null) {
				const r = expandConsumer(consumer, call.nodeType, st, node.location);
				if (stored && r.result != null) {
					const b = e.data as BinaryExprData;
					b.right = replaceUnderProjections(b.right, makeIdentResolved(r.result, node.location));
					r.stmts.push(node);
				} else if (call != e && r.result != null) {
					(node.data as ExprStmtData).expr = replaceUnderProjections(e, makeIdentResolved(r.result, node.location));
					r.stmts.push(node);
				}
				return makeBlock(r.stmts, node.location);
			}
			const pre = hoistFromStatement(e, st);
			if (pre != null) {
				pre.push(node);
				return makeBlock(pre, node.location);
			}
		},
		NodeKind.ReturnStmt => {
			const arg = (node.data as ReturnStmtData).argument;
			const call = arg != null ? underProjections(arg) : null;
			const consumer = call != null ? matchConsumer(call, st) : null;
			if (consumer != null) {
				const r = expandConsumer(consumer, call!.nodeType, st, node.location);
				if (r.result != null) (node.data as ReturnStmtData).argument = replaceUnderProjections(arg!, makeIdentResolved(r.result, node.location));
				r.stmts.push(node);
				return makeBlock(r.stmts, node.location);
			}
			if (arg != null && holdsConsumer(arg, st) && orderSafe(arg, st)) {
				const pre: Node[] = [];
				(node.data as ReturnStmtData).argument = hoistConsumers(arg, pre, st);
				pre.push(node);
				return makeBlock(pre, node.location);
			}
		},
		NodeKind.Program => {
			const d = node.data as ProgramData;
			node.data = { programStmts: spliceConsumerDecls(d.programStmts, st) };
		},
		NodeKind.BlockStmt => {
			const d = node.data as BlockStmtData;
			node.data = { statements: spliceConsumerDecls(d.statements, st) };
		},
		_ => {},
	};
	return node;
}

// A cast, or a read of a field of the consumer's result, runs after the consumer and nothing else
// runs before it, so the consumer expands where it stands and the wrapper reads its result.
function underProjections(e: Node): Node {
	if (e.kind == NodeKind.TypeAssertion) return underProjections((e.data as TypeAssertionData).asExpr);
	if (e.kind == NodeKind.HiddenDeref) return underProjections((e.data as HiddenDerefData).expr);
	if (e.kind == NodeKind.MemberExpr && !(e.data as MemberExprData).isOptional) return underProjections((e.data as MemberExprData).object);
	return e;
}

function replaceUnderProjections(e: Node, result: Node): Node {
	if (e.kind == NodeKind.TypeAssertion) {
		const d = e.data as TypeAssertionData;
		d.asExpr = replaceUnderProjections(d.asExpr, result);
	} else if (e.kind == NodeKind.HiddenDeref) {
		const d = e.data as HiddenDerefData;
		d.expr = replaceUnderProjections(d.expr, result);
	} else if (e.kind == NodeKind.MemberExpr && !(e.data as MemberExprData).isOptional) {
		const d = e.data as MemberExprData;
		d.object = replaceUnderProjections(d.object, result);
	} else {
		return result;
	}
	return e;
}

// A consumer inside an operand list runs where it stands in the evaluation order: each operand written
// before it is bound to a temp first (operandOrder), so a call or a read it could change is settled
// first. A statement whose earlier operand has an effect no temp can hold keeps its closure path.
function consumerOperand(e: Node, st: InlineState): InlineCall | null {
	const call = underProjections(e);
	if (call.kind == NodeKind.NewExpr) return matchConstructor(call, st);
	if (call.kind != NodeKind.CallExpr || call.nodeType == null || call.nodeType.kind == TypeKind.Void) return null;
	const target = callTarget(transformInstantiation(st.ctx), call);
	if (target == null || (!st.ownConsumers.has(target.sym) && !st.leafTakers.has(target.sym) && !_offerNames.has(target.sym.name))) return null;
	return matchConsumer(call, st);
}

function operandsOf(e: Node): Node[] | null {
	if (e.kind == NodeKind.CallExpr) {
		const d = e.data as CallExprData;
		if (d.callee.kind == NodeKind.MemberExpr && (d.callee.data as MemberExprData).isOptional) return null;
		const ops: Node[] = [d.callee.kind == NodeKind.MemberExpr ? (d.callee.data as MemberExprData).object : d.callee];
		for (const a of d.arguments) { ops.push(a); }
		return ops;
	}
	if (e.kind == NodeKind.BinaryExpr) {
		const d = e.data as BinaryExprData;
		if (isAssignOp(d.operator) || d.operator == "&&" || d.operator == "||" || d.operator == "??") return null;
		return [d.left, d.right];
	}
	if (e.kind == NodeKind.ArrayAccess) return [(e.data as ArrayAccessData).array, (e.data as ArrayAccessData).index];
	if (e.kind == NodeKind.ArrayLiteral) return (e.data as ArrayLiteralData).elements;
	if (e.kind == NodeKind.NewExpr) return (e.data as NewExprData).newArguments;
	return null;
}

function wrapped(e: Node): Node | null {
	if (e.kind == NodeKind.TypeAssertion) return (e.data as TypeAssertionData).asExpr;
	if (e.kind == NodeKind.HiddenStdConv || e.kind == NodeKind.HiddenSubConv) return (e.data as HiddenStdConvData).convExpr;
	if (e.kind == NodeKind.HiddenDeref) return (e.data as HiddenDerefData).expr;
	if (e.kind == NodeKind.UnaryExpr) return (e.data as UnaryExprData).operand;
	if (e.kind == NodeKind.MemberExpr && !(e.data as MemberExprData).isOptional) return (e.data as MemberExprData).object;
	return null;
}

function holdsConsumer(e: Node, st: InlineState): boolean {
	if (consumerOperand(e, st) != null) return true;
	const ops = operandsOf(e);
	if (ops != null) {
		for (const op of ops) {
			if (op != null && holdsConsumer(op, st)) return true;
		}
		return false;
	}
	const inner = wrapped(e);
	return inner != null && holdsConsumer(inner, st);
}

function bindsItsEffects(e: Node): boolean {
	if (e.kind == NodeKind.HiddenDeref) return bindsItsEffects((e.data as HiddenDerefData).expr);
	if (e.kind == NodeKind.CallExpr || e.kind == NodeKind.NewExpr || e.kind == NodeKind.UnaryExpr || e.kind == NodeKind.UpdateExpr) return true;
	return e.kind == NodeKind.BinaryExpr && !isAssignOp((e.data as BinaryExprData).operator);
}

function orderSafe(e: Node, st: InlineState): boolean {
	if (consumerOperand(e, st) != null) return true;
	const ops = operandsOf(e);
	if (ops == null) {
		const inner = wrapped(e);
		return inner == null || orderSafe(inner, st);
	}
	let last = -1;
	for (let i = 0; i < ops.length; i += 1) {
		if (ops[i] != null && holdsConsumer(ops[i], st)) last = i;
	}
	for (let i = 0; i <= last; i += 1) {
		const op = ops[i];
		if (op == null) continue;
		if (i < last && hasEffect(op) && !bindsItsEffects(op) && !holdsConsumer(op, st)) return false;
		if (!orderSafe(op, st)) return false;
	}
	return true;
}

function hoistConsumers(e: Node, pre: Node[], st: InlineState): Node {
	const consumer = consumerOperand(e, st);
	if (consumer != null) {
		const call = underProjections(e);
		const r = expandConsumer(consumer, call.nodeType, st, e.location);
		const res = r.result;
		if (res == null) throw new Error("internal: a consumer in an operand has no result");
		for (const s of r.stmts) { pre.push(s); }
		return replaceUnderProjections(e, makeIdentResolved(res, e.location));
	}
	const sp: Spiller = { ctx: st.ctx, has: (n: Node): boolean => holdsConsumer(n, st), lower: (n: Node, out: Node[]): Node => hoistConsumers(n, out, st) };
	if (operandsOf(e) != null) {
		lowerOperandList(sp, e, pre);
		return e;
	}
	if (e.kind == NodeKind.TypeAssertion) {
		const d = e.data as TypeAssertionData;
		d.asExpr = hoistConsumers(d.asExpr, pre, st);
	} else if (e.kind == NodeKind.HiddenStdConv || e.kind == NodeKind.HiddenSubConv) {
		const d = e.data as HiddenStdConvData;
		d.convExpr = hoistConsumers(d.convExpr, pre, st);
	} else if (e.kind == NodeKind.HiddenDeref) {
		const d = e.data as HiddenDerefData;
		d.expr = hoistConsumers(d.expr, pre, st);
	} else if (e.kind == NodeKind.UnaryExpr) {
		const d = e.data as UnaryExprData;
		d.operand = hoistConsumers(d.operand, pre, st);
	} else if (e.kind == NodeKind.MemberExpr && !(e.data as MemberExprData).isOptional) {
		const d = e.data as MemberExprData;
		d.object = hoistConsumers(d.object, pre, st);
	}
	return e;
}

function hoistFromStatement(e: Node, st: InlineState): Node[] | null {
	const pre: Node[] = [];
	if (e.kind == NodeKind.BinaryExpr && isAssignOp((e.data as BinaryExprData).operator)) {
		const b = e.data as BinaryExprData;
		if (b.operator == "&&=" || b.operator == "||=" || b.operator == "??=") return null;
		if (!holdsConsumer(b.right, st) || !orderSafe(b.right, st)) return null;
		const sp: Spiller = { ctx: st.ctx, has: (n: Node): boolean => holdsConsumer(n, st), lower: (n: Node, out: Node[]): Node => hoistConsumers(n, out, st) };
		lowerAssign(sp, e, pre);
		return pre;
	}
	if (!holdsConsumer(e, st) || !orderSafe(e, st)) return null;
	hoistConsumers(e, pre, st);
	return pre;
}

function assignsLocal(e: Node): boolean {
	if (e.kind != NodeKind.BinaryExpr) return false;
	const b = e.data as BinaryExprData;
	const conditional = b.operator == "&&=" || b.operator == "||=" || b.operator == "??=";
	return isAssignOp(b.operator) && !conditional && b.left.kind == NodeKind.Identifier;
}

function consumerSpiller(call: Node, consumer: InlineCall, st: InlineState): Spiller {
	return {
		ctx: st.ctx,
		has: (n: Node): boolean => underProjections(n) == call,
		lower: (n: Node, pre: Node[]): Node => {
			if (underProjections(n) != call) return n;
			const r = expandConsumer(consumer, call.nodeType, st, n.location);
			const res = r.result;
			if (res == null) throw new Error("internal: a compound assignment from a consumer with no result");
			for (const s of r.stmts) { pre.push(s); }
			return replaceUnderProjections(n, makeIdentResolved(res, n.location));
		},
	};
}

function spliceConsumerDecls(stmts: Node[], st: InlineState): Node[] {
	const out: Node[] = [];
	for (const stmt of stmts) {
		const init = stmt.kind == NodeKind.VariableDecl ? (stmt.data as VariableDeclData).initializer : null;
		const call = init != null ? underProjections(init) : null;
		const consumer = call != null ? matchConsumer(call, st) : null;
		if (consumer == null) {
			if (init != null && holdsConsumer(init, st) && orderSafe(init, st)) {
				const pre: Node[] = [];
				(stmt.data as VariableDeclData).initializer = hoistConsumers(init, pre, st);
				for (const s of pre) { out.push(s); }
			}
			out.push(stmt);
			continue;
		}
		const r = expandConsumer(consumer, call!.nodeType, st, stmt.location);
		if (r.result != null) (stmt.data as VariableDeclData).initializer = replaceUnderProjections(init!, makeIdentResolved(r.result, stmt.location));
		for (const s of r.stmts) { out.push(s); }
		out.push(stmt);
	}
	return withStoredPreludes(out, st);
}

function withStoredPreludes(stmts: Node[], st: InlineState): Node[] {
	const out: Node[] = [];
	for (const stmt of stmts) {
		const stored = stmt.kind == NodeKind.VariableDecl && stmt.resolvedSym != null ? st.stored.get(stmt.resolvedSym) : null;
		if (stored == null || !stored.used) {
			out.push(stmt);
			continue;
		}
		for (const s of stored.prelude) { out.push(s); }
	}
	return out;
}


function matchCall(d: ForOfStmtData, st: InlineState): InlineCall | null {
	if (patternHasDefaults(d.forOfPattern)) return null;
	return matchIterable(d.forOfIterable, st);
}

function matchIterable(iterable: Node, st: InlineState): InlineCall | null {
	const stored = storedRead(iterable, st);
	if (stored != null) return matchIterable(stored.init, st);
	if (iterable.kind != NodeKind.CallExpr) return null;
	const iterType = iterable.nodeType != null ? peelTransparentInstance(iterable.nodeType) : null;
	if (iterType == null || !isSteppedIterator(iterType)) return null;
	const target = callTarget(transformInstantiation(st.ctx), iterable);
	if (target == null) return null;
	const sym = target.sym;
	let decl: Node | null = null;
	if (st.generators.has(sym)) decl = st.generators.get(sym)!;
	else if (st.ownForwarders.has(sym)) decl = st.ownForwarders.get(sym)!;
	else decl = foreignBody(sym, OfferKind.Generator, st) ?? foreignBody(sym, OfferKind.Forwarder, st);
	if (decl == null || st.recursive.has(sym) || !inlinable(decl, target, st.fromCaller.has(iterable), st)) return null;
	if (!isGenerator(decl) && !forwards(decl)) return null;
	return { decl, args: target.args, foreign: !st.generators.has(sym) && !st.ownForwarders.has(sym) };
}

function isGenerator(decl: Node): boolean {
	return (decl.data as FunctionDeclData).fnFlags.indexOf("generator") >= 0;
}

function forwards(decl: Node): boolean {
	const stmts = extractBodyStmts((decl.data as FunctionDeclData).fnBody);
	if (stmts.length == 0) return false;
	const last = stmts[stmts.length - 1];
	if (last.kind != NodeKind.ReturnStmt) return false;
	const arg = (last.data as ReturnStmtData).argument;
	if (arg == null || arg.kind != NodeKind.CallExpr) return false;
	for (let i = 0; i < stmts.length - 1; i += 1) {
		if (holdsReturn(stmts[i])) return false;
	}
	return true;
}

function holdsReturn(node: Node): boolean {
	if (node.kind == NodeKind.ReturnStmt) return true;
	if (isRoutineOrTestNode(node)) return false;
	let found = false;
	forEachChild(node, (child: Node): void => {
		if (!found && holdsReturn(child)) found = true;
	});
	return found;
}

function matchConsumer(call: Node, st: InlineState): InlineCall | null {
	if (call.kind == NodeKind.NewExpr) return matchConstructor(call, st);
	if (call.kind != NodeKind.CallExpr) return null;
	const target = callTarget(transformInstantiation(st.ctx), call);
	if (target == null) return null;
	const sym = target.sym;
	const taker = st.leafTakers.get(sym);
	if (taker != null && !target.isStatic && passesLeafArrow(target.args) && readsArraysAsIs(taker, target.args) && inlinable(taker, target, false, st)) {
		return { decl: taker, args: target.args, foreign: (sym.instantiatedFrom ?? sym).modulePath != ownModule(st.ctx), pure: true };
	}
	const decl = st.ownConsumers.has(sym) ? st.ownConsumers.get(sym)! : foreignBody(sym, OfferKind.Consumer, st);
	if (decl == null || !inlinable(decl, target, false, st)) return null;
	const body = (decl.data as FunctionDeclData).fnBody;
	const params = decl.paramSyms!;
	for (let i = 0; i < params.length; i += 1) {
		if (!writesTo(body, params[i]) && chainSource(body, params[i], target.args[i], st) != null) {
			return { decl, args: target.args, foreign: !st.ownConsumers.has(sym) };
		}
	}
	return null;
}

// A `new` whose constructor consumes an iterator: the instance is allocated bare and the constructor's
// body, with its receiver bound to that instance, runs where the `new` stood.
function matchConstructor(node: Node, st: InlineState): InlineCall | null {
	const sym = node.resolvedSym;
	if (st.ctx.jsBackend || sym == null || node.nodeType == null) return null;
	const own = st.ownConsumers.has(sym);
	if (!own && !_offerNames.has(sym.name)) return null;
	const decl = own ? st.ownConsumers.get(sym)! : foreignBody(sym, OfferKind.Consumer, st);
	if (decl == null) return null;
	const args: Node[] = [node];
	for (const a of (node.data as NewExprData).newArguments) { args.push(a); }
	if (!inlinable(decl, { sym, args, isStatic: false }, false, st)) return null;
	const body = (decl.data as FunctionDeclData).fnBody;
	const params = decl.paramSyms!;
	for (let i = 1; i < params.length; i += 1) {
		if (!writesTo(body, params[i]) && chainSource(body, params[i], args[i], st) != null) {
			return { decl, args, foreign: !own, construct: node };
		}
	}
	return null;
}

function expandConstruction(call: InlineCall, st: InlineState, loc: SourceLocation): ConsumerExpansion {
	const node = call.construct!;
	const instance = freshOwnedSym(st.ctx, "new", withoutUnowned(node.nodeType!));
	const args = call.args.slice();
	args[0] = makeIdentResolved(instance, loc);
	const created = node.data as NewExprData;
	created.newArguments = [];
	created.allocOnly = true;
	const decl = makeVarDecl(instance.name, node, DeclKind.Const, loc);
	decl.resolvedSym = instance;
	decl.nodeType = instance.symbolType;
	const out: Node[] = [];
	const endLabel = freshLabel(st.ctx, "cinl");
	const placed: InlineCall = { decl: call.decl, args, foreign: call.foreign };
	const body = returnsAsBreaks(inlinedBody(placed, out, st, loc), null, endLabel);
	out.push(makeSwitchWrapper(extractBodyStmts(expandedBody(placed, body, st)), endLabel, loc));
	return { stmts: [decl, makeBlock(out, loc)], result: instance };
}

function readsArraysAsIs(decl: Node, args: Node[]): boolean {
	const params = decl.paramSyms!;
	const body = (decl.data as FunctionDeclData).fnBody;
	for (let i = 0; i < params.length; i += 1) {
		const t = params[i].symbolType;
		if (t == null || t.kind != TypeKind.Array) continue;
		const k = args[i].nodeType != null ? args[i].nodeType!.kind : TypeKind.Array;
		if (writesTo(body, params[i]) || (k != TypeKind.Array && k != TypeKind.Ref)) return false;
		if (k == TypeKind.Array && !isPlace(args[i]) && args[i].kind != NodeKind.CallExpr) return false;
	}
	return true;
}

function passesLeafArrow(args: Node[]): boolean {
	for (const a of args) {
		const arrow = unconverted(a);
		if (arrow.kind == NodeKind.ArrowFunction && lambdaLeafValue(arrow) != null) return true;
	}
	return false;
}

function callTarget(st: InstantiationState, call: Node): CallTarget | null {
	const c = call.data as CallExprData;
	let sym: Symbol | null = null;
	const args: Node[] = [];
	const isStatic = call.flags.has(NodeFlag.ExtStatic);
	if (call.flags.has(NodeFlag.ExtCall)) {
		if (c.callee.kind != NodeKind.MemberExpr || c.callee.flags.has(NodeFlag.NoDispatch)) return null;
		sym = call.resolvedSym;
		if (passesReceiver(call)) args.push((c.callee.data as MemberExprData).object);
	} else {
		if (c.callee.kind != NodeKind.Identifier) return null;
		sym = c.callee.resolvedSym;
		if (sym != null && (sym.symbolKind == SymbolKind.Variable || sym.symbolKind == SymbolKind.Parameter)) return null;
	}
	if (sym == null) return null;
	for (const a of c.arguments) { args.push(a); }
	return { sym: placedInstanceOf(placedInstances(st), overloadRoutine(sym, c.resolvedOverloadIdx)), args, isStatic };
}

function passesReceiver(call: Node): boolean {
	return call.flags.has(NodeFlag.ExtCall) && !call.flags.has(NodeFlag.ExtStatic);
}

function inlinable(decl: Node, target: CallTarget, fromCaller: boolean, st: InlineState): boolean {
	if (!fromCaller && st.expanding.has(target.sym)) return false;
	if (isOverridden(target.sym, st.ctx)) return false;
	const fd = decl.data as FunctionDeclData;
	if (decl.paramSyms == null) throw new Error(`internal: '${fd.fnName}' reached inlining without its parameter symbols`);
	if (target.isStatic && !isStaticExtensionFlag(fd.fnFlags)) {
		throw new Error(`internal: a static call reached '${fd.fnName}', which is not a static extension`);
	}
	const n = target.args.length;
	if (decl.paramSyms.length != n || fd.params.length != n) return false;
	if (bodyRefusal(st.ctx.checkerCtx.dispatchRegistry, fd.fnBody, false, false) != "") return false;
	return st.localNames.size == 0 || !capturesLocalName(decl, st.localNames);
}

function isOverridden(sym: Symbol, ctx: TransformContext): boolean {
	if (sym.declNode == null || sym.declNode.kind != NodeKind.MethodDecl || ctx.checkerCtx == null) return false;
	if (!ctx.jsBackend && ctx.checkerCtx.gcMode == GcMode.Manual) return false;
	const entry = dispatchEntryFor(ctx.checkerCtx.dispatchRegistry, sym);
	return entry != null && !entry.overloaded && dispatchOverridesFor(ctx.checkerCtx.dispatchRegistry, entry.classSym, entry.methodName).length > 0;
}

function foreignBody(sym: Symbol, kind: OfferKind, st: InlineState): Node | null {
	if (st.ctx.reloadableModules.indexOf(sym.modulePath) >= 0) {
		recordBodyRead(sym.modulePath);
		return null;
	}
	const decl = offeredBody(sym, kind, st);
	if (decl == null || writesModuleState(decl)) return null;
	return decl;
}

function writesModuleState(decl: Node): boolean {
	const body = (decl.data as FunctionDeclData).fnBody;
	const globals = new HashSet<Symbol>();
	collectGlobals(body, globals);
	for (const g of globals) {
		if (writesTo(body, g)) return true;
	}
	return false;
}

function collectGlobals(node: Node, out: HashSet<Symbol>): void {
	const sym = node.kind == NodeKind.Identifier ? node.resolvedSym : null;
	if (sym != null && hasFlag(sym, SymbolFlag.Global)) out.add(sym);
	forEachChild(node, (child: Node): void => { collectGlobals(child, out); });
}

function patternHasDefaults(pattern: Node | null): boolean {
	if (pattern == null || pattern.kind != NodeKind.ArrayPattern) return false;
	for (const def of (pattern.data as ArrayPatternData).patternDefaults) {
		if (def != null) return true;
	}
	return false;
}

function bodyRefusal(registry: DispatchRegistry, node: Node, noYield: boolean, inFn: boolean): string {
	match (node.kind) {
		NodeKind.YieldExpr => {
			if (inFn) return "";
			return "yield as a value";
		},
		NodeKind.ExprStmt => {
			const e = (node.data as ExprStmtData).expr;
			if (e.kind == NodeKind.YieldExpr && !inFn) {
				const y = e.data as YieldExprData;
				if (y.isDelegate) return "yield*";
				if (y.yieldArg == null) return "bare yield";
				if (noYield) return "yield in a finally or a try/catch";
				return bodyRefusal(registry, y.yieldArg, noYield, inFn);
			}
		},
		NodeKind.Identifier => {
			if ((node.data as IdentifierData).name == "arguments" && node.resolvedSym == null) return "arguments";
			if (isSuperReceiver(node)) return "super";
			return "";
		},
		NodeKind.FunctionDecl | NodeKind.ClassDecl | NodeKind.ActorDecl | NodeKind.StructDecl
			| NodeKind.EnumDecl | NodeKind.InterfaceDecl | NodeKind.TypeAliasDecl | NodeKind.MethodDecl => {
			return "nested declaration";
		},
		NodeKind.DeferStmt | NodeKind.DestructuringDecl | NodeKind.AwaitExpr => {
			return "statement not lowered yet";
		},
		NodeKind.TryCatchStmt => {
			const t = node.data as TryCatchStmtData;
			if (!inFn && t.finallyBody != null && holdsYield(node) && !bodyIsErrorBlind(registry, t.finallyBody)) {
				return "finally that may raise around a yield";
			}
			const inTry = bodyRefusal(registry, t.tryBody, noYield || t.hasCatchClause, inFn);
			if (inTry != "") return inTry;
			if (t.hasCatchClause) {
				const inCatch = bodyRefusal(registry, t.catchBody, noYield, inFn);
				if (inCatch != "") return inCatch;
			}
			if (t.finallyBody == null) return "";
			return bodyRefusal(registry, t.finallyBody, true, inFn);
		},
		_ => {},
	};
	const nested = node.kind == NodeKind.ArrowFunction || node.kind == NodeKind.FunctionExpr;
	let found = "";
	forEachChild(node, (child: Node): void => {
		if (found == "") found = bodyRefusal(registry, child, noYield, inFn || nested);
	});
	return found;
}


function expand(node: Node, d: ForOfStmtData, call: InlineCall, st: InlineState): Node {
	const loc = node.location;
	const bindingSym = node.resolvedSym;
	node.resolvedSym = null;
	const out: Node[] = [];
	const inlined = expandedBody(call, inlinedBody(call, out, st, loc), st);
	const endLabel = freshLabel(st.ctx, "inl");
	const plan: JumpPlan = { endLabel, contLabel: "", loopLabel: d.forOfLabel, contUsed: false };
	const stmts = extractBodyStmts(fuseYields(inlined, d, bindingSym, plan, st.ctx));
	out.push(makeSwitchWrapper(stmts, endLabel, loc));
	return makeBlock(out, loc);
}

function forwardFor(node: Node, d: ForOfStmtData, call: InlineCall, st: InlineState): Node {
	const out: Node[] = [];
	d.forOfIterable = forwardedSource(call, out, st, node.location);
	out.push(inlineStmt(node, st));
	return makeBlock(out, node.location);
}

function forwardedSource(call: InlineCall, out: Node[], st: InlineState, loc: SourceLocation): Node {
	const stmts = extractBodyStmts(expandedBody(call, inlinedBody(call, out, st, loc), st));
	const ret = stmts.pop()!;
	for (const s of stmts) { out.push(s); }
	const returned = (ret.data as ReturnStmtData).argument!;
	const sym = call.decl.resolvedSym!;
	st.expanding.add(sym);
	const inner = matchIterable(returned, st);
	const source = inner != null ? boundSource(returned, inner, out, st, loc) : null;
	st.expanding.delete(sym);
	if (source != null) return source;
	const temp = freshOwnedSym(st.ctx, "fwd", returned.nodeType);
	const decl = makeVarDecl(temp.name, returned, DeclKind.Const, loc);
	decl.resolvedSym = temp;
	out.push(decl);
	return makeIdentResolved(temp, loc);
}

interface ZipShape {
	mode: string;
	padding: Node[];
}

interface Stepper {
	start: Node[];
	counter: Symbol | null;
	guard: Node;
	pre: Node[];
	value: Node;
	post: Node[];
}

interface ZipLoop {
	setup: Node[];
	guard: Node;
	round: Node[];
	values: Node[];
	next: Node[];
}

interface Quiet {
	own: HashSet<Symbol>;
	leaves: HashSet<Symbol>;
	counter: Symbol | null;
	bounded: Symbol | null;
}

function zipFor(node: Node, d: ForOfStmtData, st: InlineState): Node | null {
	if (patternHasDefaults(d.forOfPattern) || d.forOfIterable.kind != NodeKind.CallExpr) return null;
	const target = callTarget(transformInstantiation(st.ctx), d.forOfIterable);
	if (target == null || hostRoutineKey(target.sym, stdPathOf(st.ctx.checkerCtx)) != ZIP_KEY) return null;
	const args = target.args;
	if (args.length == 0 || args.length > 2 || args[0].kind != NodeKind.ArrayLiteral) return null;
	const elements = (args[0].data as ArrayLiteralData).elements;
	const shape = elements.length > 0 ? zipShape(args, elements.length as int32) : null;
	if (shape == null) return null;
	const tuple = getIteratorYieldType(peelTransparentInstance(d.forOfIterable.nodeType!));
	const elemType = destrPositionalElemType(tuple, 0);
	const longest = shape.mode == "longest";
	if (longest && !isWordType(elemType)) return null;
	const loc = node.location;
	const ctx = st.ctx;
	const out: Node[] = [];
	const steppers: Stepper[] = [];
	for (const e of elements) {
		const bound: Node[] = [];
		const source = zipSource(e, bound, st, loc);
		if (source == null) return null;
		for (const s of bound) { out.push(s); }
		steppers.push(source);
	}
	const bindingSym = node.resolvedSym;
	node.resolvedSym = null;
	const zl = longest ? longestLoop(steppers, shape.padding, elemType, out, ctx, loc) : lockstepLoop(steppers, loc);
	const yielded = createNode(NodeKind.ArrayLiteral, { elements: zl.values } as ArrayLiteralData, syntheticToken(loc));
	yielded.nodeType = tuple;
	const parts = bindingSym != null && d.forOfPattern == null ? partsPattern(d, bindingSym, zl.values.length as int32, tuple, ctx) : null;
	if (parts != null) d.forOfPattern = parts;
	const step = makeExprStmt(createNode(NodeKind.YieldExpr, { yieldArg: yielded, isDelegate: false } as YieldExprData, syntheticToken(loc)), loc);
	const body = zl.round.concat([step]).concat(zl.next);
	const loop = makeWhile(zl.guard, makeBlock(body, loc), loc);
	const endLabel = freshLabel(ctx, "inl");
	const plan: JumpPlan = { endLabel, contLabel: "", loopLabel: d.forOfLabel, contUsed: false };
	const stmts = extractBodyStmts(fuseYields(makeBlock(zl.setup.concat([loop]), loc), d, bindingSym, plan, ctx));
	out.push(makeSwitchWrapper(stmts, endLabel, loc));
	return makeBlock(out, loc);
}

function zipShape(args: Node[], count: int32): ZipShape | null {
	if (args.length == 1 || args[1].kind == NodeKind.NullLiteral) return { mode: "shortest", padding: [] };
	const options = unconverted(args[1]);
	if (options.kind != NodeKind.ObjectLiteral) return null;
	const o = options.data as ObjectLiteralData;
	if (o.keys.length != o.properties.length) return null;
	let mode = "shortest";
	let padding: Node[] = [];
	for (let i = 0; i < o.keys.length; i += 1) {
		const value = presentValue(unconverted(o.properties[i]));
		if (o.keys[i] == "mode" && value.kind == NodeKind.StringLiteral) mode = (value.data as StringLiteralData).value;
		else if (o.keys[i] == "padding" && value.kind == NodeKind.ArrayLiteral) padding = (value.data as ArrayLiteralData).elements;
		else return null;
	}
	if (mode != "shortest" && mode != "longest") return null;
	for (const p of padding) {
		if (p.kind == NodeKind.SpreadExpr || hasEffect(p)) return null;
	}
	if (mode == "longest" && padding.length < count) return null;
	return { mode, padding };
}

function presentValue(v: Node): Node {
	if (v.kind != NodeKind.ObjectLiteral) return v;
	const w = (v.data as ObjectLiteralData).properties;
	return w.length == 2 && w[1].kind == NodeKind.BooleanLiteral && (w[1].data as BooleanLiteralData).boolValue ? unconverted(w[0]) : v;
}

function zipSource(e: Node, bound: Node[], st: InlineState, loc: SourceLocation): Stepper | null {
	if (e.kind != NodeKind.CallExpr || bypassesCopy(e, st)) return null;
	const copy = cloneNodeKeepSem(e);
	const call = matchIterable(copy, st);
	if (call == null || !isGenerator(call.decl)) return null;
	const body = expandedBody(call, inlinedBody(call, bound, st, loc), st);
	const leaves = new HashSet<Symbol>();
	for (const s of bound) {
		if (leafArrowDecl(s)) leaves.add(s.resolvedSym!);
	}
	return stepper(body, leaves);
}

function bypassesCopy(node: Node, st: InlineState): boolean {
	if (st.fromCaller.has(node)) return true;
	if (node.kind == NodeKind.Identifier && node.resolvedSym != null && st.stored.has(node.resolvedSym!)) return true;
	let found = false;
	forEachChild(node, (child: Node): void => {
		if (!found && bypassesCopy(child, st)) found = true;
	});
	return found;
}

function lockstepLoop(steppers: Stepper[], loc: SourceLocation): ZipLoop {
	const zl: ZipLoop = { setup: [], guard: steppers[0].guard, round: [], values: [], next: [] };
	const anchors: Stepper[] = [];
	for (let k = 0; k < steppers.length; k += 1) {
		const s = steppers[k];
		const anchor = sharedAnchor(anchors, s);
		if (k > 0) zl.guard = makeBinary(zl.guard, "&&", s.guard, loc);
		zl.values.push(s.value);
		if (anchor == null) {
			if (s.counter != null) anchors.push(s);
			for (const t of s.start) { zl.setup.push(t); }
			for (const t of s.pre) { zl.round.push(t); }
			for (const t of s.post) { zl.next.push(t); }
			continue;
		}
		const shared = new HashMap<Symbol, Symbol>();
		shared.set(s.counter!, anchor.counter!);
		applyRenames(s.guard, shared, new HashMap<string, string>());
		applyRenames(s.value, shared, new HashMap<string, string>());
	}
	return zl;
}

function sharedAnchor(anchors: Stepper[], s: Stepper): Stepper | null {
	if (s.counter == null) return null;
	for (const a of anchors) {
		if (sameType(a.counter!.symbolType, s.counter!.symbolType)) return a;
	}
	return null;
}

function longestLoop(steppers: Stepper[], padding: Node[], elemType: Type | null, out: Node[], ctx: TransformContext, loc: SourceLocation): ZipLoop {
	const zl: ZipLoop = { setup: [], guard: makeBool(true, loc), round: [], values: [], next: [] };
	const flag = (sym: Symbol): Node => makeTypedIdentResolved(sym, booleanType(), loc);
	const word = (sym: Symbol): Node => makeTypedIdentResolved(sym, elemType, loc);
	const seen = freshMutable(ctx, "zany", booleanType());
	zl.setup.push(letDecl(seen, makeBool(false, loc), loc));
	zl.round.push(makeExprStmt(makeAssign(flag(seen), makeBool(false, loc), loc), loc));
	for (let k = 0; k < steppers.length; k += 1) {
		const s = steppers[k];
		const pad = freshOwnedSym(ctx, "zpad", elemType);
		out.push(constDecl(pad, padding[k], loc));
		const open = freshMutable(ctx, "zopen", booleanType());
		const held = freshMutable(ctx, "zval", elemType);
		for (const t of s.start) { zl.setup.push(t); }
		zl.setup.push(letDecl(open, makeBool(true, loc), loc));
		zl.setup.push(letDecl(held, word(pad), loc));
		const live: Node[] = [];
		for (const t of s.pre) { live.push(t); }
		live.push(makeExprStmt(makeAssign(word(held), s.value, loc), loc));
		live.push(makeExprStmt(makeAssign(flag(seen), makeBool(true, loc), loc), loc));
		const ended = makeExprStmt(makeAssign(flag(open), makeBool(false, loc), loc), loc);
		zl.round.push(makeExprStmt(makeAssign(word(held), word(pad), loc), loc));
		zl.round.push(makeIf(flag(open), makeBlock([makeIf(s.guard, makeBlock(live, loc), makeBlock([ended], loc), loc)], loc), null, loc));
		zl.values.push(word(held));
		if (s.post.length > 0) zl.next.push(makeIf(flag(open), makeBlock(s.post, loc), null, loc));
	}
	zl.round.push(makeIf(makeUnary("!", flag(seen), loc), makeBlock([makeBreak(loc)], loc), null, loc));
	return zl;
}

function freshMutable(ctx: TransformContext, prefix: string, t: Type | null): Symbol {
	ctx.tempCounter += 1;
	return newLoweredSym(ctx, SymbolKind.Variable, `__${prefix}_${ctx.tempCounter}`, t, true);
}

function letDecl(sym: Symbol, init: Node, loc: SourceLocation): Node {
	const decl = makeVarDecl(sym.name, init, DeclKind.Let, loc);
	decl.resolvedSym = sym;
	decl.nodeType = sym.symbolType;
	return decl;
}

function constDecl(sym: Symbol, init: Node, loc: SourceLocation): Node {
	const decl = makeVarDecl(sym.name, init, DeclKind.Const, loc);
	decl.resolvedSym = sym;
	decl.nodeType = sym.symbolType;
	return decl;
}

function partsPattern(d: ForOfStmtData, binding: Symbol, arity: int32, tuple: Type | null, ctx: TransformContext): Node | null {
	const body = d.forOfBody;
	if (writesTo(body, binding) || indexedReads(body, binding, arity) != readCount(body, binding)) return null;
	const loc = d.bindingLocation;
	const parts: Symbol[] = [];
	const names: Node[] = [];
	for (let k = 0; k < arity; k += 1) {
		const part = freshOwnedSym(ctx, binding.name, destrPositionalElemType(tuple, k));
		parts.push(part);
		names.push(makeIdentResolved(part, loc));
	}
	d.forOfBody = walkNode(body, (n: Node): Node => {
		const k = partIndex(n, binding, arity);
		return k < 0 ? n : makeIdentResolved(parts[k], n.location);
	});
	return createNode(NodeKind.ArrayPattern, { patternElements: names, hasRestElement: false, patternDefaults: [] } as ArrayPatternData, syntheticToken(loc));
}

function indexedReads(node: Node, binding: Symbol, arity: int32): int32 {
	if (partIndex(node, binding, arity) >= 0) return 1;
	let n: int32 = 0;
	forEachChild(node, (child: Node): void => { n += indexedReads(child, binding, arity); });
	return n;
}

function partIndex(node: Node, binding: Symbol, arity: int32): int32 {
	if (node.kind != NodeKind.ArrayAccess) return -1;
	const a = node.data as ArrayAccessData;
	const arr = derefed(a.array);
	if (arr.kind != NodeKind.Identifier || arr.resolvedSym != binding) return -1;
	let index = a.index;
	while (index.kind == NodeKind.HiddenStdConv) index = (index.data as HiddenStdConvData).convExpr;
	if (index.kind != NodeKind.NumberLiteral) return -1;
	const lit = index.data as NumberLiteralData;
	if (lit.isFloat || lit.intVal < 0 || lit.intVal >= (arity as int64)) return -1;
	return lit.intVal as int32;
}

function stepper(body: Node, leaves: HashSet<Symbol>): Stepper | null {
	const stmts = flatStatements(body);
	if (stmts.length == 0) return null;
	const loop = stmts[stmts.length - 1];
	const start = stmts.slice(0, stmts.length - 1);
	let guard: Node;
	let inner: Node[];
	let update: Node | null = null;
	if (loop.kind == NodeKind.ForStmt) {
		const f = loop.data as ForStmtData;
		if (f.forInit == null || f.forInit.kind != NodeKind.VariableDecl || f.forCondition == null || f.forUpdate == null) return null;
		start.push(f.forInit);
		guard = f.forCondition;
		update = f.forUpdate;
		inner = flatStatements(f.forBody);
	} else if (loop.kind == NodeKind.WhileStmt) {
		const w = loop.data as WhileStmtData;
		if (w.whileLabel != "") return null;
		guard = w.whileCondition;
		inner = flatStatements(w.whileBody);
	} else {
		return null;
	}
	for (const s of start) {
		if (leafArrowDecl(s)) leaves.add(s.resolvedSym!);
	}
	let at = -1;
	for (let k = 0; k < inner.length; k += 1) {
		if (isYieldStmt(inner[k])) {
			if (at >= 0) return null;
			at = k;
		} else if (holdsYield(inner[k])) {
			return null;
		}
	}
	if (at < 0) return null;
	const value = ((inner[at].data as ExprStmtData).expr.data as YieldExprData).yieldArg;
	if (value == null) return null;
	const pre = inner.slice(0, at);
	const post = inner.slice(at + 1);
	if (update != null) post.push(makeExprStmt(update, update.location));
	const own = new HashSet<Symbol>();
	for (const s of start.concat(pre)) {
		if (s.kind == NodeKind.VariableDecl) {
			if (s.resolvedSym == null) return null;
			own.add(s.resolvedSym!);
		}
	}
	const counter = loopCounter(guard, start, pre, post);
	const q: Quiet = { own, leaves, counter, bounded: counter != null ? boundArray((guard.data as BinaryExprData).right) : null };
	if (!quiet(guard, q) || !quiet(value, q)) return null;
	for (const s of start.concat(pre).concat(post)) {
		if (!quietStmt(s, q)) return null;
	}
	const shareable = counter != null && pre.length == 0 && post.length == 1 && start.length == 1;
	return { start, counter: shareable ? counter : null, guard, pre, value, post };
}

function isYieldStmt(s: Node): boolean {
	if (s.kind != NodeKind.ExprStmt) return false;
	const e = (s.data as ExprStmtData).expr;
	return e.kind == NodeKind.YieldExpr && !(e.data as YieldExprData).isDelegate;
}

function loopCounter(guard: Node, start: Node[], pre: Node[], post: Node[]): Symbol | null {
	if (guard.kind != NodeKind.BinaryExpr) return null;
	const g = guard.data as BinaryExprData;
	if (g.operator != "<" || g.left.kind != NodeKind.Identifier || g.left.resolvedSym == null) return null;
	const counter = g.left.resolvedSym!;
	if (hasEffect(g.right) || mentions(g.right, counter)) return null;
	let zero = false;
	for (const s of start) {
		if (s.kind == NodeKind.VariableDecl && s.resolvedSym == counter && isZero((s.data as VariableDeclData).initializer)) zero = true;
	}
	if (!zero) return null;
	for (const s of pre) {
		if (writesTo(s, counter)) return null;
	}
	let steps: int32 = 0;
	for (const s of post) {
		if (!writesTo(s, counter)) continue;
		if (s.kind != NodeKind.ExprStmt || !stepsByOne((s.data as ExprStmtData).expr, counter)) return null;
		steps += 1;
	}
	return steps == 1 ? counter : null;
}

function leafArrowDecl(s: Node): boolean {
	if (s.kind != NodeKind.VariableDecl || s.resolvedSym == null) return false;
	const d = s.data as VariableDeclData;
	if (d.declKind != DeclKind.Const || d.initializer == null) return false;
	const arrow = unconverted(d.initializer);
	if (arrow.kind != NodeKind.ArrowFunction) return false;
	const value = lambdaLeafValue(arrow);
	return value != null && trapFree(value);
}

function trapFree(e: Node): boolean {
	if (e.kind == NodeKind.BinaryExpr && divides((e.data as BinaryExprData).operator) && !isFloatType(e.nodeType)) return false;
	let free = true;
	forEachChild(e, (child: Node): void => {
		if (free && !trapFree(child)) free = false;
	});
	return free;
}

function divides(op: string): boolean {
	return op == "/" || op == "%" || op == "**" || op == "/=" || op == "%=" || op == "**=";
}

function quietStmt(s: Node, q: Quiet): boolean {
	if (s.kind == NodeKind.VariableDecl) {
		const init = (s.data as VariableDeclData).initializer;
		return init != null && (leafArrowDecl(s) || quiet(init, q));
	}
	return s.kind == NodeKind.ExprStmt && quiet((s.data as ExprStmtData).expr, q);
}

function quiet(e: Node, q: Quiet): boolean {
	match (e.kind) {
		NodeKind.Identifier | NodeKind.NumberLiteral | NodeKind.StringLiteral | NodeKind.BooleanLiteral | NodeKind.NullLiteral => {
			return true;
		},
		NodeKind.HiddenStdConv => {
			return quiet((e.data as HiddenStdConvData).convExpr, q);
		},
		NodeKind.TypeAssertion => {
			const checked = e.flags.has(NodeFlag.ObjCheck) || e.flags.has(NodeFlag.ConvCheck);
			return isWordType(e.nodeType) && !checked && quiet((e.data as TypeAssertionData).asExpr, q);
		},
		NodeKind.ArrayLiteral => {
			for (const el of (e.data as ArrayLiteralData).elements) {
				if (!quiet(el, q)) return false;
			}
			return true;
		},
		NodeKind.ArrayAccess => {
			const a = e.data as ArrayAccessData;
			const arr = derefed(a.array);
			return q.bounded != null && arr.kind == NodeKind.Identifier && arr.resolvedSym == q.bounded
				&& a.index.kind == NodeKind.Identifier && a.index.resolvedSym == q.counter;
		},
		NodeKind.MemberExpr => {
			const m = e.data as MemberExprData;
			return m.property == "length" && !m.isOptional && derefed(m.object).kind == NodeKind.Identifier;
		},
		NodeKind.BinaryExpr => {
			const b = e.data as BinaryExprData;
			if (isAssignOp(b.operator)) {
				return !divides(b.operator) && b.operator != "&&=" && b.operator != "||=" && b.operator != "??="
					&& b.left.kind == NodeKind.Identifier && b.left.resolvedSym != null && q.own.has(b.left.resolvedSym!) && quiet(b.right, q);
			}
			if (e.flags.has(NodeFlag.UserOp) || !isWordType(e.nodeType)) return false;
			if (divides(b.operator) && !isFloatType(e.nodeType)) return false;
			return quiet(b.left, q) && quiet(b.right, q);
		},
		NodeKind.UnaryExpr => {
			const u = e.data as UnaryExprData;
			const op = u.unaryOp;
			return isWordType(e.nodeType) && (op == "-" || op == "+" || op == "!" || op == "~") && quiet(u.operand, q);
		},
		NodeKind.UpdateExpr => {
			const u = e.data as UpdateExprData;
			return u.updateArg.kind == NodeKind.Identifier && u.updateArg.resolvedSym != null && q.own.has(u.updateArg.resolvedSym!);
		},
		NodeKind.ConditionalExpr => {
			const c = e.data as ConditionalExprData;
			return isWordType(e.nodeType) && quiet(c.ternaryCondition, q) && quiet(c.ternaryConsequent, q) && quiet(c.ternaryAlternate, q);
		},
		NodeKind.CallExpr => {
			const c = e.data as CallExprData;
			if (c.callee.kind != NodeKind.Identifier || c.callee.resolvedSym == null || !q.leaves.has(c.callee.resolvedSym!)) return false;
			for (const a of c.arguments) {
				if (!quiet(a, q)) return false;
			}
			return true;
		},
		_ => {
			return false;
		},
	};
}

function flatStatements(body: Node): Node[] {
	const out: Node[] = [];
	for (const s of extractBodyStmts(body)) {
		if (s.kind == NodeKind.BlockStmt || isOpenWrapper(s)) {
			for (const inner of flatStatements(s.kind == NodeKind.BlockStmt ? s : (s.data as DoWhileStmtData).doBody)) { out.push(inner); }
		} else {
			out.push(s);
		}
	}
	return out;
}

function isOpenWrapper(node: Node): boolean {
	return isWrapper(node) && !leavesTo(node, (node.data as DoWhileStmtData).dwLabel);
}

function leavesTo(node: Node, label: string): boolean {
	if (node.kind == NodeKind.BreakStmt && (node.data as BreakStmtData).breakLabel == label) return true;
	let found = false;
	forEachChild(node, (child: Node): void => {
		if (!found && leavesTo(child, label)) found = true;
	});
	return found;
}

function isZero(e: Node | null): boolean {
	if (e == null) return false;
	if (e.kind == NodeKind.HiddenStdConv) return isZero((e.data as HiddenStdConvData).convExpr);
	if (e.kind != NodeKind.NumberLiteral) return false;
	const lit = e.data as NumberLiteralData;
	return !lit.isFloat && lit.intVal == 0;
}

function stepsByOne(step: Node, counter: Symbol): boolean {
	if (step.kind == NodeKind.UpdateExpr) {
		const u = step.data as UpdateExprData;
		return u.updateOp == "++" && u.updateArg.kind == NodeKind.Identifier && u.updateArg.resolvedSym == counter;
	}
	if (step.kind != NodeKind.BinaryExpr) return false;
	const b = step.data as BinaryExprData;
	if (b.operator != "+=" || b.left.kind != NodeKind.Identifier || b.left.resolvedSym != counter) return false;
	let one = b.right;
	while (one.kind == NodeKind.HiddenStdConv) one = (one.data as HiddenStdConvData).convExpr;
	return one.kind == NodeKind.NumberLiteral && !(one.data as NumberLiteralData).isFloat && (one.data as NumberLiteralData).intVal == 1;
}

function boundArray(bound: Node): Symbol | null {
	let e = bound;
	while (e.kind == NodeKind.HiddenStdConv || e.kind == NodeKind.TypeAssertion) {
		e = e.kind == NodeKind.HiddenStdConv ? (e.data as HiddenStdConvData).convExpr : (e.data as TypeAssertionData).asExpr;
	}
	if (e.kind != NodeKind.MemberExpr || (e.data as MemberExprData).property != "length") return null;
	const arr = derefed((e.data as MemberExprData).object);
	return arr.kind == NodeKind.Identifier ? arr.resolvedSym : null;
}

function derefed(e: Node): Node {
	return e.kind == NodeKind.HiddenDeref ? derefed((e.data as HiddenDerefData).expr) : e;
}

function expandConsumer(call: InlineCall, returned: Type | null, st: InlineState, loc: SourceLocation): ConsumerExpansion {
	if (call.construct != null) return expandConstruction(call, st, loc);
	const ctx = st.ctx;
	const stmts: Node[] = [];
	let result: Symbol | null = null;
	if (returned != null && returned.kind != TypeKind.Void) {
		const held = withoutUnowned(returned);
		result = freshOwnedSym(ctx, "res", held);
		const decl = makeVarDecl(result.name, makeNull(loc), DeclKind.Let, loc);
		decl.resolvedSym = result;
		decl.nodeType = held;
		stmts.push(decl);
	}
	const out: Node[] = [];
	const endLabel = freshLabel(ctx, "cinl");
	const body = returnsAsBreaks(inlinedBody(call, out, st, loc), result, endLabel);
	out.push(makeSwitchWrapper(extractBodyStmts(expandedBody(call, body, st)), endLabel, loc));
	stmts.push(makeBlock(out, loc));
	return { stmts, result };
}

function expandedBody(call: InlineCall, body: Node, st: InlineState): Node {
	const sym = call.decl.resolvedSym!;
	st.expanding.add(sym);
	const inlined = walkNode(body, (n: Node): Node => inlineStmt(n, st));
	st.expanding.delete(sym);
	return inlined;
}

function unrolledRest(call: InlineCall, st: InlineState): InlineCall | null {
	if (!isGenerator(call.decl) || call.pure == true) return null;
	const fd = call.decl.data as FunctionDeclData;
	const params = call.decl.paramSyms!;
	for (let at = 0; at < params.length; at += 1) {
		const list = unconverted(call.args[at]);
		if (list.kind != NodeKind.ArrayLiteral) continue;
		const elements = (list.data as ArrayLiteralData).elements;
		if (!loopsOnlyOver(fd.fnBody, params[at]) || writesTo(fd.fnBody, params[at])) continue;
		let plain = true;
		for (const e of elements) { if (e.kind == NodeKind.SpreadExpr) plain = false; }
		if (plain) return unrolledAt(call, at, elements, st);
	}
	return null;
}

function loopsOnlyOver(body: Node, param: Symbol): boolean {
	const total = readCount(body, param);
	return total > 0 && readOncePerPath(body, param) && loopHeads(body, param) == total;
}

function loopHeads(node: Node, param: Symbol): int32 {
	let n: int32 = 0;
	if (node.kind == NodeKind.ForOfStmt) {
		const d = node.data as ForOfStmtData;
		const head = d.forOfIterable;
		if (head.kind == NodeKind.Identifier && head.resolvedSym == param) {
			if (d.forOfPattern != null || holdsJump(d.forOfBody)) return -1;
			n = 1;
		}
	}
	if (isRoutineOrTestNode(node)) return 0;
	let bad = false;
	forEachChild(node, (child: Node): void => {
		const k = loopHeads(child, param);
		if (k < 0) bad = true;
		else n += k;
	});
	return bad ? -1 : n;
}

function holdsJump(node: Node): boolean {
	if (node.kind == NodeKind.BreakStmt || node.kind == NodeKind.ContinueStmt || node.kind == NodeKind.ReturnStmt) return true;
	if (isRoutineOrTestNode(node)) return false;
	let found = false;
	forEachChild(node, (child: Node): void => {
		if (!found && holdsJump(child)) found = true;
	});
	return found;
}

function unrolledAt(call: InlineCall, at: int32, elements: Node[], st: InlineState): InlineCall {
	const ctx = st.ctx;
	const fd = call.decl.data as FunctionDeclData;
	const params = call.decl.paramSyms!;
	const loc = call.decl.location;
	const heads: Symbol[] = [];
	for (const e of elements) { heads.push(freshOwnedSym(ctx, "src", e.nodeType)); }
	const body = walkNode(cloneNodeKeepSem(fd.fnBody), (n: Node): Node => {
		if (n.kind != NodeKind.ForOfStmt) return n;
		const d = n.data as ForOfStmtData;
		if (d.forOfIterable.kind != NodeKind.Identifier || d.forOfIterable.resolvedSym != params[at]) return n;
		const each: Node[] = [];
		for (const head of heads) {
			const renames = new HashMap<Symbol, Symbol>();
			renames.set(n.resolvedSym!, head);
			each.push(cloneFresh(d.forOfBody, renames, ctx, false));
		}
		return makeBlock(each, n.location);
	});
	const syms: Symbol[] = [];
	const names: string[] = [];
	const args: Node[] = [];
	for (let i = 0; i < params.length; i += 1) {
		if (i == at) {
			for (let k = 0; k < heads.length; k += 1) {
				syms.push(heads[k]);
				names.push(heads[k].name);
				args.push(elements[k]);
			}
		} else {
			syms.push(params[i]);
			names.push(fd.params[i]);
			args.push(call.args[i]);
		}
	}
	const types: string[] = [];
	for (const _n of names) { types.push(""); }
	const data = {
		fnName: fd.fnName, params: names, fnParamTypes: types, fnBody: body, fnFlags: fd.fnFlags, fnReturnType: fd.fnReturnType,
		fnDefaults: [], nativeName: fd.nativeName, nameLocation: fd.nameLocation,
	} as FunctionDeclData;
	const decl = createNode(NodeKind.FunctionDecl, data, syntheticToken(loc));
	decl.paramSyms = syms;
	decl.resolvedSym = call.decl.resolvedSym;
	return { decl, args, foreign: call.foreign };
}

function inlinedBody(call: InlineCall, out: Node[], st: InlineState, loc: SourceLocation): Node {
	const ctx = st.ctx;
	const fd = call.decl.data as FunctionDeclData;
	const params = call.decl.paramSyms!;
	const renames = new HashMap<Symbol, Symbol>();
	const sources = new HashMap<Symbol, Node>();
	const arrows = new HashMap<Symbol, Node>();
	for (let i = 0; i < call.args.length; i += 1) {
		const param = params[i];
		const arg = call.args[i];
		const writes = writesTo(fd.fnBody, param);
		const arrow = call.pure == true ? null : placedArrow(arg, param, fd.fnBody, st);
		if (arrow != null) {
			arrows.set(param, arrow);
			continue;
		}
		if (call.pure == true && isArrayParam(param)) {
			const read = placeOrBound(arg, out, st, loc);
			sources.set(param, arg.nodeType != null && arg.nodeType.kind == TypeKind.Ref ? makeHiddenDeref(read, loc) : read);
			continue;
		}
		if (!writes && isStableRead(arg) && storedRead(arg, st) == null) {
			renames.set(param, arg.resolvedSym!);
			continue;
		}
		const source = writes ? null : chainSource(fd.fnBody, param, arg, st);
		if (source != null) {
			sources.set(param, boundSource(arg, source, out, st, loc));
			continue;
		}
		const temp = freshOwnedSym(ctx, param.name, param.symbolType);
		const bound = makeVarDecl(temp.name, arg, writes ? DeclKind.Let : DeclKind.Const, loc);
		bound.resolvedSym = temp;
		bound.nodeType = param.symbolType;
		out.push(bound);
		renames.set(param, temp);
	}
	let copy = cloneFresh(fd.fnBody, renames, ctx, true);
	for (const param of arrows.keys()) copy = placeArrowCalls(copy, param, arrows.get(param)!, st);
	if (call.foreign) relocate(copy, loc);
	return walkNode(copy, (n: Node): Node => {
		const read = n.kind == NodeKind.Identifier ? n.resolvedSym : null;
		if (read == null || !sources.has(read)) return n;
		const copy = cloneNodeKeepSem(sources.get(read)!);
		markCalls(copy, st.fromCaller);
		return copy;
	});
}

// An arrow literal handed straight to a callback parameter that the body only calls never escapes, so each call
// runs the arrow's body where the call stood. This runs before lambda lifting, so a captured local is read and
// written in place.
function placedArrow(arg: Node, param: Symbol, body: Node, st: InlineState): Node | null {
	const arrow = unconverted(arg);
	if (st.ctx.jsBackend || arrow.kind != NodeKind.ArrowFunction || arrow.paramSyms == null) return null;
	const a = arrow.data as ArrowFunctionData;
	if (a.arrowFlags != "" || a.arrowBody == null || param.symbolType == null || param.symbolType.kind != TypeKind.Function) return null;
	if (a.arrowParams.length != arrow.paramSyms!.length || writesTo(body, param) || holdsArrowEscape(a.arrowBody)) return null;
	for (const dflt of a.arrowDefaults) {
		if (dflt != null) return null;
	}
	for (const p of a.arrowParams) {
		if (p.startsWith("...")) return null;
	}
	const sites: Node[] = [];
	collectArrowSites(body, param, sites);
	if (sites.length == 0 || sites.length != readCount(body, param)) return null;
	for (const site of sites) {
		if (!arrowFitsSite(arrow, site)) return null;
	}
	return arrow;
}

function holdsArrowEscape(node: Node): boolean {
	if (isRoutineOrTestNode(node) || node.kind == NodeKind.AwaitExpr || node.kind == NodeKind.YieldExpr || node.kind == NodeKind.DeferStmt || node.kind == NodeKind.DestructuringDecl) return true;
	if (node.kind == NodeKind.Identifier) {
		const name = (node.data as IdentifierData).name;
		if (name == "this" || (name == "arguments" && node.resolvedSym == null)) return true;
	}
	let found = false;
	forEachChild(node, (child: Node): void => {
		if (!found && holdsArrowEscape(child)) found = true;
	});
	return found;
}

function isCallOf(n: Node, fn: Symbol): boolean {
	if (n.kind != NodeKind.CallExpr || n.flags.has(NodeFlag.ExtCall)) return false;
	const callee = (n.data as CallExprData).callee;
	return callee.kind == NodeKind.Identifier && callee.resolvedSym == fn;
}

function underConversions(e: Node): Node {
	if (e.kind == NodeKind.HiddenStdConv || e.kind == NodeKind.HiddenSubConv) return underConversions((e.data as HiddenStdConvData).convExpr);
	if (e.kind == NodeKind.ObjectLiteral && e.nodeType != null && isMaybeType(e.nodeType)) {
		const wrap = e.data as ObjectLiteralData;
		if (wrap.keys.length == 2 && wrap.keys[0] == "value" && wrap.keys[1] == "present" && wrap.properties[1].kind == NodeKind.BooleanLiteral) return underConversions(wrap.properties[0]);
	}
	return e;
}

// A call of `fn` that is the whole value of its statement: an expression statement, the right side of a plain
// assignment to a name, a yielded value, a declaration's initializer or an `if` test, optionally negated.
function arrowSite(stmt: Node, fn: Symbol): Node | null {
	let e: Node | null = null;
	if (stmt.kind == NodeKind.ExprStmt) {
		e = (stmt.data as ExprStmtData).expr;
		if (e.kind == NodeKind.YieldExpr) {
			const y = e.data as YieldExprData;
			e = y.isDelegate ? null : y.yieldArg;
		} else if (e.kind == NodeKind.BinaryExpr) {
			const b = e.data as BinaryExprData;
			e = b.operator == "=" && b.left.kind == NodeKind.Identifier ? b.right : null;
		}
	} else if (stmt.kind == NodeKind.VariableDecl) {
		e = (stmt.data as VariableDeclData).initializer;
	} else if (stmt.kind == NodeKind.IfStmt) {
		e = (stmt.data as IfStmtData).condition;
		if (e.kind == NodeKind.UnaryExpr && (e.data as UnaryExprData).unaryOp == "!") e = (e.data as UnaryExprData).operand;
	}
	if (e == null) return null;
	const call = underConversions(e);
	return isCallOf(call, fn) ? call : null;
}

function collectArrowSites(node: Node, fn: Symbol, out: Node[]): void {
	if (node.kind == NodeKind.BlockStmt) {
		for (const s of (node.data as BlockStmtData).statements) {
			const site = arrowSite(s, fn);
			if (site != null) out.push(site);
		}
	}
	forEachChild(node, (child: Node): void => { collectArrowSites(child, fn, out); });
}

function arrowFitsSite(arrow: Node, site: Node): boolean {
	const params = arrow.paramSyms!;
	const args = (site.data as CallExprData).arguments;
	if (args.length < params.length) return false;
	for (let i = 0; i < params.length; i += 1) {
		if (!sameType(args[i].nodeType, params[i].symbolType)) return false;
	}
	const body = (arrow.data as ArrowFunctionData).arrowBody;
	if (site.nodeType == null || site.nodeType.kind == TypeKind.Void) return true;
	if (body.kind != NodeKind.BlockStmt) return resultFits(body.nodeType, site.nodeType);
	return returnsOfType(body, site.nodeType);
}

// The checker leaves a numeric result in a wider slot unconverted when the widening is exact and not across the
// 64-bit boundary; every other numeric pair gets a conversion node or an error there, so those keep the call.
function resultFits(result: Type | null, slot: Type | null): boolean {
	if (sameType(result, slot)) return true;
	if (result == null || slot == null || !isNumeric(result) || !isNumeric(slot)) return false;
	return !numericConvRefuses(result, slot) && !isNarrowingIntConv(result, slot) && !isWideningInt64Conv(result, slot);
}

function returnsOfType(node: Node, t: Type | null): boolean {
	if (node.kind == NodeKind.ReturnStmt) {
		const arg = (node.data as ReturnStmtData).argument;
		return arg != null && resultFits(arg.nodeType, t);
	}
	let ok = true;
	forEachChild(node, (child: Node): void => {
		if (ok && !returnsOfType(child, t)) ok = false;
	});
	return ok;
}

function placeArrowCalls(body: Node, fn: Symbol, arrow: Node, st: InlineState): Node {
	return walkNode(body, (n: Node): Node => {
		if (n.kind != NodeKind.BlockStmt) return n;
		const out: Node[] = [];
		for (const stmt of (n.data as BlockStmtData).statements) {
			const site = arrowSite(stmt, fn);
			if (site == null) {
				out.push(stmt);
				continue;
			}
			const bare = stmt.kind == NodeKind.ExprStmt && (stmt.data as ExprStmtData).expr == site;
			const leaf = bare ? null : leafCallValue(site, arrow, fn.name);
			if (leaf != null) {
				markCalls(leaf, st.fromCaller);
				out.push(walkNode(stmt, (c: Node): Node => c == site ? leaf : c));
				continue;
			}
			const placed = placedCall(site, arrow, !bare, st, stmt.location);
			for (const s of placed.stmts) out.push(s);
			if (bare) continue;
			const res = placed.result;
			if (res == null) throw new Error("internal: an arrow call whose value is read has no result slot");
			out.push(walkNode(stmt, (c: Node): Node => c == site ? makeIdentResolved(res, stmt.location) : c));
		}
		n.data = { statements: out };
		return n;
	});
}

function placedCall(site: Node, arrow: Node, valueRead: boolean, st: InlineState, loc: SourceLocation): ConsumerExpansion {
	const ctx = st.ctx;
	const params = arrow.paramSyms!;
	const args = (site.data as CallExprData).arguments;
	const a = arrow.data as ArrowFunctionData;
	const stmts: Node[] = [];
	let result: Symbol | null = null;
	if (valueRead && site.nodeType != null && site.nodeType.kind != TypeKind.Void) {
		const held = withoutUnowned(site.nodeType);
		result = freshOwnedSym(ctx, "res", held);
		const decl = makeVarDecl(result.name, makeNull(loc), DeclKind.Let, loc);
		decl.resolvedSym = result;
		decl.nodeType = held;
		stmts.push(decl);
	}
	const inner: Node[] = [];
	const renames = new HashMap<Symbol, Symbol>();
	for (let i = 0; i < args.length; i += 1) {
		const arg = args[i];
		const param = i < params.length ? params[i] : null;
		const writes = param != null && writesTo(a.arrowBody, param);
		if (param != null && !writes && isStableRead(arg) && storedRead(arg, st) == null) {
			renames.set(param, arg.resolvedSym!);
			continue;
		}
		if (param == null && droppable(arg)) continue;
		const temp = freshOwnedSym(ctx, param != null ? param.name : "arg", param != null ? param.symbolType : arg.nodeType);
		const bound = makeVarDecl(temp.name, cloneNodeKeepSem(arg), writes ? DeclKind.Let : DeclKind.Const, loc);
		bound.resolvedSym = temp;
		bound.nodeType = temp.symbolType;
		inner.push(bound);
		if (param != null) renames.set(param, temp);
	}
	const copy = cloneFresh(a.arrowBody, renames, ctx, true);
	markCalls(copy, st.fromCaller);
	if (copy.kind == NodeKind.BlockStmt) {
		const endLabel = freshLabel(ctx, "arw");
		inner.push(makeSwitchWrapper(extractBodyStmts(returnsAsBreaks(copy, result, endLabel)), endLabel, loc));
	} else {
		inner.push(makeExprStmt(result != null ? makeAssign(makeIdentResolved(result, loc), copy, loc) : copy, loc));
	}
	stmts.push(makeBlock(inner, loc));
	return { stmts, result };
}

function isArrayParam(param: Symbol): boolean {
	return param.symbolType != null && param.symbolType.kind == TypeKind.Array;
}

// A `this arr: Vec<T>` receiver is lent: it reads a `T[]` through it and a `Vec<T>` in place, never a copy, and
// neither the expanded body nor a pure leaf arrow can write the place it reads.
function placeOrBound(arg: Node, out: Node[], st: InlineState, loc: SourceLocation): Node {
	if (isPlace(arg) && storedRead(arg, st) == null) return arg;
	const inner = matchConsumer(arg, st);
	const r = inner != null ? expandConsumer(inner, arg.nodeType, st, loc) : null;
	if (r != null && r.result != null) {
		for (const s of r.stmts) { out.push(s); }
		return makeIdentResolved(r.result!, loc);
	}
	const temp = freshOwnedSym(st.ctx, "view", arg.nodeType);
	const bound = makeVarDecl(temp.name, arg, DeclKind.Const, loc);
	bound.resolvedSym = temp;
	bound.nodeType = arg.nodeType;
	out.push(bound);
	return makeIdentResolved(temp, loc);
}

function isPlace(n: Node): boolean {
	if (n.kind == NodeKind.Identifier) {
		const sym = n.resolvedSym;
		return sym != null && (sym.symbolKind == SymbolKind.Variable || sym.symbolKind == SymbolKind.Parameter);
	}
	if (n.kind == NodeKind.HiddenDeref) return isPlace((n.data as HiddenDerefData).expr);
	if (n.kind != NodeKind.MemberExpr || (n.data as MemberExprData).isOptional) return false;
	const field = n.resolvedSym;
	return field != null && field.symbolKind == SymbolKind.Property && !hasFlag(field, SymbolFlag.Static) && isPlace((n.data as MemberExprData).object);
}

function relocate(node: Node, loc: SourceLocation): void {
	node.location = loc;
	forEachChild(node, (child: Node): void => { relocate(child, loc); });
}

function markCalls(node: Node, out: HashSet<Node>): void {
	if (node.kind == NodeKind.CallExpr) out.add(node);
	forEachChild(node, (child: Node): void => { markCalls(child, out); });
}

function chainSource(body: Node, param: Symbol, arg: Node, st: InlineState): InlineCall | null {
	if (!readOncePerPath(body, param)) return null;
	return matchIterable(arg, st);
}

function readOncePerPath(body: Node, param: Symbol): boolean {
	const total = readCount(body, param);
	if (total == 0 || loopFreeReads(body, param) != total) return false;
	const runs = pathReads(extractBodyStmts(body), param);
	return runs.ended <= 1 && runs.through <= 1;
}

function pathReads(stmts: Node[], sym: Symbol): PathReads {
	let ended: int32 = -1;
	let through: int32 = 0;
	for (const s of stmts) {
		const r = statementReads(s, sym);
		if (r.ended >= 0 && through + r.ended > ended) ended = through + r.ended;
		if (r.through < 0) return { ended, through: -1 };
		through += r.through;
	}
	return { ended, through };
}

function statementReads(s: Node, sym: Symbol): PathReads {
	if (s.kind == NodeKind.ReturnStmt || s.kind == NodeKind.ThrowStmt) return { ended: readCount(s, sym), through: -1 };
	if (s.kind == NodeKind.BlockStmt) return pathReads((s.data as BlockStmtData).statements, sym);
	if (s.kind != NodeKind.IfStmt) return { ended: -1, through: readCount(s, sym) };
	const d = s.data as IfStmtData;
	const test = readCount(d.condition, sym);
	const a = pathReads(extractBodyStmts(d.consequent), sym);
	const b = d.alternate != null ? pathReads(extractBodyStmts(d.alternate), sym) : { ended: -1, through: 0 };
	const ended = a.ended > b.ended ? a.ended : b.ended;
	const through = a.through > b.through ? a.through : b.through;
	return { ended: ended < 0 ? -1 : test + ended, through: through < 0 ? -1 : test + through };
}

function loopFreeReads(node: Node, sym: Symbol): int32 {
	if (node.kind == NodeKind.Identifier && node.resolvedSym == sym) return 1;
	if (node.kind == NodeKind.ForOfStmt) return loopFreeReads((node.data as ForOfStmtData).forOfIterable, sym);
	if (isRoutineOrTestNode(node) || (isLoopKind(node.kind) && !isWrapper(node))) return 0;
	let n: int32 = 0;
	forEachChild(node, (child: Node): void => { n += loopFreeReads(child, sym); });
	return n;
}

function readOutsideLoops(node: Node, sym: Symbol): boolean {
	if (node.kind == NodeKind.Identifier && node.resolvedSym == sym) return true;
	if (node.kind == NodeKind.ForOfStmt && readOutsideLoops((node.data as ForOfStmtData).forOfIterable, sym)) return true;
	if (isRoutineOrTestNode(node) || (isLoopKind(node.kind) && !isWrapper(node))) return false;
	let found = false;
	forEachChild(node, (child: Node): void => {
		if (!found && readOutsideLoops(child, sym)) found = true;
	});
	return found;
}

function boundSource(arg: Node, source: InlineCall, out: Node[], st: InlineState, loc: SourceLocation): Node {
	const stored = storedRead(arg, st);
	if (stored != null) {
		if (stored.used) throw new Error("internal: a single-use iterator const was read twice");
		stored.used = true;
		return boundSource(stored.init, source, stored.prelude, st, stored.loc);
	}
	if (!isGenerator(source.decl)) return forwardedSource(source, out, st, loc);
	const fd = source.decl.data as FunctionDeclData;
	const params = source.decl.paramSyms!;
	const bound: Node[] = [];
	for (let i = 0; i < source.args.length; i += 1) {
		const a = source.args[i];
		const p = params[i];
		const inner = writesTo(fd.fnBody, p) ? null : chainSource(fd.fnBody, p, a, st);
		if ((isStableRead(a) && storedRead(a, st) == null) || placedArrow(a, p, fd.fnBody, st) != null) {
			bound.push(a);
		} else if (inner != null) {
			bound.push(boundSource(a, inner, out, st, loc));
		} else {
			const temp = freshOwnedSym(st.ctx, p.name, p.symbolType);
			const decl = makeVarDecl(temp.name, a, DeclKind.Const, loc);
			decl.resolvedSym = temp;
			decl.nodeType = p.symbolType;
			out.push(decl);
			bound.push(makeIdentResolved(temp, loc));
		}
	}
	const c = arg.data as CallExprData;
	const receiver = passesReceiver(arg);
	if (receiver) (c.callee.data as MemberExprData).object = bound[0];
	c.arguments = receiver ? bound.slice(1) : bound;
	return arg;
}

function readCount(node: Node, sym: Symbol): int32 {
	let n: int32 = node.kind == NodeKind.Identifier && node.resolvedSym == sym ? 1 : 0;
	forEachChild(node, (child: Node): void => { n += readCount(child, sym); });
	return n;
}

function freshLabel(ctx: TransformContext, prefix: string): string {
	ctx.tempCounter += 1;
	return `__${prefix}${ctx.tempCounter}`;
}

function holdsYield(node: Node): boolean {
	if (node.kind == NodeKind.YieldExpr) return true;
	if (isRoutineOrTestNode(node)) return false;
	let found = false;
	forEachChild(node, (child: Node): void => {
		if (!found && holdsYield(child)) found = true;
	});
	return found;
}

function mentions(node: Node, sym: Symbol): boolean {
	if (node.kind == NodeKind.Identifier && node.resolvedSym == sym) return true;
	let found = false;
	forEachChild(node, (child: Node): void => {
		if (!found && mentions(child, sym)) found = true;
	});
	return found;
}

function writesTo(node: Node, sym: Symbol): boolean {
	match (node.kind) {
		NodeKind.BinaryExpr => {
			const b = node.data as BinaryExprData;
			if (isAssignOp(b.operator) && mentions(b.left, sym)) return true;
		},
		NodeKind.UpdateExpr => {
			if (mentions((node.data as UpdateExprData).updateArg, sym)) return true;
		},
		NodeKind.HiddenAddr => {
			if (mentions((node.data as HiddenDerefData).expr, sym)) return true;
		},
		NodeKind.OutExpr => {
			if (mentions((node.data as OutExprData).outArg, sym)) return true;
		},
		_ => {},
	};
	let found = false;
	forEachChild(node, (child: Node): void => {
		if (!found && writesTo(child, sym)) found = true;
	});
	return found;
}

function isStableRead(arg: Node): boolean {
	const sym = arg.resolvedSym;
	if (arg.kind != NodeKind.Identifier || sym == null) return false;
	const local = sym.symbolKind == SymbolKind.Variable || sym.symbolKind == SymbolKind.Parameter;
	return local && !hasFlag(sym, SymbolFlag.Mutable) && !hasFlag(sym, SymbolFlag.ParamMutated)
		&& !hasFlag(sym, SymbolFlag.Global);
}


function freshLike(old: Symbol, ctx: TransformContext, unique: boolean): Symbol {
	ctx.tempCounter += 1;
	const name: string = unique ? `${old.name}__${ctx.tempCounter}` : old.name;
	const fresh = newLoweredSym(ctx, old.symbolKind, name, old.symbolType);
	fresh.symFlags = old.symFlags;
	fresh.state = old.state;
	fresh.location = old.location;
	return fresh;
}

export function cloneFresh(node: Node, renames: HashMap<Symbol, Symbol>, ctx: TransformContext, unique: boolean): Node {
	const copy = cloneNodeKeepSem(node);
	copyLabels(node, copy);
	const labels = new HashMap<string, string>();
	mintDeclared(copy, renames, labels, ctx, unique);
	applyRenames(copy, renames, labels);
	return copy;
}

function copyLabels(src: Node, dst: Node): void {
	match (src.kind) {
		NodeKind.DoWhileStmt => {
			const s = src.data as DoWhileStmtData;
			const t = dst.data as DoWhileStmtData;
			t.dwLabel = s.dwLabel;
			t.dwSwitchWrapper = s.dwSwitchWrapper;
		},
		NodeKind.WhileStmt => { (dst.data as WhileStmtData).unrollHint = (src.data as WhileStmtData).unrollHint; },
		NodeKind.ForStmt => {
			(dst.data as ForStmtData).forLabel = (src.data as ForStmtData).forLabel;
			(dst.data as ForStmtData).unrollHint = (src.data as ForStmtData).unrollHint;
		},
		NodeKind.ForOfStmt => {
			(dst.data as ForOfStmtData).forOfLabel = (src.data as ForOfStmtData).forOfLabel;
			(dst.data as ForOfStmtData).unrollHint = (src.data as ForOfStmtData).unrollHint;
		},
		NodeKind.ForInStmt => { (dst.data as ForInStmtData).forInLabel = (src.data as ForInStmtData).forInLabel; },
		_ => {},
	};
	const from: Node[] = [];
	const to: Node[] = [];
	forEachChild(src, (child: Node): void => { from.push(child); });
	forEachChild(dst, (child: Node): void => { to.push(child); });
	if (from.length != to.length) throw new Error(`internal: a copied node of kind ${src.kind} has ${to.length} children, the original ${from.length}`);
	for (let i = 0; i < from.length; i += 1) { copyLabels(from[i], to[i]); }
}

function loopLabelOf(node: Node): string {
	return match (node.kind) {
		NodeKind.WhileStmt => (node.data as WhileStmtData).whileLabel,
		NodeKind.DoWhileStmt => (node.data as DoWhileStmtData).dwLabel,
		NodeKind.ForStmt => (node.data as ForStmtData).forLabel,
		NodeKind.ForOfStmt => (node.data as ForOfStmtData).forOfLabel,
		NodeKind.ForInStmt => (node.data as ForInStmtData).forInLabel,
		_ => "",
	};
}

function setLoopLabel(node: Node, label: string): void {
	match (node.kind) {
		NodeKind.WhileStmt => { (node.data as WhileStmtData).whileLabel = label; },
		NodeKind.DoWhileStmt => { (node.data as DoWhileStmtData).dwLabel = label; },
		NodeKind.ForStmt => { (node.data as ForStmtData).forLabel = label; },
		NodeKind.ForOfStmt => { (node.data as ForOfStmtData).forOfLabel = label; },
		NodeKind.ForInStmt => { (node.data as ForInStmtData).forInLabel = label; },
		_ => {},
	};
}

function declaresSymbol(node: Node): boolean {
	return match (node.kind) {
		NodeKind.VariableDecl | NodeKind.ForOfStmt | NodeKind.ForInStmt => true,
		NodeKind.TryCatchStmt => (node.data as TryCatchStmtData).hasCatchClause,
		_ => false,
	};
}

function mintDeclared(node: Node, renames: HashMap<Symbol, Symbol>, labels: HashMap<string, string>, ctx: TransformContext, unique: boolean): void {
	const sym = node.resolvedSym;
	if (declaresSymbol(node) && sym != null && !renames.has(sym)) renames.set(sym, freshLike(sym, ctx, unique));
	if (node.paramSyms != null) {
		for (const p of node.paramSyms) {
			if (!renames.has(p)) renames.set(p, freshLike(p, ctx, unique));
		}
	}
	const label = loopLabelOf(node);
	if (label != "" && !labels.has(label)) labels.set(label, freshLabel(ctx, "il"));
	forEachChild(node, (child: Node): void => { mintDeclared(child, renames, labels, ctx, unique); });
}

function applyRenames(node: Node, renames: HashMap<Symbol, Symbol>, labels: HashMap<string, string>): void {
	const sym = node.resolvedSym;
	if (sym != null && renames.has(sym)) {
		const renamed = renames.get(sym)!;
		node.resolvedSym = renamed;
		renameNode(node, renamed.name);
	}
	const olds = node.paramSyms;
	if (olds != null) {
		const params: Symbol[] = [];
		for (let i: int32 = 0; i < olds.length; i += 1) {
			const p: Symbol = olds[i];
			const mapped = renames.get(p);
			const to: Symbol = mapped == null ? p : mapped;
			params.push(to);
			renameParam(node, i, to.name);
		}
		node.paramSyms = params;
	}
	const label = loopLabelOf(node);
	if (label != "" && labels.has(label)) setLoopLabel(node, labels.get(label)!);
	if (node.kind == NodeKind.BreakStmt) {
		const b = node.data as BreakStmtData;
		if (b.breakLabel != "" && labels.has(b.breakLabel)) b.breakLabel = labels.get(b.breakLabel)!;
	} else if (node.kind == NodeKind.ContinueStmt) {
		const c = node.data as ContinueStmtData;
		if (c.continueLabel != "" && labels.has(c.continueLabel)) c.continueLabel = labels.get(c.continueLabel)!;
	}
	forEachChild(node, (child: Node): void => { applyRenames(child, renames, labels); });
}

function renameNode(node: Node, name: string): void {
	match (node.kind) {
		NodeKind.Identifier => { (node.data as IdentifierData).name = name; },
		NodeKind.VariableDecl => { (node.data as VariableDeclData).declName = name; },
		NodeKind.TryCatchStmt => { (node.data as TryCatchStmtData).catchName = name; },
		NodeKind.ForOfStmt => { (node.data as ForOfStmtData).forOfBinding = name; },
		NodeKind.ForInStmt => { (node.data as ForInStmtData).forInBinding = name; },
		_ => {},
	};
}

function renameParam(node: Node, at: int32, name: string): void {
	match (node.kind) {
		NodeKind.ArrowFunction => { (node.data as ArrowFunctionData).arrowParams[at] = name; },
		NodeKind.FunctionExpr => { (node.data as FunctionExprData).funcExprParams[at] = name; },
		_ => {},
	};
}


function fuseYields(root: Node, d: ForOfStmtData, bindingSym: Symbol | null, plan: JumpPlan, ctx: TransformContext): Node {
	const loops: Node[] = [];
	collectYieldLoops(root, loops);
	const fused = replaceYields(root, d, bindingSym, plan, ctx);
	for (const loop of loops) {
		setUnrollHint(loop, loopExits(loop) > 1 && nodeCount(loop) <= UNROLL_NODE_LIMIT);
	}
	return fused;
}

function setUnrollHint(loop: Node, on: boolean): void {
	match (loop.kind) {
		NodeKind.WhileStmt => { (loop.data as WhileStmtData).unrollHint = on; },
		NodeKind.ForStmt => { (loop.data as ForStmtData).unrollHint = on; },
		NodeKind.ForOfStmt => { (loop.data as ForOfStmtData).unrollHint = on; },
		_ => {},
	};
}

function collectYieldLoops(node: Node, out: Node[]): void {
	if (isRoutineOrTestNode(node)) return;
	if (isLoopKind(node.kind) && !isWrapper(node) && holdsYield(node)) out.push(node);
	forEachChild(node, (child: Node): void => { collectYieldLoops(child, out); });
}

function loopExits(loop: Node): int32 {
	const own = loopLabelOf(loop);
	const inner = new HashSet<string>();
	let body: Node = loop;
	let conditional = true;
	match (loop.kind) {
		NodeKind.WhileStmt => {
			const w = loop.data as WhileStmtData;
			body = w.whileBody;
			conditional = !(w.whileCondition.kind == NodeKind.BooleanLiteral && (w.whileCondition.data as BooleanLiteralData).boolValue);
		},
		NodeKind.ForStmt => {
			const f = loop.data as ForStmtData;
			body = f.forBody;
			conditional = f.forCondition != null && !(f.forCondition.kind == NodeKind.BooleanLiteral && (f.forCondition.data as BooleanLiteralData).boolValue);
		},
		NodeKind.ForOfStmt => { body = (loop.data as ForOfStmtData).forOfBody; },
		NodeKind.DoWhileStmt => { body = (loop.data as DoWhileStmtData).doBody; },
		_ => {},
	};
	collectLoopLabels(body, inner);
	return (conditional ? 1 : 0) + jumpsOut(body, inner, own, false);
}

function collectLoopLabels(node: Node, out: HashSet<string>): void {
	if (isRoutineOrTestNode(node)) return;
	const label = loopLabelOf(node);
	if (label != "") out.add(label);
	forEachChild(node, (child: Node): void => { collectLoopLabels(child, out); });
}

function jumpsOut(node: Node, inner: HashSet<string>, own: string, nested: boolean): int32 {
	if (node.kind == NodeKind.ReturnStmt) return 1;
	if (node.kind == NodeKind.BreakStmt) {
		const label = (node.data as BreakStmtData).breakLabel;
		return (label == "" ? !nested : !inner.has(label)) ? 1 : 0;
	}
	if (node.kind == NodeKind.ContinueStmt) {
		const label = (node.data as ContinueStmtData).continueLabel;
		return label != "" && label != own && !inner.has(label) ? 1 : 0;
	}
	if (isRoutineOrTestNode(node)) return 0;
	const innerNested = nested || node.kind == NodeKind.SwitchStmt || (isLoopKind(node.kind) && !isWrapper(node));
	let count = 0;
	forEachChild(node, (child: Node): void => { count += jumpsOut(child, inner, own, innerNested); });
	return count;
}

function replaceYields(node: Node, d: ForOfStmtData, bindingSym: Symbol | null, plan: JumpPlan, ctx: TransformContext): Node {
	if (node == null) return node;
	if (node.kind == NodeKind.ExprStmt) {
		const e = (node.data as ExprStmtData).expr;
		if (e.kind == NodeKind.YieldExpr) {
			return consumerFor((e.data as YieldExprData).yieldArg, d, bindingSym, plan, ctx);
		}
	}
	if (node.kind == NodeKind.ReturnStmt) return returnAsBreak(node, null, plan.endLabel);
	if (isRoutineOrTestNode(node)) return node;
	mapChildren(node, (child: Node): Node => replaceYields(child, d, bindingSym, plan, ctx));
	return node;
}

function returnsAsBreaks(node: Node, result: Symbol | null, endLabel: string): Node {
	if (node == null) return node;
	if (node.kind == NodeKind.ReturnStmt) return returnAsBreak(node, result, endLabel);
	if (isRoutineOrTestNode(node)) return node;
	mapChildren(node, (child: Node): Node => returnsAsBreaks(child, result, endLabel));
	return node;
}

function returnAsBreak(node: Node, result: Symbol | null, endLabel: string): Node {
	const loc = node.location;
	const arg = (node.data as ReturnStmtData).argument;
	const leave = makeBreak(loc);
	(leave.data as BreakStmtData).breakLabel = endLabel;
	if (arg == null) return leave;
	const value = result != null ? makeAssign(makeIdentResolved(result, loc), arg, loc) : arg;
	return makeBlock([makeExprStmt(value, loc), leave], loc);
}

function consumerFor(value: Node, d: ForOfStmtData, bindingSym: Symbol | null, outer: JumpPlan, ctx: TransformContext): Node {
	const loc = value.location;
	const renames = new HashMap<Symbol, Symbol>();
	const stmts: Node[] = [];
	const kind = boolToDeclKind(d.forOfIsConst);
	const pattern = d.forOfPattern;
	const patKind = pattern != null ? pattern.kind : NodeKind.Identifier;
	const parts = patKind == NodeKind.ArrayPattern ? tupleParts(value, pattern) : null;
	if (parts != null) {
		const names = (pattern.data as ArrayPatternData).patternElements;
		for (let i = 0; i < parts.length; i++) {
			const old = names[i].resolvedSym!;
			const fresh = freshLike(old, ctx, false);
			renames.set(old, fresh);
			const bound = makeVarDecl((names[i].data as IdentifierData).name, parts[i], kind, loc);
			bound.resolvedSym = fresh;
			bound.nodeType = parts[i].nodeType;
			stmts.push(bound);
		}
	} else if (patKind == NodeKind.ArrayPattern || patKind == NodeKind.ObjectPattern) {
		const elem = freshTempSym(ctx, "elem", value.nodeType);
		const elemDecl = makeVarDecl(elem.name, value, DeclKind.Const, loc);
		elemDecl.resolvedSym = elem;
		stmts.push(elemDecl);
		const base = (): Node => makeIdentResolved(elem, loc);
		const bindings = patKind == NodeKind.ArrayPattern
			? expandArrayRet(pattern, base(), kind, loc, ctx)
			: expandObjectRet(pattern, base(), kind, loc, ctx);
		for (const b of bindings) {
			const old = b.resolvedSym;
			if (old != null && !renames.has(old)) {
				const fresh = freshLike(old, ctx, false);
				renames.set(old, fresh);
				b.resolvedSym = fresh;
			}
			stmts.push(b);
		}
	} else {
		const old = bindingSym != null ? bindingSym : freshOwnedSym(ctx, d.forOfBinding, value.nodeType);
		const fresh = freshLike(old, ctx, false);
		renames.set(old, fresh);
		const bound = makeVarDecl(d.forOfBinding, value, kind, loc);
		bound.resolvedSym = fresh;
		bound.nodeType = old.symbolType != null ? old.symbolType : value.nodeType;
		stmts.push(bound);
	}
	const plan: JumpPlan = { endLabel: outer.endLabel, contLabel: freshLabel(ctx, "el"), loopLabel: outer.loopLabel, contUsed: false };
	const body = retargetConsumer(cloneFresh(d.forOfBody, renames, ctx, false), plan, false, false);
	const rest = extractBodyStmts(body);
	stmts.push(plan.contUsed ? makeSwitchWrapper(rest, plan.contLabel, loc) : makeBlock(rest, loc));
	return makeBlock(stmts, loc);
}

function tupleParts(value: Node, pattern: Node): Node[] | null {
	let t = value.nodeType != null ? peelTransparentInstance(value.nodeType) : null;
	if (t != null && (t.kind == TypeKind.Ref || t.kind == TypeKind.Var) && t.typeReturn != null) t = t.typeReturn;
	if (value.kind != NodeKind.ArrayLiteral || t == null || (t.kind != TypeKind.Tuple && t.kind != TypeKind.Array)) return null;
	const parts = (value.data as ArrayLiteralData).elements;
	for (const part of parts) {
		if (part.kind == NodeKind.SpreadExpr) return null;
	}
	const p = pattern.data as ArrayPatternData;
	if (p.hasRestElement || p.patternElements.length != parts.length) return null;
	for (let i = 0; i < parts.length; i++) {
		const name = p.patternElements[i];
		if (name.kind != NodeKind.Identifier || name.resolvedSym == null || (name.data as IdentifierData).name == "_") return null;
		if (i < p.patternDefaults.length && p.patternDefaults[i] != null) return null;
		const field = destrPositionalElemType(value.nodeType, i as int32);
		if (field == null || parts[i].nodeType == null || !sameType(parts[i].nodeType!, field)) return null;
	}
	return parts;
}

function isWrapper(node: Node): boolean {
	return node.kind == NodeKind.DoWhileStmt && (node.data as DoWhileStmtData).dwSwitchWrapper;
}

function retargetConsumer(node: Node, plan: JumpPlan, inLoop: boolean, inSwitch: boolean): Node {
	if (node == null) return node;
	match (node.kind) {
		NodeKind.BreakStmt => {
			const b = node.data as BreakStmtData;
			const bare = b.breakLabel == "" && !inLoop && !inSwitch;
			if (bare || (plan.loopLabel != "" && b.breakLabel == plan.loopLabel)) b.breakLabel = plan.endLabel;
			return node;
		},
		NodeKind.ContinueStmt => {
			const c = node.data as ContinueStmtData;
			const bare = c.continueLabel == "" && !inLoop;
			if (bare || (plan.loopLabel != "" && c.continueLabel == plan.loopLabel)) {
				plan.contUsed = true;
				const leave = makeBreak(node.location);
				(leave.data as BreakStmtData).breakLabel = plan.contLabel;
				return leave;
			}
			return node;
		},
		_ => {},
	};
	if (isRoutineOrTestNode(node)) return node;
	const wrapper = isWrapper(node);
	const loop = isLoopKind(node.kind) && !wrapper;
	const switching = wrapper || node.kind == NodeKind.SwitchStmt;
	mapChildren(node, (child: Node): Node => retargetConsumer(child, plan, inLoop || loop, inSwitch || switching));
	return node;
}

export class CallInlining {
	reloadable: string[];
	leaves: HashMap<string, Node> = new HashMap<string, Node>();
	keepsCarriedBodies: boolean = false;   // a Raiser chunk carries instance, minted and generated bodies into other modules' chunks
	routines: HostRoutines | null;          // the host routine table the lowered code calls: a routine it serves keeps its call
	constructor(reloadable: string[], routines: HostRoutines | null) {
		this.reloadable = reloadable;
		this.routines = routines;
	}
}

const LEAF_NODE_LIMIT: int32 = 30;
const UNROLL_NODE_LIMIT: int32 = 120;

interface LeafState {
	instantiation: InstantiationState;
	inlining: CallInlining;
	stdPath: string;
	own: HashMap<Symbol, Node>;
	checked: HashSet<Symbol>;
	leafDecls: HashMap<Symbol, Node>;
	carried: boolean;
}

export function lowerCallInline(program: Node, inlining: CallInlining, instantiation: InstantiationState, stdPath: string): Node {
	const st: LeafState = { instantiation, inlining, stdPath, own: new HashMap<Symbol, Node>(), checked: new HashSet<Symbol>(), leafDecls: new HashMap<Symbol, Node>(), carried: false };
	collectRoutines(program, st.own);
	for (const sym of st.own.keys()) ownLeaf(sym, st);
	const result = inlineLeafCalls(program, st);
	for (const sym of st.leafDecls.keys()) {
		const key = offerKey(sym);
		if (key == null) continue;
		inlining.leaves.set(key, cloneNodeKeepSem(st.leafDecls.get(sym)!));
	}
	return result;
}

export function lowerLambdaLeafCalls(program: Node): Node {
	const leaves = new HashMap<Symbol, Node>();
	collectLambdaLeaves(program, leaves);
	return leaves.size == 0 ? program : walkNode(program, (n: Node): Node => {
		const inlined = n.kind == NodeKind.CallExpr ? inlinedLambdaCall(n, leaves) : null;
		return inlined != null ? inlined : n;
	});
}

function collectLambdaLeaves(node: Node, out: HashMap<Symbol, Node>): void {
	if (node.kind == NodeKind.VariableDecl && node.resolvedSym != null) {
		const d = node.data as VariableDeclData;
		const arrow = d.declKind == DeclKind.Const && d.initializer != null ? unconverted(d.initializer) : null;
		if (arrow != null && arrow.kind == NodeKind.ArrowFunction && lambdaLeafValue(arrow) != null) out.set(node.resolvedSym, arrow);
	}
	forEachChild(node, (child: Node): void => { collectLambdaLeaves(child, out); });
}

function unconverted(n: Node): Node {
	if (n.kind == NodeKind.HiddenStdConv || n.kind == NodeKind.HiddenSubConv) return unconverted((n.data as HiddenStdConvData).convExpr);
	return n;
}

function lambdaLeafValue(arrow: Node): Node | null {
	const d = arrow.data as ArrowFunctionData;
	if (arrow.paramSyms == null || d.arrowBody == null || d.arrowFlags != "") return null;
	for (const dflt of d.arrowDefaults) {
		if (dflt != null) return null;
	}
	let value: Node | null = d.arrowBody;
	if (d.arrowBody.kind == NodeKind.BlockStmt) {
		const stmts = extractBodyStmts(d.arrowBody);
		value = stmts.length == 1 && stmts[0].kind == NodeKind.ReturnStmt ? (stmts[0].data as ReturnStmtData).argument : null;
	}
	if (value == null || !isWordType(value.nodeType) || !pureOver(value, arrow.paramSyms!)) return null;
	return nodeCount(value) <= LEAF_NODE_LIMIT ? value : null;
}

function inlinedLambdaCall(call: Node, leaves: HashMap<Symbol, Node>): Node | null {
	const c = call.data as CallExprData;
	if (call.flags.has(NodeFlag.ExtCall) || c.callee.kind != NodeKind.Identifier || c.callee.resolvedSym == null) return null;
	const arrow = leaves.get(c.callee.resolvedSym!);
	return arrow == null ? null : leafCallValue(call, arrow, c.callee.resolvedSym!.name);
}

// The call of a leaf arrow as the arrow's value with its parameters replaced by the arguments, whether the arrow
// reached the call through a closure local or was placed at the call.
function leafCallValue(call: Node, arrow: Node, frameName: string): Node | null {
	const c = call.data as CallExprData;
	const value = lambdaLeafValue(arrow);
	if (value == null) return null;
	const params = arrow.paramSyms!;
	if (c.arguments.length < params.length || !sameType(value.nodeType, call.nodeType)) return null;
	for (let i = 0; i < c.arguments.length; i += 1) {
		const arg = c.arguments[i];
		if (i < params.length ? !passesAsIs(arg, params[i]) : !droppable(arg)) return null;
	}
	const copy = cloneNodeKeepSem(value);
	frameCopy(copy, new InlineFrame(frameName, null, call.location.line), new HashMap<InlineFrame, InlineFrame>());
	return substituteParams(copy, params, c.arguments.slice(0, params.length));
}

function collectRoutines(node: Node, out: HashMap<Symbol, Node>): void {
	if (node.kind == NodeKind.FunctionDecl && node.resolvedSym != null && (node.data as FunctionDeclData).fnBody != null) out.set(node.resolvedSym, node);
	forEachChild(node, (child: Node): void => { collectRoutines(child, out); });
}

function isCarriedBody(sym: Symbol | null): boolean {
	return sym != null && (sym.instantiatedFrom != null || hasFlag(sym, SymbolFlag.Anon) || hasFlag(sym, SymbolFlag.GeneratedOp));
}

function ownLeaf(sym: Symbol, st: LeafState): Node | null {
	if (st.leafDecls.has(sym)) return st.leafDecls.get(sym);
	if (st.checked.has(sym)) return null;
	st.checked.add(sym);
	const decl = st.own.get(sym)!;
	const fd = decl.data as FunctionDeclData;
	const outer = st.carried;
	st.carried = st.inlining.keepsCarriedBodies && isCarriedBody(sym);
	fd.fnBody = inlineLeafCalls(fd.fnBody, st);
	st.carried = outer;
	if (leafValue(decl, st) == null) return null;
	st.leafDecls.set(sym, decl);
	return decl;
}

function foreignLeaf(sym: Symbol, st: LeafState): Node | null {
	const origin = sym.instantiatedFrom != null ? sym.instantiatedFrom : sym;
	if (st.inlining.reloadable.includes(sym.modulePath) || st.inlining.reloadable.includes(origin.modulePath)) return null;
	const key = offerKey(sym);
	if (key == null) return null;
	recordBodyRead(sym.modulePath);
	return st.inlining.leaves.get(key);
}

function inlineLeafCalls(node: Node, st: LeafState): Node {
	if (node == null) return node;
	if (node.kind == NodeKind.FunctionDecl && node.resolvedSym != null && st.checked.has(node.resolvedSym)) return node;
	const outer = st.carried;
	if (st.inlining.keepsCarriedBodies && (node.kind == NodeKind.FunctionDecl || node.kind == NodeKind.ClassDecl) && isCarriedBody(node.resolvedSym)) st.carried = true;
	mapChildren(node, (child: Node): Node => inlineLeafCalls(child, st));
	st.carried = outer;
	if (node.kind != NodeKind.CallExpr) return node;
	const inlined = inlinedCall(node, st);
	return inlined != null ? inlined : node;
}

function inlinedCall(call: Node, st: LeafState): Node | null {
	const target = callTarget(st.instantiation, call);
	if (target == null || target.sym.symbolKind != SymbolKind.Function) return null;
	if (st.carried && st.inlining.reloadable.includes(target.sym.modulePath)) return null;
	const decl = st.own.has(target.sym) ? ownLeaf(target.sym, st) : foreignLeaf(target.sym, st);
	if (decl == null) return null;
	const fd = decl.data as FunctionDeclData;
	const params = decl.paramSyms!;
	const value = leafValue(decl, st);
	if (value == null || params.length != target.args.length || !sameType(value.nodeType, call.nodeType)) return null;
	for (let i = 0; i < params.length; i += 1) {
		if (!passesAsIs(target.args[i], params[i]) || takesHookedSink(st.instantiation, params[i])) return null;
	}
	const copy = cloneNodeKeepSem(value);
	frameCopy(copy, new InlineFrame(fd.fnName, null, call.location.line), new HashMap<InlineFrame, InlineFrame>());
	return substituteParams(copy, params, target.args);
}

// A sink parameter takes ownership, so its call copies or moves the argument and the callee destroys it: with a user hook on that type, an inlined call would drop those hooks.
function takesHookedSink(st: InstantiationState, param: Symbol): boolean {
	const t = param.symbolType;
	if (t == null) return false;
	if (t.kind == TypeKind.Sink) return t.typeReturn != null && declaresUserHook(st, t.typeReturn);
	return hasFlag(param, SymbolFlag.Sink) && declaresUserHook(st, t);
}

function leafValue(decl: Node, st: LeafState): Node | null {
	const sym = decl.resolvedSym!;
	const fd = decl.data as FunctionDeclData;
	if (decl.paramSyms == null || fd.fnBody == null) return null;
	if (fd.fnFlags.indexOf("async") >= 0 || fd.fnFlags.indexOf("generator") >= 0 || fd.fnFlags.indexOf("gen:") >= 0) return null;
	if (hasFlag(sym, SymbolFlag.NoInline) || hasFlag(sym, SymbolFlag.CompileTime) || hostBound(sym, st)) return null;
	if (sym.symbolType == null || !isWordType(sym.symbolType.typeReturn)) return null;
	const stmts = extractBodyStmts(fd.fnBody);
	if (stmts.length != 1 || stmts[0].kind != NodeKind.ReturnStmt) return null;
	const value = (stmts[0].data as ReturnStmtData).argument;
	if (value == null || !pureOver(value, decl.paramSyms)) return null;
	return hasFlag(sym, SymbolFlag.Inline) || nodeCount(value) <= LEAF_NODE_LIMIT ? value : null;
}

function hostBound(sym: Symbol, st: LeafState): boolean {
	const key = hostRoutineKey(sym, st.stdPath);
	return sym.nativeName != "" || hasFlag(sym, SymbolFlag.ImportC) || (key != "" && lookupHostIn(st.inlining.routines, key) != null);
}

function isWordType(t: Type | null): boolean {
	if (t == null) return false;
	return match (t.kind) {
		TypeKind.Int8 | TypeKind.Int16 | TypeKind.Int32 | TypeKind.Int64 | TypeKind.Uint8 | TypeKind.Uint16 | TypeKind.Uint32 | TypeKind.Uint64 => true,
		TypeKind.Float32 | TypeKind.Float64 | TypeKind.Number | TypeKind.Boolean | TypeKind.Char => true,
		_ => false,
	};
}

function pureOver(e: Node, params: Symbol[]): boolean {
	match (e.kind) {
		NodeKind.NumberLiteral | NodeKind.BooleanLiteral => { return isWordType(e.nodeType); },
		NodeKind.Identifier => { return e.resolvedSym != null && params.includes(e.resolvedSym); },
		NodeKind.BinaryExpr => {
			const b = e.data as BinaryExprData;
			return isWordType(e.nodeType) && !isAssignOp(b.operator) && !e.flags.has(NodeFlag.UserOp) && pureOver(b.left, params) && pureOver(b.right, params);
		},
		NodeKind.UnaryExpr => {
			const u = e.data as UnaryExprData;
			const op = u.unaryOp;
			return isWordType(e.nodeType) && (op == "-" || op == "+" || op == "!" || op == "~") && pureOver(u.operand, params);
		},
		NodeKind.ConditionalExpr => {
			const c = e.data as ConditionalExprData;
			return isWordType(e.nodeType) && pureOver(c.ternaryCondition, params) && pureOver(c.ternaryConsequent, params) && pureOver(c.ternaryAlternate, params);
		},
		NodeKind.TypeAssertion => {
			const checked = e.flags.has(NodeFlag.ObjCheck) || e.flags.has(NodeFlag.ConvCheck);
			return isWordType(e.nodeType) && !checked && pureOver((e.data as TypeAssertionData).asExpr, params);
		},
		NodeKind.HiddenStdConv | NodeKind.HiddenSubConv => {
			return isWordType(e.nodeType) && pureOver((e.data as HiddenStdConvData).convExpr, params);
		},
		NodeKind.MemberExpr => {
			const m = e.data as MemberExprData;
			const field = e.resolvedSym;
			if (m.isOptional || !isWordType(e.nodeType) || !declaresField(m.object.nodeType, m.property)) return false;
			if (field != null && (field.symbolKind != SymbolKind.Property || hasFlag(field, SymbolFlag.Static))) return false;
			return pureOver(m.object, params);
		},
		NodeKind.HiddenDeref => { return pureOver((e.data as HiddenDerefData).expr, params); },
		_ => { return false; },
	};
}

function declaresField(t: Type | null, name: string): boolean {
	let held = t;
	while (held != null && (held.kind == TypeKind.Ref || held.kind == TypeKind.Ptr || held.kind == TypeKind.Borrow || held.kind == TypeKind.Lent)) held = held.typeReturn;
	return held != null && held.kind == TypeKind.Struct && held.typeNames.includes(name);
}

function nodeCount(node: Node): int32 {
	let n: int32 = 1;
	forEachChild(node, (child: Node): void => { n += nodeCount(child); });
	return n;
}

function passesAsIs(arg: Node, param: Symbol): boolean {
	if (arg.kind == NodeKind.NumberLiteral || arg.kind == NodeKind.BooleanLiteral) return sameType(arg.nodeType, param.symbolType);
	if (isFloatOfLocal(arg)) return sameType(arg.nodeType, param.symbolType);
	return isLocalRead(arg) && sameType(arg.resolvedSym!.symbolType, param.symbolType) && sameType(arg.nodeType, param.symbolType);
}

function droppable(arg: Node): boolean {
	return arg.kind == NodeKind.Identifier || arg.kind == NodeKind.NumberLiteral || isFloatOfLocal(arg);
}

function isFloatOfLocal(conv: Node): boolean {
	let read: Node;
	if (conv.kind == NodeKind.HiddenStdConv) read = (conv.data as HiddenStdConvData).convExpr;
	else if (conv.kind == NodeKind.TypeAssertion && !conv.flags.has(NodeFlag.ObjCheck) && !conv.flags.has(NodeFlag.ConvCheck)) read = (conv.data as TypeAssertionData).asExpr;
	else return false;
	return isFloatRepr(conv.nodeType) && isLocalRead(read) && (isIntegerType(read.nodeType) || isFloatRepr(read.nodeType));
}

function isFloatRepr(t: Type | null): boolean {
	const r = peelToRepr(t);
	return r != null && (r.kind == TypeKind.Number || isFloatType(r));
}

function isLocalRead(arg: Node): boolean {
	const sym = arg.resolvedSym;
	if (arg.kind != NodeKind.Identifier || sym == null || hasFlag(sym, SymbolFlag.Global)) return false;
	return sym.symbolKind == SymbolKind.Variable || sym.symbolKind == SymbolKind.Parameter;
}

function substituteParams(node: Node, params: Symbol[], args: Node[]): Node {
	const at = node.kind == NodeKind.Identifier && node.resolvedSym != null ? params.indexOf(node.resolvedSym) : -1;
	if (at >= 0) return cloneNodeKeepSem(args[at]);
	mapChildren(node, (child: Node): Node => substituteParams(child, params, args));
	return node;
}

function frameCopy(node: Node, base: InlineFrame, rebased: HashMap<InlineFrame, InlineFrame>): void {
	node.inlineFrame = node.inlineFrame == null ? base : rebasedFrame(node.inlineFrame!, base, rebased);
	forEachChild(node, (child: Node): void => { frameCopy(child, base, rebased); });
}

function rebasedFrame(frame: InlineFrame, base: InlineFrame, rebased: HashMap<InlineFrame, InlineFrame>): InlineFrame {
	const known = rebased.get(frame);
	if (known != null) return known;
	const fresh = new InlineFrame(frame.name, frame.parent == null ? base : rebasedFrame(frame.parent!, base, rebased), frame.callLine);
	rebased.set(frame, fresh);
	return fresh;
}


function lowered(src: string): Node {
	const parsed = parseInput(src);
	if (!parsed.ok) throw new Error(parsed.error);
	checkProgram(parsed.value);
	return lowerIterInline(parsed.value, makeCtx());
}

function countKind(node: Node, kind: NodeKind): int32 {
	let n: int32 = node.kind == kind ? 1 : 0;
	forEachChild(node, (child: Node): void => { n += countKind(child, kind); });
	return n;
}

test "a consumer body that returns without a value is expanded in place" {
	const prog = lowered(chainSrc + "function f(): void { for (const x of count(3)) { if (x == 1) return; } }");
	const stmts = getStmts(prog);
	assert countKind(stmts[stmts.length - 1], NodeKind.ForOfStmt) == 0;
}

test "a generator consumed in place leaves no for-of and no yield in the consumer" {
	const prog = lowered("function* count(n: int32): Iterator<int32> { for (let i = 0; i < n; i++) { yield i; } }\nlet s = 0;\nfor (const x of count(5)) { s += x; }");
	const stmts = getStmts(prog);
	assert stmts[2].kind == NodeKind.BlockStmt;
	assert countKind(stmts[2], NodeKind.ForOfStmt) == 0;
	assert countKind(stmts[2], NodeKind.YieldExpr) == 0;
}

function stillForOf(src: string): boolean {
	const stmts = getStmts(lowered(src));
	return stmts[stmts.length - 1].kind == NodeKind.ForOfStmt;
}

test "an array literal yielded to a destructuring for-of binds its elements without building the array" {
	const prog = lowered("function* g(): Iterator<int32[]> { yield [1, 2]; }\nlet s = 0;\nfor (const [x, y] of g()) { s += x * y; }");
	const stmts = getStmts(prog);
	assert countKind(stmts[stmts.length - 1], NodeKind.ArrayLiteral) == 0;
}

test "an array literal yielded to a shorter pattern is still built and destructured" {
	const prog = lowered("function* g(): Iterator<int32[]> { yield [1, 2, 3]; }\nlet s = 0;\nfor (const [x, y] of g()) { s += x * y; }");
	const stmts = getStmts(prog);
	assert countKind(stmts[stmts.length - 1], NodeKind.ArrayLiteral) == 1;
}

test "a yield read as a value keeps the closure path" {
	assert stillForOf("function* g(): Iterator<int32> { const v = yield 1; }\nfor (const x of g()) { }");
}

test "yield* keeps the closure path" {
	assert stillForOf("function* h(): Iterator<int32> { yield 1; }\nfunction* g(): Iterator<int32> { yield* h(); }\nfor (const x of g()) { }");
}

test "a yield in a finally keeps the closure path" {
	assert stillForOf("function* g(): Iterator<int32> { try { yield 1; } finally { yield 2; } }\nfor (const x of g()) { }");
}

test "a yield inside a try with a catch keeps the closure path" {
	assert stillForOf("function* g(): Iterator<int32> { try { yield 1; } catch (e) { } }\nfor (const x of g()) { }");
}

test "a yield inside a try with only a finally is inlined" {
	assert !stillForOf("function* g(): Iterator<int32> { try { yield 1; } finally { } }\nfor (const x of g()) { }");
}

test "a generator that calls itself keeps the closure path" {
	assert stillForOf("function* g(n: int32): Iterator<int32> { for (const x of g(n)) { yield x; } }\nfor (const x of g(1)) { }");
}

test "a generator stored in a const that one for-of reads once is expanded at the read" {
	assert !stillForOf("function* g(): Iterator<int32> { yield 1; }\nconst it = g();\nfor (const x of it) { }");
	const prog = lowered("function* g(): Iterator<int32> { yield 1; }\nfunction f(c: boolean): void { const it = g(); if (c) { for (const x of it) { } } }");
	const stmts = getStmts(prog);
	assert countKind(stmts[stmts.length - 1], NodeKind.ForOfStmt) == 0;
}

test "a stored generator read twice, inside a loop, by a closure or through a let keeps the closure path" {
	assert stillForOf("function* g(): Iterator<int32> { yield 1; }\nconst it = g();\nfor (const x of it) { }\nfor (const y of it) { }");
	const looped = getStmts(lowered("function* g(): Iterator<int32> { yield 1; }\nconst it = g();\nfor (let k = 0; k < 2; k++) { for (const x of it) { } }"));
	assert countKind(looped[looped.length - 1], NodeKind.ForOfStmt) == 1;
	const closed = getStmts(lowered("function* g(): Iterator<int32> { yield 1; }\nconst it = g();\nconst f = (): void => { for (const x of it) { } };"));
	assert countKind(closed[closed.length - 1], NodeKind.ForOfStmt) == 1;
	assert stillForOf("function* g(): Iterator<int32> { yield 1; }\nlet it = g();\nfor (const x of it) { }");
}

const chainSrc = "function* count(n: int32): Iterator<int32> { for (let i = 0; i < n; i++) { yield i; } }\n";

test "a generator call passed as the source a generator iterates once is expanded in place too" {
	const prog = lowered(chainSrc + "function* doubled(it: Iterator<int32>): Iterator<int32> { for (const x of it) { yield x * 2; } }\nlet s = 0;\nfor (const y of doubled(count(3))) { s += y; }");
	const stmts = getStmts(prog);
	assert countKind(stmts[stmts.length - 1], NodeKind.ForOfStmt) == 0;
}

test "a generator passed as its own source is expanded at every level" {
	const prog = lowered(chainSrc + "function* doubled(it: Iterator<int32>): Iterator<int32> { for (const x of it) { yield x * 2; } }\nlet s = 0;\nfor (const y of doubled(doubled(doubled(count(3))))) { s += y; }");
	const stmts = getStmts(prog);
	assert countKind(stmts[stmts.length - 1], NodeKind.ForOfStmt) == 0;
}

test "a source read twice by the generator stays an iterator" {
	const prog = lowered(chainSrc + "function* firstThenRest(it: Iterator<int32>): Iterator<int32> { const f = it.next(); if (!f.done) yield f.value; for (const x of it) { yield x; } }\nfor (const y of firstThenRest(count(3))) { }");
	const stmts = getStmts(prog);
	assert countKind(stmts[stmts.length - 1], NodeKind.ForOfStmt) == 1;
}

test "a source the generator iterates inside a loop stays an iterator" {
	const prog = lowered(chainSrc + "function* again(it: Iterator<int32>): Iterator<int32> { for (let k = 0; k < 2; k++) { for (const x of it) { yield x; } } }\nfor (const y of again(count(3))) { }");
	const stmts = getStmts(prog);
	assert countKind(stmts[stmts.length - 1], NodeKind.ForOfStmt) == 1;
}

const sumSrc = chainSrc + "function total(it: Iterator<int32>): int32 { let t = 0; for (const x of it) { t += x; } return t; }\n";

function lastStmtCalls(src: string): int32 {
	const stmts = getStmts(lowered(src));
	return countKind(stmts[stmts.length - 1], NodeKind.CallExpr);
}

test "a consumer of a generator call declared with its result is expanded in place" {
	const stmts = getStmts(lowered(sumSrc + "function f(): int32 { const s = total(count(3)); return s; }"));
	const body = (stmts[stmts.length - 1].data as FunctionDeclData).fnBody;
	assert countKind(body, NodeKind.CallExpr) == 0;
	assert countKind(body, NodeKind.ForOfStmt) == 0;
}

test "a consumer of a generator call is expanded in place when returned or assigned" {
	assert lastStmtCalls(sumSrc + "function f(): int32 { return total(count(3)); }") == 0;
	assert lastStmtCalls(sumSrc + "function f(): int32 { let s = 0; s = total(count(3)); return s; }") == 0;
}

test "a consumer assigned with a compound operator is expanded in place" {
	assert lastStmtCalls(sumSrc + "function f(): int32 { let s = 1; s += total(count(3)); return s; }") == 0;
	assert lastStmtCalls(sumSrc + "function f(): int32 { let s = 1; s *= total(count(3)); return s; }") == 0;
}

test "a consumer under a cast as a statement is expanded in place and keeps its cast" {
	const stmts = getStmts(lowered(sumSrc + "function f(): void { total(count(3)) as int8; }"));
	const body = (stmts[stmts.length - 1].data as FunctionDeclData).fnBody;
	assert countKind(body, NodeKind.CallExpr) == 0;
	assert countKind(body, NodeKind.TypeAssertion) == 1;
}

test "a consumer of an iterator stored in a const read once is expanded in place" {
	assert lastStmtCalls(sumSrc + "function f(): int32 { const it = count(3); return total(it); }") == 0;
	assert lastStmtCalls(sumSrc + "function f(): int32 { const it = count(3); const s = total(it); return s; }") == 0;
	const doubled = "function* doubled(it: Iterator<int32>): Iterator<int32> { for (const x of it) { yield x * 2; } }\n";
	assert lastStmtCalls(sumSrc + doubled + "function f(): int32 { const a = count(3); const b = doubled(a); return total(b); }") == 0;
}

test "a consumer of an iterator stored in a const read twice stays a call" {
	assert lastStmtCalls(sumSrc + "function f(): int32 { const it = count(3); const a = total(it); return a + total(it); }") == 3;
}

test "a consumer call that is an operand of a larger expression is expanded before it" {
	const stmts = getStmts(lowered(sumSrc + "function f(): int32 { return 1 + total(count(3)); }"));
	const body = (stmts[stmts.length - 1].data as FunctionDeclData).fnBody;
	assert countKind(body, NodeKind.CallExpr) == 0;
	assert countKind(body, NodeKind.ForOfStmt) == 0;
}

test "a consumer call after an operand whose effect no temp holds stays a call" {
	assert lastStmtCalls(sumSrc + "function g(): int32 { return 1; }\nfunction f(c: boolean): int32 { return (c ? g() : 0) + total(count(3)); }") == 3;
}

const fwdSrc = chainSrc
	+ "function shut(it: Iterator<int32>): void { if (it.return != null) it.return(); }\n"
	+ "function* firstN(it: Iterator<int32>, n: int32): Iterator<int32> { for (const x of it) { yield x; } }\n";

function forOfsLeft(src: string): int32 {
	const stmts = getStmts(lowered(fwdSrc + src));
	return countKind(stmts[stmts.length - 1], NodeKind.ForOfStmt);
}

test "a forwarder that touches its source only on a throwing path is expanded down to its generator" {
	const fwd = "function firsts(it: Iterator<int32>, n: int32): Iterator<int32> { if (n < 0) { shut(it); throw new Error(\"neg\"); } return firstN(it, n); }\n";
	assert forOfsLeft(fwd + "for (const x of firsts(count(9), 3)) { }") == 0;
}

test "a forwarder that touches its source on the path it forwards keeps the source an iterator" {
	const fwd = "function firsts(it: Iterator<int32>, n: int32): Iterator<int32> { shut(it); return firstN(it, n); }\n";
	assert forOfsLeft(fwd + "for (const x of firsts(count(9), 3)) { }") == 1;
}

test "a forwarder that touches its source once on every path is expanded down to its generator" {
	const fwds: string[] = [
		"function firsts(it: Iterator<int32>, n: int32): Iterator<int32> { if (n < 0) { shut(it); throw new Error(\"neg\"); } else if (n > 99) { shut(it); throw new Error(\"big\"); } return firstN(it, n); }\n",
		"function firsts(it: Iterator<int32>, n: int32): Iterator<int32> { if (n < 0) { if (n < -5) { shut(it); throw new Error(\"far\"); } shut(it); throw new Error(\"neg\"); } return firstN(it, n); }\n",
		"function firsts(it: Iterator<int32>, n: int32): Iterator<int32> { { if (n < 0) { shut(it); throw new Error(\"neg\"); } } return firstN(it, n); }\n",
	];
	for (const fwd of fwds) assert forOfsLeft(fwd + "for (const x of firsts(count(9), 3)) { }") == 0, fwd;
}

test "a forwarder that touches its source twice on one path keeps the source an iterator" {
	const fwds: string[] = [
		"function firsts(it: Iterator<int32>, n: int32): Iterator<int32> { if (n > 5) { shut(it); } return firstN(it, n); }\n",
		"function firsts(it: Iterator<int32>, n: int32): Iterator<int32> { if (n < 0) { shut(it); } else { shut(it); } return firstN(it, n); }\n",
		"function firsts(it: Iterator<int32>, n: int32): Iterator<int32> { if (it.return != null && n < 0) { shut(it); throw new Error(\"neg\"); } return firstN(it, n); }\n",
	];
	for (const fwd of fwds) assert forOfsLeft(fwd + "for (const x of firsts(count(9), 3)) { }") == 1, fwd;
}

const staticSrc = sumSrc
	+ "struct Steps { }\n"
	+ "function* stepsLazy(n: int32): Iterator<int32> { for (let i = 0; i < n; i++) { yield i; } }\n"
	+ "function upTo(this typeof Steps, n: int32): Iterator<int32> { if (n < 0) { throw new Error(\"neg\"); } return stepsLazy(n); }\n"
	+ "function* evens(this typeof Steps, n: int32): Iterator<int32> { for (let i = 0; i < n; i += 2) { yield i; } }\n";

function staticForOfsLeft(src: string, js: boolean): int32 {
	const parsed = parseInput(staticSrc + src);
	if (!parsed.ok) throw new Error(parsed.error);
	if (js) checkProgramJs(parsed.value);
	else checkProgram(parsed.value);
	const stmts = getStmts(lowerIterInline(parsed.value, js ? makeJsCtx() : makeCtx()));
	return countKind(stmts[stmts.length - 1], NodeKind.ForOfStmt);
}

test "a for-of over a static extension generator or forwarder is expanded in place" {
	for (const js of [false, true]) {
		assert staticForOfsLeft("for (const x of Steps.evens(6)) { }", js) == 0;
		assert staticForOfsLeft("for (const x of Steps.upTo(3)) { }", js) == 0;
	}
}

test "a consumer of a static extension call is expanded in place" {
	assert lastStmtCalls(staticSrc + "function f(): int32 { return total(Steps.upTo(3)); }") == 0;
	assert lastStmtCalls(staticSrc + "function f(): int32 { const s = total(Steps.evens(6)); return s; }") == 0;
}

test "two expansions of one generator declare disjoint symbols" {
	const prog = lowered("function* g(): Iterator<int32> { const k = 1; yield k; }\nfor (const a of g()) { }\nfor (const b of g()) { }");
	const stmts = getStmts(prog);
	const first = declaredSyms(stmts[1]);
	const second = declaredSyms(stmts[2]);
	assert first.length > 0 && first.length == second.length;
	for (let a = 0; a < first.length; a++) {
		for (let b = 0; b < second.length; b++) { assert first[a] != second[b]; }
	}
}

function declaredSyms(node: Node): Symbol[] {
	const out: Symbol[] = [];
	collectDeclared(node, out);
	return out;
}

function collectDeclared(node: Node, out: Symbol[]): void {
	if (node.kind == NodeKind.VariableDecl && node.resolvedSym != null) out.push(node.resolvedSym);
	forEachChild(node, (child: Node): void => { collectDeclared(child, out); });
}

test "a consumer break leaves the whole expansion by label" {
	const prog = lowered("function* g(): Iterator<int32> { yield 1; yield 2; }\nfor (const x of g()) { if (x == 1) break; }");
	const block = getStmts(prog)[1];
	const wrapper = ((block.data as BlockStmtData).statements)[0];
	assert wrapper.kind == NodeKind.DoWhileStmt;
	assert findBreakLabel(wrapper) == (wrapper.data as DoWhileStmtData).dwLabel;
}

function findBreakLabel(node: Node): string {
	if (node.kind == NodeKind.BreakStmt) return (node.data as BreakStmtData).breakLabel;
	let found = "";
	forEachChild(node, (child: Node): void => {
		if (found == "") found = findBreakLabel(child);
	});
	return found;
}

test "a copy keeps the label of every loop kind it duplicates" {
	const prog = lowered("function* g(): Iterator<int32> { for (let i = 0; i < 2; i++) { if (i == 0) continue; yield i; } }\nfor (const a of g()) { }\nfor (const b of g()) { }");
	const stmts = getStmts(prog);
	assert loopLabels(stmts[1]).length == loopLabels(stmts[2]).length;
	const left = loopLabels(stmts[1]);
	const right = loopLabels(stmts[2]);
	for (let a = 0; a < left.length; a++) {
		for (let b = 0; b < right.length; b++) { assert left[a] != right[b]; }
	}
}

function loopLabels(node: Node): string[] {
	const out: string[] = [];
	collectLoopLabels(node, out);
	return out;
}

function collectLoopLabels(node: Node, out: string[]): void {
	const label = loopLabelOf(node);
	if (label != "") out.push(label);
	forEachChild(node, (child: Node): void => { collectLoopLabels(child, out); });
}

function namesIn(node: Node, out: string[]): void {
	if (node.kind == NodeKind.Identifier) out.push((node.data as IdentifierData).name);
	if (node.kind == NodeKind.VariableDecl) out.push((node.data as VariableDeclData).declName);
	forEachChild(node, (child: Node): void => { namesIn(child, out); });
}

test "on the JS backend the copy names its parameter and locals apart from the original" {
	const parsed = parseInput("function* g(n: int32): Iterator<int32> { for (let i = 0; i < n; i++) { yield i; } }\nfor (const a of g(2)) { }");
	if (!parsed.ok) throw new Error(parsed.error);
	checkProgramJs(parsed.value);
	const stmts = getStmts(lowerIterInline(parsed.value, makeJsCtx()));
	const names: string[] = [];
	namesIn(stmts[1], names);
	assert names.length > 0;
	let clashes = 0;
	for (let k = 0; k < names.length; k++) {
		if (names[k] == "n" || names[k] == "i") clashes += 1;
	}
	assert clashes == 0;
}
