// C Codegen — Expression Emission
//
// genExpr returns a C code snippet string for any expression node.
// genExprToLoc fills a CLoc dest (for statement-level assignment).
//
// Follows standard reference implementation pattern for destination carriers.
// MetaScript value-type interfaces (CLoc passed by value → use return).

import { Node, NodeKind, NodeFlag, NumberLiteralData, SizeofExprData, StringLiteralData, BooleanLiteralData, IdentifierData, BinaryExprData, UnaryExprData, MemberExprData, ArrayAccessData, ConditionalExprData, TypeAssertionData, CallExprData, ObjectLiteralData, ArrayLiteralData, UpdateExprData, BigIntLiteralData, NewExprData, MoveExprData, OutExprData, SpreadExprData, ExprStmtData, HiddenStdConvData, ClassDeclData, PropertyDeclData, VariableDeclData, DeclKind, Type, TypeKind, Symbol, SymbolKind, ProgramData, BuiltinKind } from "../../ast/node";
import { readonlyDataConstBinding } from "../../checker/constFold";
import { duVariantIndexOfType } from "../../checker/compat";
import { ctorNameIndex } from "../../checker/ctorRoutine";
import { isPlainFunctionPointer, skipModifier, isNumberLiteralSet, isUnknownType, unionMemberDisplay, peelTransparentInstance, typeofTagOf, isIntegerType, isFloatType, isNumeric, isMaybeType, unwrapPointerLikeForVariant, getProperty, findUnionVariant, isDiscriminatedUnion, findVariantByFieldNameUnprofiled, variantKeyMember, findVariantByBooleanDiscriminant, findVariantByStringDiscriminant, findSharedEnumDiscriminant, findSharedUnitDiscriminant, numberLiteralBase, getDiscriminantName, isStringLike, isTagCarriedUnion, awaitedType, unwrapRefNullUnion, unwrapVarargs, peelToStructOrUnion, hasAsgnFlag, inlineVariantStruct, createFunction, findFieldInVariant, typeDisplayNameUnprofiled, booleanLiteralValue, unwrapRefBase, isAtomicRef, isUnresolvedType, storesNothing, matchUnionBehindInstance, fieldTypeView } from "../../checker/types";
import { SymbolFlag, hasFlag, isTypeSymbol } from "../../checker/symbol";
import {
	CGen, CProc, CLoc, CLocKind, CStorageLoc, CSection, rdLoc, addLine, sec,
	pStmts, getTemp, nameSetHas, nameSetAdd, emitStmtsLine, internString,
	emitProcLocalsLine, lookupLocalName, lookupLocalSymName, typeCacheGet, addCGenError, addUnloweredError,
	isIndirectRef,
} from "./context";
import { mangle, paramCName, classInitCName, mangledTypeName, mangleFieldName, mangledFunctionName, mangledGlobalName, isModuleGlobalVar, isExportedStaticConst, exportedConstArrayType, threadStorageOf, resolveOverloadWinner, overloadAt, safeName, staticFieldCName, referenceName } from "./names";
import { getTypeDesc, globalDeclaration, hasNoRuntimeRepr, isNrvoReturnType, getCalleeReturnType, getCalleeFuncType, isPointerType, isNilableValueType, annotationToC, genClHalfCast, genClFullCast, genClHalfCastNrvo, genClFullCastNrvo, shouldIndirectParam, isOpenArrayParam, returnsBorrow, borrowIsPointer, ccgIntroducedPtr, typeInfoRef, ensureForwardDecl, ensureRefArrayCellTypeInfo, ensureArcCellTypeInfo, valueCustodyRef, getArrayContentType, ensurePromiseAllInstance, ensurePromiseFirstInstance, ensureFutureThenBoxedInstance, typeKey, ensureDrcProto, procHeader, zeroInit, typeKeyIn, mayCarryForeignAlignment, cellNeedsAlignment, typeInfoSubject } from "./types";
import { formatCNumber, formatCNumberLit, cBoolLiteral, cNullLiteral, msStringPoolRef, cStringByteLen } from "./literals";
import { int64ToDecimal, parseIntegerLiteral, findChar } from "../../utils/string";
import { ensureCrossModuleProto, copiesInline, declareClassInit } from "./forward";
import { createAliveSet, CEmissionFacts, useHeader, createCGen, createProc, sec, CSection, readProcStmts, raiseTarget } from "./context";
import { inferredCallRaises, statementCanRaise } from "../../checker/raises";
import { GcMode, CheckerContext } from "../../checker/context";
import { monoBaseName } from "../../monomorphize/registry";
import { isRuntimeProcSym } from "../../transform/util";

// Every class carries a `<Class>_init(this)` — ctorLower synthesizes one when
// the source has no constructor — so field defaults and the parent chain run
// in one place instead of being re-emitted at each `new` site.

function isSolanaReadonlyDataConst(g: CGen, idSym: Readonly<Symbol | null>): boolean {
	if (isExportedStaticConst(idSym)) return true;
	if (g.checkerCtx == null || g.checkerCtx.targetOs != "solana") return false;
	if (idSym == null) return false;
	const decl = idSym.declNode;
	if (decl == null || decl.kind != NodeKind.VariableDecl) return false;
	if (decl.resolvedSym != idSym) return false;
	const vd = decl.data as VariableDeclData;
	return vd.declKind == DeclKind.Const && readonlyDataConstBinding(decl);
}

function classHasInitFn(innerType: Readonly<Type>): boolean {
	if (innerType == null) return false;
	let t: Readonly<Type | null> = innerType;
	if (innerType.kind == TypeKind.GenericInstance) {
		const base = innerType.typeExtra;
		t = base != null ? unwrapRefBase(base) : null;
	}
	if (t == null || t.sym == null) return false;
	const decl = t.sym.declNode;
	return decl != null && decl.kind == NodeKind.ClassDecl;
}

function ctorImplementation(routine: Readonly<Symbol | null>, owner: Readonly<Symbol | null>): Readonly<Symbol | null> {
	if (routine == null || !hasFlag(routine, SymbolFlag.OverloadSig)) return routine;
	return owner != null ? owner.ctorRoutine : null;
}

function emitClassInitCall(g: CGen, p: CProc, cName: string, tmp: string): void {
	const initName = classInitCName(cName);
	const protoKey = "proto:" + initName;
	if (!nameSetHas(g.declaredProcs, protoKey)) {
		nameSetAdd(g.declaredProcs, protoKey);
		addLine(sec(g, CSection.ProcHeaders), `void ${initName}(${cName}* this);`);
	}
	emitStmtsLine(p, `${initName}(${tmp});`);
}

// Strip Sink/Lent ownership modifiers — codegen treats them as transparent wrappers.
function resolveSinkLent(t: Type | null): Type | null;
function resolveSinkLent(t: Readonly<Type | null>): Readonly<Type | null>;
function resolveSinkLent(t: Readonly<Type | null>): Readonly<Type | null> {
	if (t == null) return null;
	if (t.kind == TypeKind.Sink || t.kind == TypeKind.Lent) {
		return t.typeReturn;
	}
	return t;
}

function variantSlotAccess(u: Readonly<Type>, vi: number): string {
	return inlineVariantStruct(u.typeChildren[vi]) != null ? "." : "->";
}

function strLitPayload(t: Type): Type | null;
function strLitPayload(t: Readonly<Type>): Readonly<Type | null>;
function strLitPayload(t: Readonly<Type>): Readonly<Type | null> {
	return isMaybeType(t) && t.typeReturn != null ? strLitOrNull(t.typeReturn) : strLitOrNull(t);
}

function strLitOrNull(payload: Readonly<Type>): Readonly<Type | null> {
	return payload.kind != TypeKind.String && isStringLike(payload) ? payload : null;
}

function variantFailArgs(g: CGen, u: Readonly<Type>, slot: int32): string {
	const labels: string[] = [];
	for (const m of u.typeChildren) labels.push(unionMemberDisplay(m));
	const unionName = u.sym != null && u.sym.name != "" ? u.sym.name : labels.join(" | ");
	const head = `member '${slot < labels.length ? labels[slot] : "?"}' is not accessible for type '${unionName}' using '`;
	const joined = labels.join("|");
	return `${msStringPoolRef(internString(g.stringPool, head), cStringByteLen(head))}, ${msStringPoolRef(internString(g.stringPool, joined), cStringByteLen(joined))}`;
}

function litSetPayload(t: Readonly<Type>): Readonly<Type | null> {
	return strLitPayload(maybePayload(t)) ?? (isNumberLiteralSet(maybePayload(t)) ? maybePayload(t) : null);
}

function maybePayload(t: Readonly<Type>): Readonly<Type> {
	return isMaybeType(t) && t.typeReturn != null ? t.typeReturn : t;
}

function litSourceFits(from: Readonly<Type>, set: Readonly<Type>): boolean {
	return isStringLike(set) ? isStringLike(from) : isNumeric(from) || isNumberLiteralSet(from);
}

function litConvCall(g: CGen, value: string, set: Readonly<Type>): string {
	if (isStringLike(set)) return `msStrLitConv(${value}, ${strLitConvArgs(g, set)})`;
	const values: string[] = [];
	if (set.kind == TypeKind.NumberLiteral) values.push(set.typeName);
	else for (const m of set.typeChildren) values.push(m.typeName);
	const name = set.sym != null && set.sym.name != "" ? set.sym.name : typeDisplayNameUnprofiled(set);
	return `((${getTypeDesc(g, set)})msNumLitConv((double)(${value}), (const double[]){${values.join(", ")}}, ${values.length}, ${msStringPoolRef(internString(g.stringPool, name), cStringByteLen(name))}))`;
}

function strLitConvArgs(g: CGen, set: Readonly<Type>): string {
	let members = "";
	if (set.kind == TypeKind.StringLiteral) members = `${set.typeName.byteLength}:${set.typeName}`;
	else for (const lit of set.typeChildren) members += `${lit.typeName.byteLength}:${lit.typeName}`;
	const name = set.sym != null && set.sym.name != "" ? set.sym.name : typeDisplayNameUnprofiled(set);
	return `${msStringPoolRef(internString(g.stringPool, members), cStringByteLen(members))}, ${msStringPoolRef(internString(g.stringPool, name), cStringByteLen(name))}`;
}

function literalDiscriminantOf(u: Readonly<Type>): string {
	if (isDiscriminatedUnion(u)) {
		const dt = u.typeExtra;
		return dt != null && (dt.kind == TypeKind.Boolean || dt.kind == TypeKind.String) ? getDiscriminantName(u) : "";
	}
	const unitDisc = findSharedUnitDiscriminant(u);
	return unitDisc != "" ? unitDisc : findSharedEnumDiscriminant(u);
}

function unstoredLiteral(g: CGen, object: Readonly<Node>, property: string): string {
	const owner = object.nodeType != null ? peelToStructOrUnion(object.nodeType) : null;
	if (owner == null || owner.kind != TypeKind.Struct) return "";
	const ft = fieldTypeView(owner, property);
	if (!storesNothing(owner, ft)) return "";
	if (ft.kind == TypeKind.BooleanLiteral) return cBoolLiteral(booleanLiteralValue(ft));
	if (ft.kind != TypeKind.EnumLiteral) return "";
	const enumT = ft.typeReturn;
	const member = enumT != null && ft.typeNames.length > 0 ? variantKeyMember(enumT, ft.typeNames[0]) : -1;
	if (enumT == null || member < 0) throw new Error(`internal: unstored enum literal '${property}' of '${typeDisplayNameUnprofiled(owner)}' names no member of its enum`);
	return `${getTypeDesc(g, enumT)}_${mangle(enumT.typeNames[member])}`;
}

function cNumberLiteral(g: CGen, lt: Readonly<Type>): string {
	return `((${getTypeDesc(g, numberLiteralBase(lt))})${lt.typeName})`;
}

function discriminantFromTag(g: CGen, p: CProc, node: Readonly<Node>, u: Readonly<Type>, disc: string, tagRead: string): string {
	const lits: string[] = [];
	for (let vi = 0; vi < u.typeChildren.length; vi += 1) {
		const lt = findFieldInVariant(u.typeChildren[vi], disc);
		const enumMember = lt != null && lt.kind == TypeKind.EnumLiteral && lt.typeReturn != null && lt.typeNames.length > 0 ? variantKeyMember(lt.typeReturn, lt.typeNames[0]) : -1;
		if (lt == null || (lt.kind != TypeKind.StringLiteral && lt.kind != TypeKind.BooleanLiteral && lt.kind != TypeKind.NumberLiteral && enumMember < 0)) {
			addCGenError(g, `internal: discriminant '${disc}' has no literal on variant ${vi} of '${typeDisplayNameUnprofiled(u)}' at ${node.location.line}:${node.location.column}`, node.location.line, node.location.column);
			return tagRead;
		}
		if (enumMember >= 0) {
			lits.push(`${getTypeDesc(g, lt.typeReturn)}_${mangle(lt.typeReturn.typeNames[enumMember])}`);
		} else {
			lits.push(lt.kind == TypeKind.BooleanLiteral ? cBoolLiteral(booleanLiteralValue(lt)) : lt.kind == TypeKind.NumberLiteral ? cNumberLiteral(g, lt) : typeofStr(g, lt.typeName));
		}
	}
	return tagToLiteral(p, lits, tagRead);
}


function enumTagMembers(g: CGen, node: Readonly<Node>, u: Readonly<Type>): string[] {
	const enumT = u.typeExtra;
	const members: string[] = [];
	if (enumT == null || enumT.kind != TypeKind.Enum) return members;
	let identity = true;
	for (let vi = 0; vi < u.typeChildren.length; vi += 1) {
		const key = vi + 1 < u.typeNames.length ? u.typeNames[vi + 1] : "";
		const mi = variantKeyMember(enumT, key);
		if (mi < 0) {
			addCGenError(g, `internal: variant ${vi} of '${typeDisplayNameUnprofiled(u)}' has no member of enum '${enumT.typeName}' (key '${key}') at ${node.location.line}:${node.location.column}`, node.location.line, node.location.column);
			return [];
		}
		const mt = enumT.typeChildren != null && mi < enumT.typeChildren.length ? enumT.typeChildren[mi] : null;
		const value = mt != null ? mt.typeValue : mi;
		if (value != vi) identity = false;
		members.push(`${getTypeDesc(g, enumT)}_${mangle(enumT.typeNames[mi])}`);
	}
	return identity ? [] : members;
}

function enumDiscriminantFromTag(g: CGen, p: CProc, node: Readonly<Node>, u: Readonly<Type>, tagRead: string): string {
	const members = enumTagMembers(g, node, u);
	return members.length == 0 ? tagRead : tagToLiteral(p, members, tagRead);
}

function tagToLiteral(p: CProc, lits: string[], tagRead: string): string {
	let tag = tagRead;
	let prefix = "";
	if (lits.length > 2) {
		p.labels += 1;
		tag = `_disc${p.labels}_`;
		emitProcLocalsLine(p, `int32_t ${tag};`);
		prefix = `${tag} = ${tagRead}, `;
	}
	let out = lits[lits.length - 1];
	for (let vi = lits.length - 2; vi >= 0; vi -= 1) out = `${tag} == ${vi} ? ${lits[vi]} : ${out}`;
	return `(${prefix}${out})`;
}

// Declared (un-narrowed) union of a member-access object: walk HiddenDeref to the
// underlying reference and read its symbol's declared type. The object's own
// nodeType may be flow-narrowed (variant struct / sub-union) — the declared union
// is the authoritative v<N> index space for tagged-union routing.
function duDeclaredUnionOfObject(objNode: Readonly<Node | null>): Readonly<Type | null> {
	if (objNode != null && objNode.kind == NodeKind.HiddenDeref) return duDeclaredUnionOfObject((objNode.data as ExprStmtData).expr);
	if (objNode == null || objNode.resolvedSym == null) return null;
	if (objNode.kind != NodeKind.Identifier && objNode.kind != NodeKind.MemberExpr) return null;
	return realDiscriminatedUnionOrNull(peelToStructOrUnion(refBaseType(objNode.resolvedSym.symbolType)));
}

function refBaseType(t: Readonly<Type | null>): Readonly<Type | null> {
	return t != null && t.kind == TypeKind.Ref && t.typeReturn != null ? refBaseType(t.typeReturn) : t;
}

function realDiscriminatedUnionOrNull(t: Readonly<Type | null>): Readonly<Type | null> {
	return t == null || t.kind != TypeKind.Union || !isRealDiscriminatedUnion(t) ? null : t;
}

// True if the Union should be lowered to a tagged union in C (`{_tag, v0, v1, ...}`)
// rather than collapsed into a single carrier type. We exclude:
//   - `T | null` — bare `T*` pointer (handled by `unwrapRefNullUnion`)
//   - All-pointer unions where every variant resolves to the same inner struct
//     (no discriminator) — these are not user-authored DUs but accidental shapes
//     created by flow narrowing or join points where two pointers to the same
//     class converge.
//
// We accept a Union as "real" when ANY of these hold:
//   1. Stamped DU metadata (`typeNames[0]` + `typeExtra` from match-type).
//   2. Shared string-literal or boolean-literal discriminator across variants
//      — TS-style `{ kind: "a" } | { kind: "b" }`, `{ ok: true } | { ok: false }`.
//   3. At least one variant is a non-pointer (Struct/anonymous record) —
//      covers `NodeData`-style structural unions.
//   4. Variants resolve to DISTINCT inner struct names — covers TS-style
//      `Circle | Square` where each variant is `Ref<distinctClass>`.
function isRealDiscriminatedUnion(t: Readonly<Type>): boolean {
	if (t == null || t.kind != TypeKind.Union) return false;
	if (t.typeChildren == null || t.typeChildren.length == 0) return false;
	if (unwrapRefNullUnion(t) != null) return false;
	if (isDiscriminatedUnion(t)) return true;
	if (findSharedUnitDiscriminant(t) != "") return true;
	// Distinctness check: walk variants, peel pointer wrappers, collect inner
	// struct names. Real DUs (Shape = Circle | Square, NodeData = { ... } | { ... })
	// have either non-pointer variants OR distinct named structs. Accidental
	// shapes like `Union(Ref<Type>, Ref<Type>)` collapse to one entry.
	const seenNames: string[] = [];
	let hasNonPointerVariant = false;
	for (let i = 0; i < t.typeChildren.length; i += 1) {
		let v = t.typeChildren[i];
		if (v == null) continue;
		if ((v.kind == TypeKind.Ref || v.kind == TypeKind.Ptr) && v.typeReturn != null) {
			v = v.typeReturn;
		} else if (v.kind != TypeKind.Null) {
			hasNonPointerVariant = true;
		}
		if (v.kind == TypeKind.Null) continue;
		const name = v.typeName != "" ? v.typeName : "$anon$" + i.toString();
		let alreadySeen = false;
		for (const sn of seenNames) {
			if (sn == name) { alreadySeen = true; break; }
		}
		if (!alreadySeen) seenNames.push(name);
	}
	if (hasNonPointerVariant) return true;
	return seenNames.length >= 2;
}

// Variant struct C name. Single source of truth: typeCache.
//
// typeCache reflects what was (or will be) emitted in the current compilation
// unit. Three writers populate it before variantStructCName is consulted:
//   - genUnionType Phase 1a: cache.set(variantKey, positional `<Union>_v<N>`)
//     when no prior entry exists. Phase 1b emits matching typedef.
//   - genUnionType Phase 1a structural sharing: if cache already holds a
//     prior canonical name (e.g. variant shared with another Union instance,
//     or the variant interface was emitted standalone via genObjectType),
//     Phase 1a reuses that name and Phase 1b skips re-emission.
//   - genObjectType (imported branch): cache.set(key, t.typeName) +
//     useImportedTypeHeader includes the source module's header.
//
// Bypassing the cache (returning raw `mangle(v.typeName)` for named variants)
// leaks the source-level interface name when the typedef lives only in
// another compilation unit — caller emits `NativeBuild _lit_` but the
// importing .c file never receives that typedef. Caught by the discriminated-
// union cross-file probe (consumer importing `BuildTarget` from types.ms).
function variantStructCName(g: CGen, unionType: Readonly<Type>, varIdx: number, unionName: string): string {
	if (unionType.typeChildren != null && varIdx < unionType.typeChildren.length) {
		let v = unionType.typeChildren[varIdx];
		if (v != null && (v.kind == TypeKind.Ref || v.kind == TypeKind.Ptr) && v.typeReturn != null) {
			v = v.typeReturn;
		}
		if (v != null && v.kind == TypeKind.Struct) {
			const cached = typeCacheGet(g.typeCache, typeKeyIn(g.emissionFacts.moduleNameRoots!, v));
			if (cached != "") return cached;
		}
	}
	return `${unionName}_v${varIdx}`;}

// A type a C header may have over-aligned takes the entry that places the payload on `_Alignof`; the C
// compiler folds that to the plain allocation for a type of ordinary alignment.
function alignedAllocFn(fn: string): string {
	if (fn == "msAllocTyped" || fn == "msAllocTypedUninit") return "msAllocTypedAligned";
	if (fn == "msAllocArc") return "msAllocArcAligned";
	throw new Error(`internal: allocation entry ${fn} has no aligned variant`);
}

function genAllocCall(g: CGen, cType: string, infoType: Readonly<Type | null>, fn: string): string {
	if (cellNeedsAlignment(typeInfoSubject(infoType))) return `(${cType}*)${alignedAllocFn(fn)}(sizeof(${cType}), ${typeInfoRef(g, infoType)}, _Alignof(${cType}))`;
	return `(${cType}*)${fn}(sizeof(${cType}), ${typeInfoRef(g, infoType)})`;
}

// Safe default — header + payload zero-initialised. Matches Nim nimNewObj.
function genAllocTyped(g: CGen, cType: string, infoType: Readonly<Type | null>): string {
	return genAllocCall(g, cType, infoType, "msAllocTyped");
}

// Uninit opt-in: payload stays dirty. Emit ONLY at sites that provably write
// every payload byte before the next read (e.g. new T(args) with
// args.length === typeNames.length). Mirrors Nim nimNewObjUninit.
function genAllocTypedUninit(g: CGen, cType: string, infoType: Readonly<Type | null>): string {
	return genAllocCall(g, cType, infoType, "msAllocTypedUninit");
}

// Pick safe alloc vs Uninit. Uninit requires both: (1) caller already proved
// every field is written before the next read, (2) no inherited fields —
// typeExtra !== null means the class inherits, and inherited fields are NOT
// in typeNames so coverage can't be proved. Default to safe on any doubt.
function pickAllocExpr(g: CGen, cType: string, innerType: Readonly<Type | null>, argsCoverAllFields: boolean): string {
	const hasBase = innerType != null && innerType.typeExtra != null;
	const safeUninit = !hasBase && argsCoverAllFields;
	return safeUninit ? genAllocTypedUninit(g, cType, innerType) : genAllocTyped(g, cType, innerType);
}

// ===== Reference: argument passing for introduced pointers =====
// Wraps arg for pointer introduction params at call sites.
// Reference: initLocExpr → addAddrLoc patterns.
//
// addrLoc: if NOT indirect → &(snippet); if indirect → snippet (already a pointer)
//
// Our Identifier handler already applies rdLoc (pushes (*name) for indirect params).
// So for indirect args: snippet on stack = (*name), but we need raw pointer = name.
// We use the raw safeName directly (the reference implementation's snippet is always the raw name).
// Check if a node is effectively null — unwraps TypeAssertion chains (e.g., `null as unknown as T`).
function isNullExpr(node: Readonly<Node>): boolean {
	let cur = node;
	while (cur.kind == NodeKind.TypeAssertion) {
		cur = (cur.data as TypeAssertionData).asExpr;
	}
	return cur.kind == NodeKind.NullLiteral;
}

// Check if a node is a CallExpr("msRefArrayAccess", ...) — used by MemberExpr and HiddenDeref
// to handle void* results from ref array macros. Returns true if the node matches.
function isRefArrayAccessCall(g: CGen, node: Readonly<Node>): boolean {
	if (node.kind == NodeKind.TypeAssertion && !node.flags.has(NodeFlag.ObjCheck) && !node.flags.has(NodeFlag.ConvCheck)) {
		const inner = (node.data as TypeAssertionData).asExpr;
		if (inner == null || inner.nodeType == null || node.nodeType == null) return false;
		return getTypeDesc(g, inner.nodeType) == getTypeDesc(g, node.nodeType) && isRefArrayAccessCall(g, inner);
	}
	if (node.kind != NodeKind.CallExpr) return false;
	const callee = (node.data as CallExprData).callee;
	if (isRuntimeProcSym(callee.resolvedSym, "msUnownedPeek") || isRuntimeProcSym(callee.resolvedSym, "msUnownedPeekRo")) return isRefArrayAccessCall(g, (node.data as CallExprData).arguments[0]);
	return isRuntimeProcSym(callee.resolvedSym, "msRefArrayAccess")
		|| isRuntimeProcSym(callee.resolvedSym, "msRefArrayAccessUnchecked");
}

function isPlainPath(s: string): boolean {
	if (s.byteLength == 0) return false;
	for (let i = 0; i < s.byteLength; i += 1) {
		const c = s.byteAt(i);
		const ok = (c >= "a".code && c <= "z".code) || (c >= "A".code && c <= "Z".code) || (c >= "0".code && c <= "9".code) || c == "_".code || c == ".".code;
		if (!ok) return false;
	}
	return true;
}

function genOpenArrayArgs(g: CGen, p: CProc, arg: string, formal: Readonly<Type>): string {
	let src = arg;
	if (!isPlainPath(arg)) {
		const tmp = getTemp(p, getTypeDesc(g, skipModifier(formal)));
		emitStmtsLine(p, `${tmp.snippet} = ${arg};`);
		src = tmp.snippet;
	}
	return `${src}.data, ${src}.len`;
}

// Shared ABI shim for call arguments — reference parity: genArg
// Single point for struct-aware pointer promotion, pointer/value conversion, and untyped literal handling.
// mutBits/paramIdx: callee's sym.mutatedParams bitfield + param index for struct-aware promotion.
export function shimCallArg(g: CGen, p: CProc, arg: string, paramType: Readonly<Type>, argNode: Readonly<Node>, mutBits: int32, paramIdx: number, lentFirst: boolean = false): string {
	const formal = unwrapVarargs(paramType);
	if (formal != null && argNode.kind != NodeKind.HiddenAddr && isOpenArrayParam(formal)) {
		return genOpenArrayArgs(g, p, arg, formal);
	}
	if (formal != null && argNode.kind != NodeKind.HiddenAddr) {
		const paramIsPtr = isPointerType(formal);
		const isMutated = (mutBits & (1 << (paramIdx as int32))) != 0;
		const paramCcgPtr = shouldIndirectParam(g.target, formal, isMutated, lentFirst);
		if (argNode.nodeType != null) {
			// Full type info: check pointer/value mismatch + ccgIntroducedPtr
			let argIsPtr = isPointerType(argNode.nodeType);
			if (!argIsPtr && argNode.resolvedSym != null && argNode.resolvedSym.symbolType != null) {
				argIsPtr = isPointerType(argNode.resolvedSym.symbolType);
			}
			if (paramIsPtr && !argIsPtr && !isNullExpr(argNode) && argNode.nodeType.kind != TypeKind.Null) {
				return safeAddrOf(g, p, arg, argNode, formal);
			} else if (!paramIsPtr && argIsPtr && !paramCcgPtr) {
				return `*(${arg})`;
			}
			if (!paramIsPtr && !argIsPtr && paramCcgPtr) {
				return genArgCcgPtr(g, arg, argNode, p, formal);
			}
		} else {
			// No arg type — genArg pattern: decide promotion from param type alone
			if (!paramIsPtr && paramCcgPtr) {
				return genArgCcgPtr(g, arg, argNode, p, formal);
			}
			if (arg.byteLength > 0 && arg.byteAt(0) == "{".code) {
				return safeAddrOf(g, p, arg, argNode, formal);
			}
		}
	}
	return arg;
}

// An indirect parameter is already a pointer, so it passes as the C name its declaration was given.
function indirectParamCName(g: CGen, p: CProc, id: Readonly<Node>): string {
	const name = (id.data as IdentifierData).name;
	const pos = p.params.lastIndexOf(name);
	const cName = id.resolvedSym != null ? lookupLocalSymName(p, id.resolvedSym) : pos >= 0 ? paramCName(name, pos) : "";
	if (cName == "") addCGenError(g, `internal: indirect parameter '${name}' has no C name in '${p.name}' at ${id.location.line}:${id.location.column}`, id.location.line, id.location.column);
	return cName;
}

export function genArgCcgPtr(g: CGen, arg: string, argNode: Readonly<Node>, p: CProc, paramType: Readonly<Type>): string {
	if (argNode.kind == NodeKind.Identifier && isIndirectRef(p, argNode.resolvedSym, (argNode.data as IdentifierData).name)) {
		return indirectParamCName(g, p, argNode);
	}
	// Not indirect: take address — use safeAddrOf to handle bare compound literals
	return safeAddrOf(g, p, arg, argNode, paramType);
}

// Check if a CallExpr calls an msArrayAccess-family macro (produces C lvalue).
// nativeLower rewrites arr[i] to CallExpr("msArrayAccess", [arr, i]).
// These macros expand to *(&data[idx]) which IS an lvalue in C.
function isArrayAccessCall(node: Readonly<Node>): boolean {
	if (node == null || node.kind != NodeKind.CallExpr) return false;
	const callee = (node.data as CallExprData).callee;
	const sym = callee.resolvedSym;
	return isRuntimeProcSym(sym, "msArrayAccess") || isRuntimeProcSym(sym, "msStringArrayAccess")
		|| isRuntimeProcSym(sym, "msNumberArrayAccess") || isRuntimeProcSym(sym, "msRefArrayAccess")
		|| isRuntimeProcSym(sym, "msUint8ArrayAccess") || isRuntimeProcSym(sym, "msSizedArrayAccess")
		|| isRuntimeProcSym(sym, "msArrayAccessUnchecked") || isRuntimeProcSym(sym, "msRefArrayAccessUnchecked")
		|| isRuntimeProcSym(sym, "msSizedArrayAccessUnchecked") || isRuntimeProcSym(sym, "msSpanAccess")
		|| isRuntimeProcSym(sym, "msSpanAccessUnchecked");
}

// Check if an AST node produces a C lvalue (can have & applied directly).
// Identifiers, member access, array subscripts, and pointer derefs are lvalues.
// CallExpr to msArrayAccess macros also produce lvalues (nativeLower rewrites arr[i] to these).
// Everything else (calls, literals, conditionals, casts) needs hoisting to a temp.
function isLvalueNode(node: Readonly<Node>): boolean {
	if (node == null) return false;
	if (node.kind == NodeKind.OutExpr) return isLvalueNode((node.data as OutExprData).outArg);
	return node.kind == NodeKind.Identifier
		|| node.kind == NodeKind.MemberExpr
		|| node.kind == NodeKind.ArrayAccess
		|| node.kind == NodeKind.HiddenDeref
		|| isArrayAccessCall(node)
		|| (node.kind == NodeKind.CallExpr && isRuntimeProcSym((node.data as CallExprData).callee.resolvedSym, "msVariantAccess"))
		|| isSlotProjection(node);
}

function isSlotProjection(node: Readonly<Node>): boolean {
	if (node.kind != NodeKind.HiddenSubConv || node.variantSlot <= 0) return false;
	const d = node.data as HiddenStdConvData;
	const source = d.convExpr.nodeType;
	if (source == null || isMaybeType(source) || isMaybeType(d.convType) || isTagCarriedUnion(matchUnionBehindInstance(d.convType))) return false;
	return isLvalueNode(d.convExpr);
}

function isResultSlot(g: CGen, snippet: string, exprNode: Readonly<Node>): boolean {
	if (exprNode.kind != NodeKind.CallExpr || exprNode.nodeType == null || !isCIdentifier(snippet)) return false;
	const ret = getCalleeReturnType(exprNode);
	return ret != null && isNrvoReturnType(ret, getCalleeFuncType(exprNode)) && getTypeDesc(g, ret) == getTypeDesc(g, exprNode.nodeType);
}

function isCIdentifier(s: string): boolean {
	if (s.byteLength == 0) return false;
	for (let i = 0; i < s.byteLength; i += 1) {
		const c = s.byteAt(i);
		const letter = (c >= "a".code && c <= "z".code) || (c >= "A".code && c <= "Z".code) || c == "_".code;
		if (!letter && !(i > 0 && c >= "0".code && c <= "9".code)) return false;
	}
	return true;
}

// Emit `_clit<N>` tagged-union wrapper temp and return its address.
// Layout: { unionT tmp; tmp._tag = varIdx; tmp.v<idx> = (cast?)snippet; }
// `withCast` is true when the source value type differs from the variant
// struct's declared type and a C cast is needed to silence -Wincompatible-types
// (always true for compound-literal sources, false when the snippet is already
// a variant-typed lvalue).
function emitTaggedUnionWrapAddr(p: CProc, unionName: string, varIdx: number, varTypeCName: string, snippet: string, withCast: boolean): string {
	p.labels += 1;
	const tmpName = `_clit${p.labels}_`;
	emitProcLocalsLine(p, `${unionName} ${tmpName};`);
	emitStmtsLine(p, `${tmpName}._tag = ${varIdx};`);
	const valueRhs = withCast ? `(${varTypeCName})${snippet}` : snippet;
	emitStmtsLine(p, `${tmpName}.v${varIdx} = ${valueRhs};`);
	return "(&" + tmpName + ")";
}

// Reference parity: standard address generation always operates on a named variable,
// never on a bare compound literal. When we need &(expr) and expr is a bare
// compound literal (starts with '{'), hoist it to a temp variable first.
// Reference-aligned address-of: always operates on named locations.
// paramType: optional parameter type from call site for resolving untyped literals.
export function safeAddrOf(g: CGen, p: CProc, snippet: string, exprNode: Readonly<Node>, paramType: Readonly<Type | null>): string {
	if (snippet.byteLength> 0 && snippet.byteAt(0) == "{".code) {
		// Bare compound literal — must hoist to temp (Reference: generate temporary + field assignment)
		let cType = "";
		// Try 1: exprNode.nodeType
		if (exprNode != null && exprNode.nodeType != null) {
			if (exprNode.nodeType.kind == TypeKind.Union) {
				const od = exprNode.data as ObjectLiteralData;
				if (od.keys != null && od.keys.length > 0) {
					const unionName = getTypeDesc(g, exprNode.nodeType);
					// Use checker-stamped variant index (reference parity: codegen reads, never re-determines)
					const stamped = exprNode.variantSlot;
					let varIdx = stamped > 0 ? stamped - 1 : -1;
					// Fallback for unchecked nodes (transform-generated)
					if (varIdx < 0) {
						const keyArr: string[] = [];
						const typeArr: Cursor<Readonly<Type>>[] = [];
						for (let ki = 0; ki < od.keys.length; ki += 1) {
							keyArr.push(od.keys[ki]);
							if (ki < od.properties.length && od.properties[ki] != null && od.properties[ki].nodeType != null) {
								typeArr.push(od.properties[ki].nodeType);
							}
						}
						varIdx = findUnionVariant(exprNode.nodeType, keyArr, typeArr);
						if (varIdx < 0 && typeArr.length > 0) {
							varIdx = findUnionVariant(exprNode.nodeType, keyArr, []);
						}
					}
					if (varIdx >= 0) {
						// Wrap in full union type so &temp is NodeData*, not variant*
						const varTypeName = variantStructCName(g, exprNode.nodeType!, varIdx, unionName);
						return emitTaggedUnionWrapAddr(p, unionName, varIdx, varTypeName, snippet, true);
					}
				}
			} else {
				cType = getTypeDesc(g, exprNode.nodeType);
			}
		}
		// Try 2: paramType (pointer type → strip * to get pointee)
		if ((cType == "" || cType == "void" || cType == "void*") && paramType != null) {
			// Unwrap pointer/ownership modifiers to get inner type
			let innerType: Readonly<Type | null> = paramType;
			if (paramType.kind == TypeKind.Ptr || paramType.kind == TypeKind.Ref
				|| paramType.kind == TypeKind.Sink || paramType.kind == TypeKind.Lent) {
				innerType = paramType.typeReturn;
			}
			if (innerType != null && innerType.kind == TypeKind.Union && exprNode != null && exprNode.kind == NodeKind.ObjectLiteral) {
				// Union variant: use checker-stamped index, fallback to field matching
				const od = exprNode.data as ObjectLiteralData;
				if (od.keys != null && od.keys.length > 0) {
					const unionName = getTypeDesc(g, innerType);
					const stamped = exprNode.variantSlot;
					let varIdx = stamped > 0 ? stamped - 1 : -1;
					if (varIdx < 0) {
						const keyArr: string[] = [];
						const typeArr: Cursor<Readonly<Type>>[] = [];
						for (let ki = 0; ki < od.keys.length; ki += 1) {
							keyArr.push(od.keys[ki]);
							if (ki < od.properties.length && od.properties[ki] != null && od.properties[ki].nodeType != null) {
								typeArr.push(od.properties[ki].nodeType);
							}
						}
						varIdx = findUnionVariant(innerType, keyArr, typeArr);
						if (varIdx < 0 && typeArr.length > 0) {
							varIdx = findUnionVariant(innerType, keyArr, []);
						}
					}
					if (varIdx >= 0) {
						// Emit as full union with tag + variant
						const varTypeName = variantStructCName(g, exprNode.nodeType!, varIdx, unionName);
						return emitTaggedUnionWrapAddr(p, unionName, varIdx, varTypeName, snippet, true);
					}
				}
			} else if (innerType != null) {
				const ptDesc = getTypeDesc(g, innerType);
				if (ptDesc != "void" && ptDesc != "void*") {
					cType = ptDesc;
				}
			}
		}
		if (cType != "" && cType != "void" && cType != "void*" && cType != " ") {
			p.labels += 1;
			const tmpName = `_clit${p.labels}_`;
			emitProcLocalsLine(p, `${cType} ${tmpName};`);
			emitStmtsLine(p, `${tmpName} = (${cType})${snippet};`);
			return "(&" + tmpName + ")";
		}
	}
	// Union variant wrapping: when passing a variant-typed temp where a union* is expected,
	// wrap in a full union with tag. This handles _litN_ temps from ObjectLiteral emission.
	// Use paramType for union detection when nodeType is null (parser-created nodes).
	if (paramType != null && paramType.kind == TypeKind.Union && exprNode != null && exprNode.kind == NodeKind.ObjectLiteral) {
		// Union-typed literal ⇒ ObjectLiteral emission already wrapped the snippet into the full union
		if (exprNode.nodeType != null && exprNode.nodeType.kind == TypeKind.Union) {
			return "(&" + snippet + ")";
		}
		const od = exprNode.data as ObjectLiteralData;
		if (od.keys != null && od.keys.length > 0) {
			const unionName = getTypeDesc(g, paramType);
			// The literal's final nodeType (overload winner) beats the checker stamp:
			// the stamp can predate overload resolution and pick a same-key SUPERSET
			// case, while the emitted _litN_ temp is typed by nodeType — a stamp
			// mismatch here emits an illegal cross-case struct cast.
			if (exprNode.nodeType != null && exprNode.nodeType.kind == TypeKind.Struct && paramType.typeChildren != null) {
				const litCName = getTypeDesc(g, exprNode.nodeType);
				let ni = 0;
				while (ni < paramType.typeChildren.length) {
					if (getTypeDesc(g, paramType.typeChildren[ni]) == litCName) {
						return emitTaggedUnionWrapAddr(p, unionName, ni, "", snippet, false);
					}
					ni = ni + 1;
				}
			}
			// Use checker-stamped variant index
			const stamped = exprNode.variantSlot;
			let varIdx = stamped > 0 ? stamped - 1 : -1;
			if (varIdx < 0) {
				const keyArr: string[] = [];
				const typeArr: Cursor<Readonly<Type>>[] = [];
				for (let ki = 0; ki < od.keys.length; ki += 1) {
					keyArr.push(od.keys[ki]);
					if (ki < od.properties.length && od.properties[ki] != null && od.properties[ki].nodeType != null) {
						typeArr.push(od.properties[ki].nodeType);
					}
				}
				varIdx = findUnionVariant(paramType, keyArr, typeArr);
				if (varIdx < 0 && typeArr.length > 0) {
					varIdx = findUnionVariant(paramType, keyArr, []);
				}
			}
			if (varIdx >= 0) {
				const varTypeName = variantStructCName(g, paramType, varIdx, unionName);
				return emitTaggedUnionWrapAddr(p, unionName, varIdx, varTypeName, snippet, true);
			}
		}
	}
	// Fallback: non-lvalue expressions (calls, constructors) cannot have & applied directly.
	// Hoist to a temp local so we can take its address.
	if (p != null && exprNode != null && !isLvalueNode(exprNode)) {
		if (isResultSlot(g, snippet, exprNode)) return `&${snippet}`;
		if (paramType != null && paramType.kind == TypeKind.Var) {
			addCGenError(g, `internal: a ref or out argument reached C as a temporary (node kind ${exprNode.kind}) in '${p.name}' at ${exprNode.location.line}:${exprNode.location.column}`, exprNode.location.line, exprNode.location.column);
		}
		// When paramType (from implementation) resolves to a Union but exprNode.nodeType
		// is a Struct variant (from overload), wrap in the full tagged union.
		const resolvedParam = resolveSinkLent(paramType);
		const exprNT = exprNode.nodeType;
		if (resolvedParam != null && resolvedParam.kind == TypeKind.Union
			&& exprNT != null && exprNT.kind == TypeKind.Struct
			&& exprNode.kind == NodeKind.ObjectLiteral) {
			const unionName = getTypeDesc(g, resolvedParam);
			const variantType = getTypeDesc(g, exprNT);
			// Find variant index by matching the Struct in the Union's typeChildren
			let varIdx = -1;
			let vi = 0;
			while (vi < resolvedParam.typeChildren.length) {
				if (getTypeDesc(g, resolvedParam.typeChildren[vi]) == variantType) { varIdx = vi; }
				vi = vi + 1;
			}
			if (varIdx >= 0 && unionName != "") {
				return emitTaggedUnionWrapAddr(p, unionName, varIdx, "", snippet, false);
			}
		}
		let cType = "";
		if (exprNode.nodeType != null) {
			cType = getTypeDesc(g, exprNode.nodeType);
		} else if (paramType != null) {
			cType = getTypeDesc(g, paramType);
		}
		if (cType != "" && cType != "void" && cType != "void*") {
			p.labels += 1;
			const tmpName = `_clit${p.labels}_`;
			emitProcLocalsLine(p, `${cType} ${tmpName};`);
			emitStmtsLine(p, `${tmpName} = ${snippet};`);
			return "(&" + tmpName + ")";
		}
	}
	// Union variant lvalue: when &local is taken and the local's type is a variant struct
	// (e.g. NodeData_v11) while the parameter expects the base union pointer (NodeData*),
	// cast to the union type. The checker types the local as the declared variant type
	// (correct), and the codegen maps it to the variant struct (correct). The pointer
	// widening (variant* → union*) must happen here at the conversion point — same pattern
	// as the compound literal union wrapping above (lines 183-213).
	if (paramType != null && exprNode != null && exprNode.nodeType != null) {
		const innerParam = unwrapPointerLikeForVariant(paramType);
		const exprNT = exprNode.nodeType;
		if (innerParam != null && innerParam.kind == TypeKind.Union && exprNT.kind == TypeKind.Struct) {
			const unionCType = getTypeDesc(g, innerParam);
			return `((${unionCType}*)&(${snippet}))`;
		}
	}
	return `(&(${snippet}))`;
}

// ===== Union Variant Index Matching =====
// Matches an `as` target type against a Union's typeChildren by comparing field names.
// Returns the variant index (0-based), or -1 if no match.

class ObjLitShape {
	cType: string;
	isClassObj: boolean;
	unionWrapName: string;
	unionWrapIdx: number;
	isRefUnion: boolean;
}

// The literal's layout type, or with naming the form getTypeDesc names it by: a union peeled
// from a Ref keeps its outer GenericInstance for the per-instance C name.
function objLitLayoutType(node: Readonly<Node>, naming: boolean): Readonly<Type | null> {
	return node.nodeType == null ? null : layoutTypeOf(unwrapRefNullUnion(node.nodeType) ?? node.nodeType, naming);
}

function layoutTypeOf(litType: Readonly<Type>, naming: boolean): Readonly<Type> {
	return litType.kind != TypeKind.Ref && litType.kind != TypeKind.GenericInstance ? litType : unionLayoutOf(litType, peelToStructOrUnion(litType), naming);
}

function unionLayoutOf(litType: Readonly<Type>, inner: Readonly<Type | null>, naming: boolean): Readonly<Type> {
	if (inner == null || inner.kind != TypeKind.Union) return litType;
	if (!naming) return inner;
	if (litType.kind != TypeKind.Ref) return litType;
	return litType.typeReturn != null && litType.typeReturn.kind == TypeKind.GenericInstance ? litType.typeReturn : inner;
}

function objLitUnionWrapType(node: Readonly<Node>, unionWrapIdx: number): Readonly<Type | null> {
	return unionWrapIdx >= 0 ? objLitLayoutType(node, true) : null;
}

function objLitFieldsType(node: Readonly<Node>, unionWrapIdx: number): Readonly<Type | null> {
	return unionWrapIdx < 0 ? node.nodeType : variantOf(peelToStructOrUnion(objLitLayoutType(node, true)), unionWrapIdx);
}

function variantOf(u: Readonly<Type | null>, idx: number): Readonly<Type | null> {
	return u != null && u.typeChildren != null && idx < u.typeChildren.length ? u.typeChildren[idx] : null;
}

function objLitShape(g: CGen, node: Readonly<Node>, report: boolean): ObjLitShape {
	const d = node.data as ObjectLiteralData;
	let cType = "";
	let isClassObj = false;
	let unionWrapName = "";
	let unionWrapIdx = -1;
	let isRefUnion = false;
	if (node.nodeType != null) {
		const litType = objLitLayoutType(node, false)!;
		const namingType = objLitLayoutType(node, true)!;
		isRefUnion = litType.kind == TypeKind.Union && (unwrapRefNullUnion(node.nodeType) ?? node.nodeType).kind == TypeKind.Ref;
		if (litType.kind == TypeKind.Union && d.keys.length > 0) {
			const unionName = getTypeDesc(g, namingType);
			// Discriminated union: use discriminant key to find variant
			const discName = isDiscriminatedUnion(litType) ? getDiscriminantName(litType) : "";
			let discKeyIdx = -1;
			if (discName != "") {
				let ki = 0;
				while (ki < d.keys.length) {
					if (d.keys[ki] == discName) { discKeyIdx = ki; ki = d.keys.length; }
					ki = ki + 1;
				}
			}
			if (discKeyIdx >= 0) {
				// Discriminated: resolve variant from discriminant value
				const discValNode = d.properties[discKeyIdx];
				let varIdx = -1;
				// Boolean-literal discriminant: `ok: true` / `ok: false`.
				if (discValNode != null && discValNode.kind == NodeKind.BooleanLiteral) {
					const bd = discValNode.data as BooleanLiteralData;
					varIdx = findVariantByBooleanDiscriminant(litType, discName, bd.boolValue);
				}
				// String-literal discriminant: `kind: "circle"`.
				if (varIdx < 0 && discValNode != null && discValNode.kind == NodeKind.StringLiteral) {
					const sd = discValNode.data as StringLiteralData;
					varIdx = findVariantByStringDiscriminant(litType, discName, sd.value);
				}
				if (varIdx < 0 && node.variantSlot > 0) varIdx = node.variantSlot - 1;
				if (varIdx < 0 && report) {
					addCGenError(g, "internal: object literal for discriminated union " + unionName + " reached codegen without its checked variant in " + g.modulePath, node.location.line, node.location.column);
				}
				if (varIdx >= 0) {
					cType = variantStructCName(g, litType, varIdx, unionName);
					unionWrapName = unionName;
					unionWrapIdx = varIdx;
				}
			} else {
				// Undiscriminated: use checker-stamped variant index.
				// Reference parity: sem stamps resolved variant, codegen reads directly.
				const stamped = node.variantSlot;
				let varIdx = stamped > 0 ? stamped - 1 : -1;
				// Fallback: re-match by field names + types (for nodes not checked, e.g. transforms)
				if (varIdx < 0 && d.keys.length > 0) {
					const keyArr: string[] = [];
					const typeArr: Cursor<Readonly<Type>>[] = [];
					for (let ki = 0; ki < d.keys.length; ki += 1) {
						keyArr.push(d.keys[ki]);
						if (ki < d.properties.length && d.properties[ki] != null && d.properties[ki].nodeType != null) {
							typeArr.push(d.properties[ki].nodeType);
						}
					}
					varIdx = findUnionVariant(node.nodeType, keyArr, typeArr);
					// Last resort: name-only if type kinds mismatch (constant folding, etc.)
					if (varIdx < 0 && typeArr.length > 0) {
						varIdx = findUnionVariant(node.nodeType, keyArr, []);
					}
				}
				if (varIdx >= 0) {
					cType = variantStructCName(g, litType, varIdx, unionName);
					unionWrapName = unionName;
					unionWrapIdx = varIdx;
				}
			}
			if (unionWrapIdx >= 0 && litType.kind == TypeKind.Union) {
				const member = litType.typeChildren[unionWrapIdx];
				if (member != null && member.kind == TypeKind.Ref && inlineVariantStruct(member) == null) {
					if (report) addCGenError(g, "internal: object literal for reference member " + unionWrapIdx.toString() + " of " + unionWrapName + " reached codegen typed as the union in " + g.modulePath, node.location.line, node.location.column);
				}
			}
		} else if (litType.kind == TypeKind.Ref && litType.typeReturn != null) {
			// Class/interface type: ObjectLiteral constructs inner struct, heap-allocated.
			// litType is the unwrapped form — bare Ref<T> here, even when node.nodeType
			// is Union(Ref<T>, Null). Source-level union stays on node.nodeType.
			cType = getTypeDesc(g, litType.typeReturn);
			isClassObj = true;
		} else {
			const td = getTypeDesc(g, node.nodeType);
			if (td != "void*" && td != "double" && td != "void") {
				cType = td;
			}
		}
	}
	return { cType, isClassObj, unionWrapName, unionWrapIdx, isRefUnion };
}

// ===== Iterative genExpr infrastructure =====
// Post-order stack traversal: Discover pushes children, Emit combines results.

interface ExprStackItem {
	node: Cursor<Readonly<Node>>;
	phase: number;       // 0 = Discover, 1 = Emit
	childCount: number;  // results to pop during Emit
	tag: number;         // sub-case dispatch (0 = default)
}

// Evaluation context for iterative genExpr — class ensures reference semantics
// so helper functions share the same arrays instead of getting value copies.
class ExprEvalCtx {
	workStack: ExprStackItem[];
	results: string[];
	destNodes: Cursor<Readonly<Node>>[];
	destNames: string[];
}

function destOf(ctx: ExprEvalCtx, node: Readonly<Node>): string {
	for (let i = 0; i < ctx.destNodes.length; i += 1) {
		if (ctx.destNodes[i] == node) return ctx.destNames[i];
	}
	return "";
}

function objLitTarget(dest: string, shape: Readonly<ObjLitShape>): string {
	return shape.unionWrapIdx >= 0 ? `${dest}.v${shape.unionWrapIdx}` : dest;
}

function claimFieldsInPlace(g: CGen, node: Readonly<Node>, fieldsType: Readonly<Type | null>, target: string, ctx: ExprEvalCtx): void {
	if (fieldsType == null) return;
	const d = node.data as ObjectLiteralData;
	for (let i = 0; i < d.properties.length; i += 1) {
		if (d.properties[i].kind != NodeKind.ObjectLiteral) continue;
		const ft = fieldTypeView(fieldsType, d.keys[i]);
		if (!isUnresolvedType(ft) && buildsInPlace(g, d.properties[i], getTypeDesc(g, ft))) {
			ctx.destNodes.push(d.properties[i]);
			ctx.destNames.push(`${target}.${mangleFieldName(d.keys[i])}`);
		}
	}
}

export function buildsInPlace(g: CGen, node: Readonly<Node>, destCType: string): boolean {
	if (node != null && node.kind == NodeKind.CallExpr) {
		const ret = getCalleeReturnType(node);
		return ret != null && isNrvoReturnType(ret, getCalleeFuncType(node)) && getTypeDesc(g, ret) == destCType;
	}
	if (node == null || node.kind != NodeKind.ObjectLiteral || node.flags.has(NodeFlag.Closure)) return false;
	const shape = objLitShape(g, node, false);
	if (shape.cType == "" || shape.isClassObj || shape.isRefUnion) return false;
	return (shape.unionWrapIdx >= 0 ? shape.unionWrapName : shape.cType) == destCType;
}

const TAG_DEFAULT = 0;
const TAG_CALL_OVERLOAD = 2;
const TAG_CALL_DIRECT = 3;
const TAG_CALL_CLOSURE = 4;  // Reference parity: closure calls — separate path, no forward declarations

// Read i-th child from top N results on the stack.
function peekResult(ctx: ExprEvalCtx, childCount: number, idx: number): string {
	return ctx.results[ctx.results.length - childCount + idx];
}

// Remove top N results from the stack.
function truncResults(ctx: ExprEvalCtx, count: number): void {
	let i = 0;
	while (i < count) {
		ctx.results.pop();
		i += 1;
	}
}

// Emit `msString _tmp[n];` + `_tmp[i] = <arg>;` fills for a stack-local string
// array from child results [partsStart..cc). Returns the tmp var name.
// Shared by msStringConcatArr / msStringArrayFromArr / msStringAppendArr intercepts.
function emitStringArrayLocal(g: CGen, p: CProc, ctx: ExprEvalCtx, cc: number, partsStart: number, prefix: string): string {
	const n = cc - partsStart;
	g.labels += 1;
	const tmpName = `${prefix}${g.labels}_`;
	emitProcLocalsLine(p, `msString ${tmpName}[${n}];`);
	let ai = 0;
	while (ai < n) {
		const argStr = peekResult(ctx, cc, ai + partsStart);
		emitStmtsLine(p, `${tmpName}[${ai}] = ${argStr};`);
		ai += 1;
	}
	return tmpName;
}

function pushUnloweredNew(g: CGen, ctx: ExprEvalCtx, node: Readonly<Node>): void {
	const pn = g.currentProc != null ? g.currentProc.name : "<toplevel>";
	const tk = node.nodeType != null ? (node.nodeType.kind as number).toString() : "null";
	const argc = (node.data as NewExprData).newArguments.length;
	addCGenError(g, "internal: new with " + argc.toString() + " argument(s) of type kind=" + tk + " reached codegen unlowered in " + g.modulePath + " proc " + pn, node.location.line, node.location.column);
	ctx.results.push("MS_NIL");
}

function pushUnloweredExpr(g: CGen, p: CProc, ctx: ExprEvalCtx, node: Readonly<Node>): void {
	addUnloweredError(g, p, node);
	ctx.results.push("MS_NIL");
}

// Comma-join top N results from the stack, then remove them.
function joinChildResults(ctx: ExprEvalCtx, count: number): string {
	let s = "";
	let i = 0;
	while (i < count) {
		if (i > 0) s = s + ", ";
		s = s + ctx.results[ctx.results.length - count + i];
		i += 1;
	}
	truncResults(ctx, count);
	return s;
}

function joinArgs(g: CGen, p: CProc, args: Readonly<Node[]>): string {
	let result = "";
	for (let i = 0; i < args.length; i += 1) {
		if (i > 0) result = result + ", ";
		result = result + genExpr(g, p, args[i]);
	}
	return result;
}

// ===== genExpr — iterative post-order stack traversal =====

export function genExpr(g: CGen, p: CProc, node: Readonly<Node>): string {
	return runExpr(g, p, node, "");
}

export function genExprInto(g: CGen, p: CProc, node: Readonly<Node>, dest: string): string {
	return runExpr(g, p, node, dest);
}

function runExpr(g: CGen, p: CProc, node: Readonly<Node>, dest: string): string {
	if (node == null) return "MS_NIL";
	const ctx: ExprEvalCtx = { workStack: [], results: [], destNodes: [], destNames: [] };
	if (dest != "") {
		ctx.destNodes.push(node);
		ctx.destNames.push(dest);
	}
	ctx.workStack.push({ node, phase: 0, childCount: 0, tag: 0 });
	while (ctx.workStack.length > 0) {
		const item = ctx.workStack[ctx.workStack.length - 1];
		ctx.workStack.pop();
		if (item.phase == 0) {
			discoverExpr(g, p, item.node, ctx);
			if (item.node != null && item.node.kind == NodeKind.Identifier) viewImportedCArray(g, item.node, ctx);
		} else {
			emitExpr(g, p, item.node, item, ctx);
			if (item.node.kind == NodeKind.MemberExpr) viewImportedCArray(g, item.node, ctx);
		}
	}
	if (ctx.results.length == 0) return "MS_NIL";
	return ctx.results[ctx.results.length - 1];
}

function holdsImportedCArray(node: Readonly<Node>): boolean {
	if (node.nodeType == null || node.nodeType.kind != TypeKind.SizedArray) return false;
	if (node.kind == NodeKind.Identifier) {
		const sym = node.resolvedSym;
		return sym != null && hasFlag(sym, SymbolFlag.ImportC) && sym.symbolKind == SymbolKind.Variable;
	}
	let owner = (node.data as MemberExprData).object.nodeType;
	if (owner != null && (owner.kind == TypeKind.Ptr || owner.kind == TypeKind.Ref)) owner = owner.typeReturn;
	return owner != null && owner.sym != null && hasFlag(owner.sym, SymbolFlag.ImportC);
}

function viewImportedCArray(g: CGen, node: Readonly<Node>, ctx: ExprEvalCtx): void {
	if (ctx.results.length == 0 || !holdsImportedCArray(node)) return;
	const at = ctx.results.length - 1;
	ctx.results[at] = `(*(${getTypeDesc(g, node.nodeType)}*)(${ctx.results[at]}))`;
}

// ===== Discover phase: push leaf results or Emit + children =====

function refuseUndispatched(facts: Readonly<CEmissionFacts>, idSym: Readonly<Symbol>): void {
	const dispatched = facts.dispatchOverrides;
	if (dispatched == null) throw new Error(`internal: '${idSym.name}' is emitted before the dispatch table reached emission`);
	if (dispatched.readonlyGet(idSym) != null) throw new Error(`internal: '${idSym.name}' has overrides and reaches emission without its dispatcher`);
}

function discoverExpr(g: CGen, p: CProc, node: Readonly<Node>, ctx: ExprEvalCtx): void {
	if (node == null) {
		ctx.results.push("MS_NIL");
		return;
	}
	const kind = node.kind;

	// Leaf nodes — push result directly, no Emit needed
	if (kind == NodeKind.NumberLiteral) {
		const d = node.data as NumberLiteralData;
		ctx.results.push(formatCNumberLit(d, node.nodeType));
		return;
	}
	if (kind == NodeKind.SizeofExpr) {
		const d = node.data as SizeofExprData;
		ctx.results.push(`((int32_t)sizeof(${getTypeDesc(g, d.sizeofResolved)}))`);
		return;
	}
	if (kind == NodeKind.BigIntLiteral) {
		// Typed Int64 by the checker, which also rejects anything wider. C has no
		// `n` suffix, so drop it and emit the digits as an ordinary constant.
		const d = node.data as BigIntLiteralData;
		ctx.results.push(int64ToDecimal(parseIntegerLiteral(d.bigintValue.slice(0, d.bigintValue.byteLength - 1))));
		return;
	}
	if (kind == NodeKind.StringLiteral) {
		const d = node.data as StringLiteralData;
		const byteLen = cStringByteLen(d.value);
		if (byteLen == 1 && d.value.byteLength == 1) {
			const code = d.value.byteAt(0);
			if (code < 128) {
				ctx.results.push(msStringPoolRef(`msCharLit${code}`, 1));
				return;
			}
		}
		const poolName = internString(g.stringPool, d.value);
		ctx.results.push(msStringPoolRef(poolName, byteLen));
		return;
	}
	if (kind == NodeKind.BooleanLiteral) {
		const d = node.data as BooleanLiteralData;
		ctx.results.push(cBoolLiteral(d.boolValue));
		return;
	}
	if (kind == NodeKind.NullLiteral) {
		// Reference getDefaultValue() pattern: emit type-appropriate zero value.
		// Primitives → 0/0.0/false, value types → {0}, pointers → NULL.
		if (node.nodeType != null) {
			const nk = node.nodeType.kind;
			if (nk == TypeKind.Number || nk == TypeKind.Float64 || nk == TypeKind.Float32) {
				ctx.results.push("0.0");
				return;
			}
			if (nk == TypeKind.Int8 || nk == TypeKind.Int16 || nk == TypeKind.Int32 || nk == TypeKind.Int64
				|| nk == TypeKind.Uint8 || nk == TypeKind.Uint16 || nk == TypeKind.Uint32 || nk == TypeKind.Uint64) {
				ctx.results.push("0");
				return;
			}
			if (nk == TypeKind.Boolean) {
				ctx.results.push("MS_FALSE");
				return;
			}
			if (nk == TypeKind.Set) {
				const cType = getTypeDesc(g, node.nodeType);
				ctx.results.push(`(${cType})${zeroInit(node.nodeType)}`);
				return;
			}
			// Union(Ref<T>, Null) / Union(Ptr<T>, Null) is a pointer at C level — emit NULL,
			// not (T){0}. Must check before isNilableValueType (which returns true for Union).
			if (unwrapRefNullUnion(node.nodeType) != null) {
				ctx.results.push(cNullLiteral());
				return;
			}
			if (isNilableValueType(node.nodeType)) {
				const cType = getTypeDesc(g, node.nodeType);
				ctx.results.push(`(${cType})${zeroInit(node.nodeType)}`);
				return;
			}
		}
		ctx.results.push(cNullLiteral());
		return;
	}
	if (kind == NodeKind.Identifier) {
		const d = node.data as IdentifierData;
		ensureDrcProto(g, d.name, node.resolvedSym);
		const builtin = node.resolvedSym != null ? node.resolvedSym.builtinKind : BuiltinKind.None;
		if (builtin == BuiltinKind.NaN) { ctx.results.push("NAN"); return; }
		if (builtin == BuiltinKind.Infinity) { ctx.results.push("INFINITY"); return; }
		// Ensure cross-module enum constants are emitted (Reference parity: enum definitions per module)
		if (node.nodeType != null && node.nodeType.kind == TypeKind.Enum) {
			getTypeDesc(g, node.nodeType);
		}
		// Cross-module global variable: emit extern declaration.
		// isModuleGlobalVar already excludes enum members (SymbolKind.EnumMember).
		const idSym = node.resolvedSym;
		if (idSym != null && hasFlag(idSym, SymbolFlag.ImportC)) useHeader(g, idSym);
		if (isModuleGlobalVar(idSym)
			&& idSym.modulePath != g.modulePath
			&& node.nodeType != null) {
			// Use the module-qualified name so the extern matches the defining
			// module's declaration at link time (both sides emit the same C symbol).
			const sName = mangledGlobalName(g.emissionFacts.moduleNameRoots!, idSym, referenceName(idSym, d.name));
			if (!nameSetHas(g.declaredGlobals, sName)) {
				const cType = getTypeDesc(g, node.nodeType);
				// The defining module emits a Solana rodata const as C `const`;
				// the extern must carry the same qualifier or the types conflict.
				const constQual = isSolanaReadonlyDataConst(g, idSym) ? "const " : "";
				const exportedArray = exportedConstArrayType(idSym);
				if (exportedArray != null) {
					addLine(sec(g, CSection.GlobalVars), `extern ${globalDeclaration(g, idSym, "", constQual + getTypeDesc(g, exportedArray.typeReturn), `${sName}[${exportedArray.typeValue}]`)};`);
				} else {
					addLine(sec(g, CSection.GlobalVars), `extern ${globalDeclaration(g, idSym, threadStorageOf(idSym), constQual + cType, sName)};`);
				}
				nameSetAdd(g.declaredGlobals, sName);
			}
		}
		// Module-qualified name for function references (Standard reference parity)
		// nativeName takes priority — used by extern functions and actor dispatch
		if (idSym != null && idSym.symbolKind == SymbolKind.Function && idSym.nativeName != "") {
			ctx.results.push(idSym.nativeName);
		} else if (idSym != null && idSym.symbolKind == SymbolKind.Function) {
			// Ensure cross-module function has a forward declaration (needed for function
			// pointers in closure literals — direct calls go through ensureCrossModuleProto)
			const calleeName = mangledFunctionName(g.emissionFacts.moduleNameRoots!, idSym, referenceName(idSym, d.name), idSym.overloadIdx);
			if (idSym.symbolType != null && idSym.modulePath != null && idSym.modulePath != ""
					&& (idSym.modulePath != g.modulePath || copiesInline(g, idSym))) {
				ensureCrossModuleProto(g, calleeName, idSym.symbolType, idSym);
			}
			const dispatches = g.checkerCtx != null && g.checkerCtx.gcMode != GcMode.Manual && !node.flags.has(NodeFlag.NoDispatch) && !node.flags.has(NodeFlag.DirectMethod);
			if (dispatches) refuseUndispatched(g.emissionFacts, idSym);
			ctx.results.push(calleeName);
		} else {
			// Reference parity (sym.loc.snippet): symbol-based resolution first.
			// localNameMap fallback for DRC cleanup identifiers with noSym (avoids cascade).
			const isIndirect = isIndirectRef(p, idSym, d.name);
			const safe = safeName(d.name);
			let cName = "";
			const localSymName = lookupLocalSymName(p, idSym);
			if (localSymName != "") {
				cName = localSymName;
			} else if (idSym != null && idSym.nativeName != "") {
				cName = idSym.nativeName;
			} else if (idSym != null && idSym.symbolKind == SymbolKind.EnumMember && node.nodeType != null) {
				// Checker rewrote Enum.Member → Identifier("Enum_Member"); rebuild the
				// C name from the enum TYPE so the qualified spelling matches the
				// #define emitted by genEnumDecl/genEnumType.
				const nt = node.nodeType;
				const enumT = nt.kind == TypeKind.Enum ? nt
					: (nt.kind == TypeKind.EnumLiteral && nt.typeReturn != null && nt.typeReturn.kind == TypeKind.Enum ? nt.typeReturn : null);
				if (enumT != null && d.name.startsWith(enumT.typeName + "_")) {
					const member = d.name.slice(enumT.typeName.length + 1, d.name.length);
					cName = mangledTypeName(g.emissionFacts.moduleNameRoots!, enumT.sym, enumT.typeName) + "_" + mangle(member);
				} else {
					cName = safe;
				}
			} else if (isModuleGlobalVar(idSym)) {
				// Module-level variable: compute module-qualified C name on demand.
				// Matches what genGlobalVar emits in the defining module and what the
				// cross-module extern block emits. isModuleGlobalVar already excludes
				// enum members (they are SymbolKind.EnumMember, not Variable), so we
				// don't need a nodeType-based guard here.
				cName = mangledGlobalName(g.emissionFacts.moduleNameRoots!, idSym, referenceName(idSym, d.name));
				if (exportedConstArrayType(idSym) != null && node.nodeType != null) cName = `(*(const ${getTypeDesc(g, node.nodeType)}*)${cName})`;
				if (idSym != null && hasFlag(idSym, SymbolFlag.StaticLocal) && node.nodeType != null && !nameSetHas(g.declaredGlobals, cName)) {
					addLine(sec(g, CSection.GlobalVars), `static ${getTypeDesc(g, node.nodeType)} ${cName};`);
					nameSetAdd(g.declaredGlobals, cName);
				}
			} else {
				const mapped = lookupLocalName(p, safe);
				cName = mapped != "" ? mapped : safe;
			}
			const loc: CLoc = {
				kind: CLocKind.LocalVar,
				storage: isIndirect ? CStorageLoc.Unknown : CStorageLoc.Stack,
				snippet: cName,
				isIndirect,
				locType: node.nodeType,
			};
			ctx.results.push(rdLoc(loc));
		}
		return;
	}
	if (kind == NodeKind.ArrowFunction) {
		ctx.results.push("0 /* unlowered ArrowFunction */");
		return;
	}
	if (kind == NodeKind.FunctionExpr) {
		ctx.results.push("0 /* unlowered FunctionExpr */");
		return;
	}

	// MoveExpr — passthrough, just redirect to inner node
	if (kind == NodeKind.MoveExpr) {
		const d = node.data as MoveExprData;
		ctx.workStack.push({ node: d.moveArg, phase: 0, childCount: 0, tag: 0 });
		return;
	}

	// OutExpr — passthrough like MoveExpr; the callee's Var param type already
	// drives the &arg call convention.
	if (kind == NodeKind.OutExpr) {
		const d = node.data as OutExprData;
		ctx.workStack.push({ node: d.outArg, phase: 0, childCount: 0, tag: 0 });
		return;
	}

	// BinaryExpr — 2 children
	if (kind == NodeKind.BinaryExpr) {
		const d = node.data as BinaryExprData;
		ctx.workStack.push({ node, phase: 1, childCount: 2, tag: TAG_DEFAULT });
		ctx.workStack.push({ node: d.right, phase: 0, childCount: 0, tag: 0 });
		ctx.workStack.push({ node: d.left, phase: 0, childCount: 0, tag: 0 });
		return;
	}

	// UnaryExpr — 1 child
	if (kind == NodeKind.UnaryExpr) {
		const d = node.data as UnaryExprData;
		ctx.workStack.push({ node, phase: 1, childCount: 1, tag: TAG_DEFAULT });
		ctx.workStack.push({ node: d.operand, phase: 0, childCount: 0, tag: 0 });
		return;
	}

	// UpdateExpr — 1 child
	if (kind == NodeKind.UpdateExpr) {
		const d = node.data as UpdateExprData;
		ctx.workStack.push({ node, phase: 1, childCount: 1, tag: TAG_DEFAULT });
		ctx.workStack.push({ node: d.updateArg, phase: 0, childCount: 0, tag: 0 });
		return;
	}

	// MemberExpr — 1 child (object)
	// Note: Enum member access (Color.Red) is rewritten to Identifier("Color_Red")
	// by the checker (checkMemberExpr), so MemberExpr with enum objects never reaches codegen.
	if (kind == NodeKind.MemberExpr) {
		const d = node.data as MemberExprData;
		ctx.workStack.push({ node, phase: 1, childCount: 1, tag: TAG_DEFAULT });
		ctx.workStack.push({ node: d.object, phase: 0, childCount: 0, tag: 0 });
		return;
	}

	// ArrayAccess — 2 children
	if (kind == NodeKind.ArrayAccess) {
		const d = node.data as ArrayAccessData;
		ctx.workStack.push({ node, phase: 1, childCount: 2, tag: TAG_DEFAULT });
		ctx.workStack.push({ node: d.index, phase: 0, childCount: 0, tag: 0 });
		ctx.workStack.push({ node: d.array, phase: 0, childCount: 0, tag: 0 });
		return;
	}

	// ConditionalExpr — 3 children
	if (kind == NodeKind.ConditionalExpr) {
		const d = node.data as ConditionalExprData;
		ctx.workStack.push({ node, phase: 1, childCount: 3, tag: TAG_DEFAULT });
		ctx.workStack.push({ node: d.ternaryAlternate, phase: 0, childCount: 0, tag: 0 });
		ctx.workStack.push({ node: d.ternaryConsequent, phase: 0, childCount: 0, tag: 0 });
		ctx.workStack.push({ node: d.ternaryCondition, phase: 0, childCount: 0, tag: 0 });
		return;
	}

	// TypeAssertion — 1 child
	if (kind == NodeKind.TypeAssertion) {
		const d = node.data as TypeAssertionData;
		// Elide `x as unknown as T` chain when typeof(x) === T (no-op in monomorphized generics).
		if (d.asExpr != null && d.asExpr.kind == NodeKind.TypeAssertion && isUnknownType(d.asExpr.nodeType) && node.nodeType != null) {
			const inner = d.asExpr.data as TypeAssertionData;
			if (inner.asExpr != null) {
				// Use resolvedSym's type if nodeType not stamped (common for parameters)
				let innerType = inner.asExpr.nodeType;
				if (innerType == null && inner.asExpr.resolvedSym != null) {
					innerType = inner.asExpr.resolvedSym.symbolType;
				}
				const srcDesc = innerType != null ? getTypeDesc(g, innerType) : "";
				const tgtDesc = getTypeDesc(g, node.nodeType);
				if (srcDesc != "" && srcDesc == tgtDesc) {
					ctx.workStack.push({ node, phase: 1, childCount: 1, tag: TAG_DEFAULT });
					ctx.workStack.push({ node: inner.asExpr, phase: 0, childCount: 0, tag: 0 });
					return;
				}
			}
		}
		ctx.workStack.push({ node, phase: 1, childCount: 1, tag: TAG_DEFAULT });
		ctx.workStack.push({ node: d.asExpr, phase: 0, childCount: 0, tag: 0 });
		return;
	}

	// SpreadExpr — 1 child
	if (kind == NodeKind.SpreadExpr) {
		const d = node.data as SpreadExprData;
		ctx.workStack.push({ node, phase: 1, childCount: 1, tag: TAG_DEFAULT });
		ctx.workStack.push({ node: d.spreadArg, phase: 0, childCount: 0, tag: 0 });
		return;
	}

	// HiddenDeref — 1 child
	if (kind == NodeKind.HiddenDeref) {
		const d = node.data as ExprStmtData;
		ctx.workStack.push({ node, phase: 1, childCount: 1, tag: TAG_DEFAULT });
		ctx.workStack.push({ node: d.expr, phase: 0, childCount: 0, tag: 0 });
		return;
	}

	// HiddenAddr — 1 child
	if (kind == NodeKind.HiddenAddr) {
		const d = node.data as ExprStmtData;
		ctx.workStack.push({ node, phase: 1, childCount: 1, tag: TAG_DEFAULT });
		ctx.workStack.push({ node: d.expr, phase: 0, childCount: 0, tag: 0 });
		return;
	}

	// HiddenStdConv / HiddenSubConv — 1 child
	if (kind == NodeKind.HiddenStdConv || kind == NodeKind.HiddenSubConv) {
		const d = node.data as HiddenStdConvData;
		ctx.workStack.push({ node, phase: 1, childCount: 1, tag: TAG_DEFAULT });
		ctx.workStack.push({ node: d.convExpr, phase: 0, childCount: 0, tag: 0 });
		return;
	}

	// ArrayLiteral — keep recursive (side effects: getTemp, emitStmtsLine)
	if (kind == NodeKind.ArrayLiteral) {
		ctx.results.push(genArrayLiteral(g, p, node));
		return;
	}

	// CallExpr — dispatch by call type
	if (kind == NodeKind.CallExpr) {
		discoverCallExpr(g, p, node, ctx);
		return;
	}

	// ObjectLiteral — N children (property values)
	if (kind == NodeKind.ObjectLiteral) {
		const d = node.data as ObjectLiteralData;
		const n = d.properties.length;
		const dest = destOf(ctx, node);
		if (dest != "") {
			const shape = objLitShape(g, node, false);
			const target = objLitTarget(dest, shape);
			if (shape.unionWrapIdx >= 0) emitStmtsLine(p, `${dest}._tag = ${shape.unionWrapIdx};`);
			emitStmtsLine(p, `memset(&${target}, 0, sizeof(${shape.cType}));`);
			claimFieldsInPlace(g, node, objLitFieldsType(node, shape.unionWrapIdx), target, ctx);
		}
		ctx.workStack.push({ node, phase: 1, childCount: n, tag: TAG_DEFAULT });
		// Push children in reverse order
		let i = n - 1;
		while (i >= 0) {
			ctx.workStack.push({ node: d.properties[i], phase: 0, childCount: 0, tag: 0 });
			i -= 1;
		}
		return;
	}

	// NewExpr — constructor call or inline allocation
	if (kind == NodeKind.NewExpr) {
		const d = node.data as NewExprData;
		// Constructor check (reference parity: sfConstructor flag on symbol).
		// If the class has HasConstructor flag, inline alloc + `<Class>_init(this, args)`.
		// Works cross-module via ExportedSymInfo propagation.
		if (d.newCallee.resolvedSym != null && hasFlag(d.newCallee.resolvedSym, SymbolFlag.HasConstructor)) {
			const newType = node.nodeType;
			// Unwrap Ref → inner struct to get the monomorphized C type name
			let cName = "";
			let infoType = newType;
			if (newType != null && newType.kind == TypeKind.Ref && newType.typeReturn != null) {
				cName = getTypeDesc(g, newType.typeReturn);
				infoType = newType.typeReturn;
			} else if (newType != null) {
				cName = getTypeDesc(g, newType);
				infoType = newType;
			} else {
				cName = genExpr(g, p, d.newCallee);
				infoType = null as unknown as Type;
			}
			// Inline allocation + delegate to `<Class>_init(this, args)`. The ctor
			// body lives at module top-level as `<Class>_init` (lifted by
			// `methodToFunction` transform) — no `<Class>_new` wrapper exists any
			// more. This matches the inline pattern already used for class-without-
			// ctor below (line ~960) and Nim's `genObjConstr` parity.
			const initName = classInitCName(cName, ctorNameIndex(node.resolvedSym));
			const routineType: Readonly<Type | null> = node.resolvedSym != null ? node.resolvedSym.symbolType : null;
			const initType = routineType != null && routineType.kind == TypeKind.Function ? routineType : null;
			const allocOnly = d.allocOnly;
			if (initType != null && node.nodeType != null && !allocOnly) declareClassInit(g, initName, ctorImplementation(node.resolvedSym, d.newCallee.resolvedSym), initType, 0);
			if (initType == null && d.newArguments.length > 0) {
				addCGenError(g, `internal: the constructor of '${d.newCallee.resolvedSym.name}' has no parameter types for its arguments at ${node.location.line}:${node.location.column}`, node.location.line, node.location.column);
			}
			// The arguments are evaluated before the object exists, so one that raises leaves nothing to free.
			let initArgs = "";
			for (let ai = 0; ai < d.newArguments.length; ai += 1) {
				const argNode = d.newArguments[ai];
				let argSnippet = genExpr(g, p, argNode);
				if (initType != null && ai + 1 < initType.typeChildren.length && hasNoRuntimeRepr(initType.typeChildren[ai + 1])) {
					dropVoidArg(p, argSnippet, argNode);
					continue;
				}
				if (initType != null && ai + 1 < initType.typeChildren.length) {
					argSnippet = shimCallArg(g, p, argSnippet, initType.typeChildren[ai + 1], argNode, 0, ai);
				}
				initArgs = initArgs + ", " + argSnippet;
			}
			g.labels += 1;
			const newTmp = `_new${g.labels}_`;
			emitProcLocalsLine(p, `${cName}* ${newTmp};`);
			emitStmtsLine(p, `${newTmp} = ${genAllocTyped(g, cName, infoType)};`);
			if (allocOnly) {
				ctx.results.push(newTmp);
				return;
			}
			initArgs = newTmp + initArgs;
			emitStmtsLine(p, `${initName}(${initArgs});`);
			if (!p.suppressRaiseCheck && inferredCallRaises(node)) {
				const counted = g.checkerCtx == null || g.checkerCtx.gcMode == GcMode.Drc;
				const release = counted ? `${node.flags.has(NodeFlag.PlainRelease) ? "msDecref" : "msDecrefCyclic"}(${newTmp}); ` : "";
				emitStmtsLine(p, `if (MS_UNLIKELY(msErr)) { ${release}goto ${raiseTarget(p)}; }`);
			}
			ctx.results.push(newTmp);
			return;
		}
		// Ref-type new: Ref<GenericInstance> → heap-allocate with monomorphized name
		if (node.nodeType != null && node.nodeType.kind == TypeKind.Ref && node.nodeType.typeReturn != null) {
			const innerType = node.nodeType.typeReturn;
			const cType = getTypeDesc(g, innerType);
			if (d.newArguments.length == 0) {
				if (classHasInitFn(innerType)) {
					g.labels += 1;
					const tmp0 = `_new${g.labels}_`;
					emitProcLocalsLine(p, `${cType}* ${tmp0};`);
					emitStmtsLine(p, `${tmp0} = ${genAllocTyped(g, cType, innerType)};`);
					emitClassInitCall(g, p, cType, tmp0);
					ctx.results.push(tmp0);
				} else {
					ctx.results.push(`${genAllocTyped(g, cType, innerType)}`);
				}
			} else {
				pushUnloweredNew(g, ctx, node);
			}
			// Positional args>0 on a ctor-less Ref type used to be emitted inline
			// here; newExprLower now materializes it (alloc + `_init` + field
			// assigns) in the shared transform, so only the 0-arg path remains.
			return;
		}
		// TypeReference eliminated — all types resolved before codegen
		// new Array(N) with typed element type → allocate array with N zero-initialized elements
		if (node.nodeType != null && node.nodeType.kind == TypeKind.Array) {
			const arrType = getTypeDesc(g, node.nodeType);
			if (d.newArguments.length == 1) {
				const sizeExpr = genExpr(g, p, d.newArguments[0]);
				const elemType = node.nodeType.typeReturn != null ? getTypeDesc(g, node.nodeType.typeReturn) : "void*";
				const contentType = getArrayContentType(arrType);
				const tmp = getTemp(p, arrType);
				emitStmtsLine(p, `${tmp.snippet}.len = ${sizeExpr};`);
				const elemOveraligned = node.nodeType.typeReturn != null && mayCarryForeignAlignment(node.nodeType.typeReturn);
				const payloadNew = elemOveraligned ? `msArrayPayloadNewAligned(${tmp.snippet}.len, sizeof(${elemType}), _Alignof(${elemType}))` : `msArrayPayloadNew(${tmp.snippet}.len, sizeof(${elemType}))`;
				emitStmtsLine(p, `${tmp.snippet}.p = (${contentType}*)${payloadNew};`);
				ctx.results.push(tmp.snippet);
			} else {
				ctx.results.push(`(${arrType}){0}`);
			}
			return;
		}
		const calleeName = genExpr(g, p, d.newCallee);
		ensureForwardDecl(g, calleeName);
		// Constructor check already handled at top of NewExpr handler
		if (d.newArguments.length == 0) {
			// No-arg new without constructor: allocate with zero-init
			ctx.results.push(`${genAllocTyped(g, calleeName, node.nodeType)}`);
		} else {
			pushUnloweredNew(g, ctx, node);
		}
		// Positional args>0 fallback used to emit field-by-field assignments
		// here; newExprLower materializes it in the shared transform now, so
		// only the 0-arg path remains.
		return;
	}

	pushUnloweredExpr(g, p, ctx, node);
}

// ===== Discover CallExpr — split by call type =====

function discoverCallExpr(g: CGen, p: CProc, node: Readonly<Node>, ctx: ExprEvalCtx): void {
	const cd = node.data as CallExprData;
	const sym = node.resolvedSym;

	// Phase 5: super(args) → emit ParentClass_init((Parent*)this, args).
	// Reuses the parent's _init function (lifted by methodToFunction).
	// The cast is C-ABI-correct because Phase 4 flattens parent fields into the
	// child struct prefix in field-declaration order (parent first, then child).
	if (cd.callee.kind == NodeKind.Identifier
			&& (cd.callee.data as IdentifierData).name == "super"
			&& cd.callee.resolvedSym != null) {
		const parentCtor = cd.callee.resolvedSym;
		const parentType: Readonly<Type | null> = parentCtor.symbolType;
		if (parentType == null || parentType.kind != TypeKind.Function) {
			addCGenError(g, `internal: super() reached codegen without a parent constructor signature at ${node.location.line}:${node.location.column}`, node.location.line, node.location.column);
			return;
		}
		const parentThis = parentType.typeChildren[0];
		const parentName = getTypeDesc(g, parentThis.kind == TypeKind.Ref && parentThis.typeReturn != null ? parentThis.typeReturn : parentThis);
		if (parentName != "") {
			const parentInitName = classInitCName(parentName, ctorNameIndex(parentCtor));
			declareClassInit(g, parentInitName, ctorImplementation(parentCtor, parentThis.kind == TypeKind.Ref && parentThis.typeReturn != null ? parentThis.typeReturn.sym : parentThis.sym), parentType, parentCtor.mutatedParams);
			if (p.params.length == 0) {
				addCGenError(g, `internal: super() in '${p.name}' has no receiver parameter at ${node.location.line}:${node.location.column}`, node.location.line, node.location.column);
				return;
			}
			let argList = `(${parentName}*)${paramCName(p.params[0], 0)}`;
			let ai = 0;
			while (ai < cd.arguments.length) {
				const argSnippet = genExpr(g, p, cd.arguments[ai]);
				argList = argList + ", " + (ai + 1 < parentType.typeChildren.length ? shimCallArg(g, p, argSnippet, parentType.typeChildren[ai + 1], cd.arguments[ai], parentCtor.mutatedParams, ai + 1) : argSnippet);
				ai += 1;
			}
			ctx.results.push(`${parentInitName}(${argList})`);
			return;
		}
	}

	// extern from "c_name" — useHeader propagates #include to consuming module.
	// Runtime externs (no headerPath) already have headers always included (system.h, core/*.h).
	// User externs (with headerPath) get their @include propagated to this module.
	//
	// IMPORTANT: nativeName is overloaded — it's the FFI symbol for extern functions
	// AND the mangled C local name for ordinary variables (set in statements.ms when
	// hoisting decls). Without the SymbolKind guard, a stored closure call like
	// `const f: (n) => N = arrow; f(10)` would be miscompiled as a native FFI call,
	// emitting `f_1_(10)` instead of dispatching through genClosureCall.
	if (sym != null && sym.nativeName != ""
		&& callMagicOf(sym) == CallMagic.None
		&& sym.symbolKind != SymbolKind.Variable
		&& sym.symbolKind != SymbolKind.Temp
		&& sym.symbolKind != SymbolKind.Parameter
		&& sym.symbolKind != SymbolKind.Property) {
		useHeader(g, sym);
		ctx.results.push(emitNativeCall(g, p, sym.nativeName, cd.arguments, sym));
		return;
	}

	// Overloaded call — args only, name resolved during Emit
	if (sym != null && sym.overloads != null && sym.overloads.length > 0) {
		const n = cd.arguments.length;
		ctx.workStack.push({ node, phase: 1, childCount: n, tag: TAG_CALL_OVERLOAD });
		let i = n - 1;
		while (i >= 0) {
			ctx.workStack.push({ node: cd.arguments[i], phase: 0, childCount: 0, tag: 0 });
			i -= 1;
		}
		return;
	}

	// Reference parity: closure call generation (standard reference patterns)
	// routes closure calls to a separate handler, direct calls to prefix calls.
	// Closure calls never generate forward declarations.
	// closureCallMarker sets isDirectCall=false for closure-typed callees.
	if (!cd.isDirectCall) {
		// TAG_CALL_CLOSURE: callee + args, handled by genClosureCall inline
		const n = 1 + cd.arguments.length;
		ctx.workStack.push({ node, phase: 1, childCount: n, tag: TAG_CALL_CLOSURE });
		let i = cd.arguments.length - 1;
		while (i >= 0) {
			ctx.workStack.push({ node: cd.arguments[i], phase: 0, childCount: 0, tag: 0 });
			i -= 1;
		}
		ctx.workStack.push({ node: cd.callee, phase: 0, childCount: 0, tag: 0 });
		return;
	}

	// TAG_CALL_DIRECT: callee + args
	const n = 1 + cd.arguments.length;
	ctx.workStack.push({ node, phase: 1, childCount: n, tag: TAG_CALL_DIRECT });
	let i = cd.arguments.length - 1;
	while (i >= 0) {
		ctx.workStack.push({ node: cd.arguments[i], phase: 0, childCount: 0, tag: 0 });
		i -= 1;
	}
	ctx.workStack.push({ node: cd.callee, phase: 0, childCount: 0, tag: 0 });
}

// ===== Emit phase: combine child results =====

function emitExpr(g: CGen, p: CProc, node: Readonly<Node>, item: Readonly<ExprStackItem>, ctx: ExprEvalCtx): void {
	const kind = node.kind;
	const cc = item.childCount;
	const tag = item.tag;

	// BinaryExpr
	if (kind == NodeKind.BinaryExpr) {
		const left = peekResult(ctx, cc, 0);
		const right = peekResult(ctx, cc, 1);
		truncResults(ctx, cc);
		const d = node.data as BinaryExprData;
		if (d.operator == "=" && d.left.kind == NodeKind.MemberExpr) {
			const md = d.left.data as MemberExprData;
			const ut = peelToStructOrUnion(md.object.nodeType);
			const isEnumDiscWrite = ut != null && ut.kind == TypeKind.Union && isDiscriminatedUnion(ut) && getDiscriminantName(ut) == md.property
				&& enumTagMembers(g, node, ut).length > 0;
			if (ut != null && ut.kind == TypeKind.Union && isRealDiscriminatedUnion(ut) && (literalDiscriminantOf(ut) == md.property || isEnumDiscWrite)) {
				addCGenError(g, `internal: write to the discriminant '${md.property}' of '${typeDisplayNameUnprofiled(ut)}' reached codegen at ${node.location.line}:${node.location.column}`, node.location.line, node.location.column);
			}
		}
		if (d.operator == "=" && d.left.kind == NodeKind.MemberExpr) {
			const md = d.left.data as MemberExprData;
			if (unstoredLiteral(g, md.object, md.property) != "") {
				ctx.results.push(`((void)${left}, ${right})`);
				return;
			}
		}
		let finalRight = right;
		if (d.operator == "=" && d.left.nodeType != null && d.right.nodeType != null
				&& d.left.kind != NodeKind.MemberExpr && d.left.kind != NodeKind.ArrayAccess) {
			// For assignment LHS, prefer the variable's declared type over narrowed nodeType.
			// Parity: genAsgn uses the declared type (symbol type, never narrowed).
			// Our checker stores narrowed types on nodeType, so we read resolvedSym.symbolType.
			// Skip for MemberExpr/ArrayAccess — C knows the struct field type; our nodeType
			// may be wrong (e.g. msClosure instead of the actual field type).
			let leftType = d.left.nodeType;
			if (d.left.resolvedSym != null && d.left.resolvedSym.symbolType != null) {
				leftType = d.left.resolvedSym.symbolType;
			}
			// Unwrap Var<T> (out params) — assignment targets the inner value, not the pointer
			if (leftType != null && leftType.kind == TypeKind.Var && leftType.typeReturn != null) {
				leftType = leftType.typeReturn;
			}
			const leftCType = getTypeDesc(g, leftType);
			const rightCType = getTypeDesc(g, d.right.nodeType);
			if (leftCType != rightCType && leftCType != "void*" && rightCType != "void") {
				const destIsPtr = leftCType.indexOf("*") >= 0;
				const srcIsPtr = rightCType.indexOf("*") >= 0;
				if (destIsPtr == srcIsPtr) {
					finalRight = `((${leftCType})(${right}))`;
				}
			}
		}
		// Null assignment to value type: x = MS_NIL → zero-init.
		// Structs/arrays: memset(&x, 0, sizeof(Type)).
		// Numerics: x = 0 (MS_NIL is void*, incompatible with int/float in C).
		if (d.operator == "=" && (finalRight == "MS_NIL" || finalRight == "NULL" || finalRight == "((void*)0)")) {
			const lt = d.left.nodeType;
			if (lt != null && (isNilableValueType(lt) || lt.kind == TypeKind.Span)) {
				const cType = getTypeDesc(g, lt);
				ctx.results.push(`memset(&(${left}), 0, sizeof(${cType}))`);
				return;
			}
			if (lt != null && (isIntegerType(lt) || isFloatType(lt))) {
				ctx.results.push(`(${left} = 0)`);
				return;
			}
		}
		// String += rewritten by stringOpLower → msStringAppend(&s, t) before codegen.
		// Struct equality handled by operatorLower → TypeName_eq() (reference parity).
		// No memcmp fallback needed — codegen never sees interface === interface.
		// Modulo on doubles requires fmod() in C (% is integer-only)
		// Integer types (int32, int64 etc.) keep native %
		if (d.operator == "%") {
			const lt = d.left.nodeType;
			const rt = d.right.nodeType;
			const isInt = lt != null && isIntegerType(lt) && !(rt != null && (isFloatType(rt) || rt.kind == TypeKind.Number));
			if (!isInt) {
				ctx.results.push(`fmod(${left}, ${finalRight})`);
				return;
			}
		}
		if (d.operator == ">>>") {
			ctx.results.push(genLogicalShr(g, node, d.left.nodeType, left, finalRight));
			return;
		}
		if ((d.operator == "<<" || d.operator == ">>") && isShiftOperand(d.left.nodeType)) {
			ctx.results.push(genShift(g, node, d.operator, d.left.nodeType, left, finalRight));
			return;
		}
		if ((d.operator == "<<=" || d.operator == ">>=" || d.operator == ">>>=") && integerTypeOf(d.left.nodeType) != null) {
			ctx.results.push(genShiftAssign(d.operator, d.left.nodeType, left, finalRight));
			return;
		}
		if (d.operator == "**" || d.operator == "**=") {
			addCGenError(g, `internal: '${d.operator}' reached codegen at ${node.location.line}:${node.location.column}; injectIntChecks lowers it`, node.location.line, node.location.column);
			ctx.results.push("0");
			return;
		}
		if (d.operator == "instanceof") {
			if (g.checkerCtx != null && g.checkerCtx.gcMode == GcMode.Manual) {
				addCGenError(g, "instanceof requires RTTI, unavailable under --mm=manual", 0, 0);
				ctx.results.push("false");
				return;
			}
			let target: Readonly<Type | null> = d.right.resolvedSym != null ? d.right.resolvedSym.symbolType : d.right.nodeType;
			if (target != null && target.kind == TypeKind.Ref && target.typeReturn != null) target = target.typeReturn;
			if (target == null || target.kind != TypeKind.Struct) {
				const pn = g.currentProc != null ? g.currentProc.name : "<toplevel>";
				addCGenError(g, "internal: instanceof RHS did not resolve to a class type in " + g.modulePath + " proc " + pn, 0, 0);
				ctx.results.push("false");
				return;
			}
			ctx.results.push(`msIsInstance(${left}, ${typeInfoRef(g, target)})`);
			return;
		}
		const cOp = mapBinaryOp(g, d.operator);
		const narrowC = subIntTypeDesc(g, node.nodeType);
		if (narrowC != "" && isWrappingArithOp(d.operator)) {
			ctx.results.push(`((${narrowC})((uint32_t)(${left}) ${cOp} (uint32_t)(${finalRight})))`);
			return;
		}
		if (narrowC != "" && (d.operator == "/" || d.operator == "%")) {
			ctx.results.push(`((${narrowC})(${left} ${cOp} ${finalRight}))`);
			return;
		}
		if (subIntTypeDesc(g, d.left.nodeType) != "" && (d.operator == "+=" || d.operator == "-=" || d.operator == "*=")) {
			ctx.results.push(`(${left} ${cOp} (uint32_t)(${finalRight}))`);
			return;
		}
		ctx.results.push(`(${left} ${cOp} ${finalRight})`);
		return;
	}

	// UnaryExpr
	if (kind == NodeKind.UnaryExpr) {
		const operand = peekResult(ctx, cc, 0);
		truncResults(ctx, cc);
		const d = node.data as UnaryExprData;
		if (d.unaryOp == "typeof") {
			ctx.results.push(genTypeofExpr(g, d.operand, operand));
			return;
		}
		const narrowUnary = subIntTypeDesc(g, node.nodeType);
		if (narrowUnary != "" && (d.unaryOp == "-" || d.unaryOp == "~")) {
			ctx.results.push(`((${narrowUnary})(${d.unaryOp}(${operand})))`);
			return;
		}
		ctx.results.push(`(${d.unaryOp}(${operand}))`);
		return;
	}

	// UpdateExpr
	if (kind == NodeKind.UpdateExpr) {
		const operand = peekResult(ctx, cc, 0);
		truncResults(ctx, cc);
		const d = node.data as UpdateExprData;
		if (d.isPrefix) {
			ctx.results.push(`(${d.updateOp}${operand})`);
		} else {
			ctx.results.push(`(${operand}${d.updateOp})`);
		}
		return;
	}

	// MemberExpr
	if (kind == NodeKind.MemberExpr) {
		let obj = peekResult(ctx, cc, 0);
		truncResults(ctx, cc);
		const d = node.data as MemberExprData;

		// Module namespace access: ns.X → emit the resolved symbol's mangled name
		if (d.object.resolvedSym != null && d.object.resolvedSym.symbolKind == SymbolKind.Module) {
			const nsSym = node.resolvedSym;
			if (nsSym != null && nsSym.symbolKind == SymbolKind.Function) {
				const fnName = mangledFunctionName(g.emissionFacts.moduleNameRoots!, nsSym, referenceName(nsSym, d.property), nsSym.overloadIdx);
				ensureCrossModuleProto(g, fnName, nsSym.symbolType, nsSym);
				ctx.results.push(fnName);
			} else if (nsSym != null && isTypeSymbol(nsSym)) {
				ctx.results.push(mangledGlobalName(g.emissionFacts.moduleNameRoots!, nsSym, referenceName(nsSym, d.property)));
			} else if (nsSym != null) {
				// Constants/variables: module-qualified name so the extern matches
				// the defining module's declaration. Property name is the original
				// identifier post-alias-unwrap (handled inside mangledGlobalName).
				const sName = mangledGlobalName(g.emissionFacts.moduleNameRoots!, nsSym, referenceName(nsSym, d.property));
				if (node.nodeType != null && !nameSetHas(g.declaredGlobals, sName)) {
					const cType = getTypeDesc(g, node.nodeType);
					const constQual = isSolanaReadonlyDataConst(g, nsSym) ? "const " : "";
					const exportedArray = exportedConstArrayType(nsSym);
					if (exportedArray != null) {
						addLine(sec(g, CSection.GlobalVars), `extern ${globalDeclaration(g, nsSym, "", constQual + getTypeDesc(g, exportedArray.typeReturn), `${sName}[${exportedArray.typeValue}]`)};`);
					} else {
						addLine(sec(g, CSection.GlobalVars), `extern ${globalDeclaration(g, nsSym, threadStorageOf(nsSym), constQual + cType, sName)};`);
					}
					nameSetAdd(g.declaredGlobals, sName);
				}
				ctx.results.push(exportedConstArrayType(nsSym) != null && node.nodeType != null ? `(*(const ${getTypeDesc(g, node.nodeType)}*)${sName})` : sName);
			} else {
				ctx.results.push(safeName(d.property));
			}
			return;
		}

		// Static property access: emit global variable name (ClassName.prop → ClassName__prop)
		if (node.resolvedSym != null && hasFlag(node.resolvedSym, SymbolFlag.Static)) {
			const staticCName = staticFieldCName(g.emissionFacts.moduleNameRoots!, node.resolvedSym);
			// Declared in every module that reads it. The owning module also defines
			// it, and an extern next to the definition is legal C — so this needs no
			// knowledge of which module we are in, which a prelude symbol cannot give.
			const externKey = "extern:" + staticCName;
			if (!nameSetHas(g.declaredProcs, externKey)) {
				nameSetAdd(g.declaredProcs, externKey);
				const sType = node.nodeType != null ? getTypeDesc(g, node.nodeType) : getTypeDesc(g, node.resolvedSym.symbolType);
				addLine(sec(g, CSection.ProcHeaders), `extern ${sType} ${staticCName};`);
			}
			ctx.results.push(staticCName);
			return;
		}

		// Ref array access returns void* — cast to element type for member access
		// Reference parity: record field access via dot notation
		if (d.object.nodeType != null && isRefArrayAccessCall(g, d.object)) {
			const elemTypeDesc = getTypeDesc(g, d.object.nodeType);
			if (elemTypeDesc != "void*" && elemTypeDesc != "void") {
				let prop = d.property;
				if (prop == "length" || prop == "byteLength") prop = "len";
				else prop = mangleFieldName(prop);
				// Class/ref types: msRefArray stores void*, cast to typed ptr, use ->
				// Value struct types: typed array macro returns struct value directly, use .
				if (isPointerType(d.object.nodeType)) {
					ctx.results.push(`((${elemTypeDesc})${obj})->${prop}`);
				} else {
					ctx.results.push(`${obj}.${prop}`);
				}
				return;
			}
		}
		// Pre-formatted property (e.g. "p->data" from nativeLower) — emit raw
		if (findChar(d.property, ">") >= 0) {
			ctx.results.push(`${obj}.${d.property}`);
			return;
		}
		const unstored = unstoredLiteral(g, d.object, d.property);
		if (unstored != "") {
			ctx.results.push(`((void)(${obj}), ${unstored})`);
			return;
		}
		// .length/.byteLength → .len for runtime types (arrays, spans); a string's byte count is msStrLen
		// SizedArray: compile-time constant size (no .len field in C struct)
		if (d.property == "length" || d.property == "byteLength" || d.property == "len") {
			const objType = d.object.nodeType != null ? peelTransparentInstance(d.object.nodeType) : null;
			if (objType != null && isStringLike(objType)) {
				ctx.results.push(`msStrLen(${obj})`);
				return;
			}
		}
		if (d.property == "length" || d.property == "byteLength") {
			const objType = d.object.nodeType != null ? peelTransparentInstance(d.object.nodeType) : null;
			if (objType != null && objType.kind == TypeKind.SizedArray) {
				ctx.results.push(String(objType.typeValue));
				return;
			}
			const isRuntimeType = objType != null && (objType.kind == TypeKind.Array
				|| objType.kind == TypeKind.Span);
			if (isRuntimeType) {
				ctx.results.push(obj + ".len");
				return;
			}
		}
		const field = mangleFieldName(d.property);
		// Class/ref types are pointers — use -> for member access
		// Check nodeType first, then resolvedSym.symbolType for identifiers
		let objIsPtr = (d.object.nodeType != null && isPointerType(d.object.nodeType));
		if (!objIsPtr && d.object.kind == NodeKind.Identifier) {
			const idSym = d.object.resolvedSym;
			if (idSym != null && idSym.symbolType != null && isPointerType(idSym.symbolType)) {
				objIsPtr = true;
			}
		}
		// Discriminated union: tag field → _tag, variant fields → v<N>.field
		// Unwrap Ref<Union>/GenericInstance for field access (e.g.
		// `Result<T, E> = Ref<ResultData<T, E>>` chains Ref → GI → Union).
		let objType = d.object.nodeType != null ? d.object.nodeType
			: (d.object.resolvedSym != null ? d.object.resolvedSym.symbolType : null);
		objType = peelToStructOrUnion(objType);
		// Route through `v<N>` ONLY when this is actually a discriminated union.
		// `isRealDiscriminatedUnion` rejects `T | null` nullable patterns
		// (which collapse to bare `T*` in C) and accidental
		// `Union(Ref<X>, Ref<X>)` shapes that lack discriminator semantics.
		if (objType != null && objType.kind == TypeKind.Union && isRealDiscriminatedUnion(objType)) {
			const acc = objIsPtr ? "->" : ".";
			const mainDeclTy = duDeclaredUnionOfObject(d.object);
			const litDisc = literalDiscriminantOf(objType);
			if (litDisc != "" && litDisc == d.property) {
				ctx.results.push(discriminantFromTag(g, p, node, mainDeclTy != null ? mainDeclTy : objType, litDisc, `${obj}${acc}_tag`));
				return;
			}
			if (isDiscriminatedUnion(objType) && getDiscriminantName(objType) == d.property) {
				const enumDeclTy = mainDeclTy != null && isDiscriminatedUnion(mainDeclTy) ? mainDeclTy : objType;
				ctx.results.push(enumDiscriminantFromTag(g, p, node, enumDeclTy, `${obj}${acc}_tag`));
				return;
			}
			// Variant field access: s.radius → s.v<N>.radius.
			// objType may be a flow-NARROWED sub-union (subset of the declared union) whose
			// child indexes are a different index space than the declared union's v<N>
			// slots — map the matching child back to the declared union by identity.
			// Order: sub-union identity map → checker stamp → by-name (sound only for
			// unique / same-offset shared fields, which the checker now enforces).
			let varIdx = -1;
			if (mainDeclTy != null && mainDeclTy != objType) {
				const subIdx = findVariantByFieldNameUnprofiled(objType, d.property);
				if (subIdx >= 0) varIdx = duVariantIndexOfType(mainDeclTy, objType.typeChildren[subIdx]);
			}
			if (varIdx < 0 && node.resolvedSym != null && node.resolvedSym.duVariantSlot > 0) {
				varIdx = node.resolvedSym.duVariantSlot - 1;
			}
			if (varIdx < 0) varIdx = findVariantByFieldNameUnprofiled(objType, d.property);
			if (varIdx >= 0) {
				ctx.results.push(`${obj}${acc}v${varIdx}${variantSlotAccess(mainDeclTy != null ? mainDeclTy : objType, varIdx)}${field}`);
				return;
			}
		}
		// Narrowed-variant field access: when the checker narrows a Union down to a
		// specific variant (guarded if / match arm), the object's nodeType is that
		// VARIANT STRUCT while the C memory is still the union wrapper. Recover the
		// declared union from the object's symbol and map the narrowed variant back
		// to its v<N> slot BY IDENTITY — never by field name (offset-blind).
		let walkObj: Readonly<Node> | null = d.object;
		while (walkObj != null && walkObj.kind == NodeKind.HiddenDeref) {
			// HiddenDerefData and ExprStmtData are both `{ expr: Node }` —
			// the latter is already imported here and is the canonical alias
			// other HiddenDeref consumers use elsewhere in this file.
			walkObj = (walkObj.data as ExprStmtData).expr;
		}
		if (walkObj != null && walkObj.resolvedSym != null
				&& (walkObj.kind == NodeKind.Identifier || walkObj.kind == NodeKind.MemberExpr)) {
			let declTy: Readonly<Type | null> = walkObj.resolvedSym.symbolType;
			while (declTy != null && (declTy.kind == TypeKind.Ref || declTy.kind == TypeKind.Borrow) && declTy.typeReturn != null) {
				declTy = declTy.typeReturn;
			}
			declTy = peelToStructOrUnion(declTy);
			// Same DU-only filter as the main path.
			if (declTy != null && declTy.kind == TypeKind.Union && isRealDiscriminatedUnion(declTy)) {
				const isLitDisc = literalDiscriminantOf(declTy) == d.property;
				const discSuffix = !isLitDisc && isDiscriminatedUnion(declTy) && getDiscriminantName(declTy) == d.property ? "_tag" : "";
				let declVarIdx = -1;
				if (objType != null && objType.kind == TypeKind.Struct) {
					declVarIdx = duVariantIndexOfType(declTy, objType);
				}
				if (declVarIdx < 0 && node.resolvedSym != null && node.resolvedSym.duVariantSlot > 0) {
					declVarIdx = node.resolvedSym.duVariantSlot - 1;
				}
				if (declVarIdx < 0 && isLitDisc) {
					addCGenError(g, `internal: discriminant '${d.property}' of '${typeDisplayNameUnprofiled(declTy)}' read through a narrowed variant with no slot at ${node.location.line}:${node.location.column}`, node.location.line, node.location.column);
				}
				if (declVarIdx < 0 && !isLitDisc) declVarIdx = findVariantByFieldNameUnprofiled(declTy, d.property);
				if (declVarIdx >= 0 && walkObj.kind == NodeKind.MemberExpr) {
					// Chained access (m.lifecycle.condition): the object snippet is already
					// emitted correctly — just route through the variant slot.
					if (discSuffix != "") {
						ctx.results.push(enumDiscriminantFromTag(g, p, node, declTy, `${obj}${objIsPtr ? "->" : "."}${discSuffix}`));
						return;
					}
					ctx.results.push(`${obj}${objIsPtr ? "->" : "."}v${declVarIdx}${variantSlotAccess(declTy, declVarIdx)}${field}`);
					return;
				}
				if (declVarIdx >= 0) {
					// `obj` may already wrap the identifier in `(*x)` via HiddenDeref;
					// regenerate the raw C name to avoid double-deref like `(*(*r))`.
					const idData = walkObj.data as IdentifierData;
					const rawName = idData.name;
					const idSym = walkObj.resolvedSym;
					const safe = safeName(rawName);
					let cName = "";
					const localSymName = lookupLocalSymName(p, idSym);
					if (localSymName != "") {
						cName = localSymName;
					} else if (idSym != null && idSym.nativeName != "") {
						cName = idSym.nativeName;
					} else if (isModuleGlobalVar(idSym)) {
						cName = mangledGlobalName(g.emissionFacts.moduleNameRoots!, idSym, referenceName(idSym, rawName));
					} else {
						const mapped = lookupLocalName(p, safe);
						cName = mapped != "" ? mapped : safe;
					}
				// If the symbol is passed by pointer in C, use `->`; otherwise
				// direct dot access. Three paths produce a pointer:
				//   1. Reference type (Ref/Ptr/Borrow): isPointerType is true
				//   2. Large value-type param: tracked via `isIndirectRef`
				//   3. Local hoisted via `&temp` for borrow: tracked via
				//      `isIndirectRef`
				// Pointer-ness is asked of the DECLARED type (symbolType), never
				// the flow-narrowed nodeType: narrowing selects which variant slot
				// is read, it does not move the base into pointer storage — but a
				// narrowed variant IS Ref-repr, so asking nodeType made value-storage
				// locals emit `->` on a union struct ("member reference type ... is
				// not a pointer"). Field resolution uses the narrowed type above;
				// access syntax uses where the value lives.
				const ptrType = idSym != null && isPointerType(idSym.symbolType);
					const indirect = isIndirectRef(p, idSym, rawName);
					const acc2 = (ptrType || indirect) ? "->" : ".";
					if (discSuffix != "") {
						ctx.results.push(enumDiscriminantFromTag(g, p, node, declTy, `${cName}${acc2}${discSuffix}`));
						return;
					}
					ctx.results.push(`${cName}${acc2}v${declVarIdx}${variantSlotAccess(declTy, declVarIdx)}${field}`);
					return;
				}
			}
		}
		if (walkObj != d.object) {
			// HiddenDeref peels exactly ONE pointer level — the emitted operand
			// is a pointer iff the deref node's own type still is (Var<Ref<T>>).
			objIsPtr = d.object.nodeType != null && isPointerType(d.object.nodeType);
		}
		if (objIsPtr) {
			ctx.results.push(`${obj}->${field}`);
		} else {
			ctx.results.push(`${obj}.${field}`);
		}
		return;
	}

	// ArrayAccess — after nativeLower, only untyped/raw accesses reach here
	if (kind == NodeKind.ArrayAccess) {
		const arr = peekResult(ctx, cc, 0);
		const idx = peekResult(ctx, cc, 1);
		truncResults(ctx, cc);
		ctx.results.push(`${arr}[${idx}]`);
		return;
	}

	// ConditionalExpr
	if (kind == NodeKind.ConditionalExpr) {
		const cond = peekResult(ctx, cc, 0);
		const cons = peekResult(ctx, cc, 1);
		const alt = peekResult(ctx, cc, 2);
		truncResults(ctx, cc);
		ctx.results.push(`(${cond} ? ${cons} : ${alt})`);
		return;
	}

	// TypeAssertion
	if (kind == NodeKind.TypeAssertion) {
		const expr = peekResult(ctx, cc, 0);
		truncResults(ctx, cc);
		const d = node.data as TypeAssertionData;

		if (node.flags.has(NodeFlag.ObjCheck) && node.nodeType != null) {
			const checkedRef = node.nodeType.kind == TypeKind.Union ? unwrapRefNullUnion(node.nodeType) : node.nodeType;
			const checkedClass = checkedRef != null && checkedRef.kind == TypeKind.Ref ? checkedRef.typeReturn : null;
			if (checkedClass == null || (checkedClass.kind != TypeKind.Struct && checkedClass.kind != TypeKind.GenericInstance)) {
				addCGenError(g, "internal: checked conversion `as " + d.asType + "` has no class target at " + g.modulePath + ":" + node.location.line.toString(), node.location.line, node.location.column);
				ctx.results.push("MS_NIL");
				return;
			}
			if (checkedClass.sym == null || !hasFlag(checkedClass.sym!, SymbolFlag.ImportC)) {
				ctx.results.push(`((${getTypeDesc(g, node.nodeType)})msObjDownConv((void*)(${expr}), ${typeInfoRef(g, checkedClass)}))`);
				return;
			}
		}

		const litTarget = node.nodeType != null && node.flags.has(NodeFlag.ConvCheck) ? litSetPayload(node.nodeType) : null;
		if (litTarget != null && node.nodeType != null) {
			const from = d.asExpr != null ? d.asExpr.nodeType : null;
			if (!isMaybeType(node.nodeType) && from != null && !isMaybeType(from) && litSourceFits(from, litTarget)) {
				ctx.results.push(litConvCall(g, expr, litTarget));
				return;
			}
			if (isMaybeType(node.nodeType) && from != null && isMaybeType(from) && from.typeReturn != null && litSourceFits(from.typeReturn, litTarget)) {
				const targetC = getTypeDesc(g, node.nodeType);
				g.labels += 1;
				const tmp = `_mconv${g.labels}_`;
				emitProcLocalsLine(p, `${getTypeDesc(g, from)} ${tmp};`);
				emitStmtsLine(p, `${tmp} = ${expr};`);
				ctx.results.push(`(${tmp}.present ? (${targetC}){.value=${litConvCall(g, `${tmp}.value`, litTarget)}, .present=true} : (${targetC}){0})`);
				return;
			}
			addCGenError(g, "internal: checked `as " + d.asType + "` into a string-literal union reached codegen from " + (from != null ? typeDisplayNameUnprofiled(from) : "an untyped value") + " at " + g.modulePath + ":" + node.location.line.toString(), node.location.line, node.location.column);
			ctx.results.push("MS_NIL");
			return;
		}

		// Identity cast — src and target have the same C type. Fires at the top
		// so it short-circuits every downstream case (Union narrow, Union wrap,
		// nilable reinterpret, fallback cast). Common after monomorphization and
		// whenever the checker propagates the target type into the inner
		// expression (e.g., ObjectLiteral under `{...} as Union` already emits
		// the outer Union via its own self-wrap path).
		// Reference parity: the reference's genConv does the same via
		// `ignoreConv(e) → expr(p, e[1], d)` before calling genSomeCast.
		const srcType = (d.asExpr != null) ? d.asExpr.nodeType : null;
		if (srcType != null && node.nodeType != null) {
			if (getTypeDesc(g, srcType) == getTypeDesc(g, node.nodeType)) {
				ctx.results.push(expr);
				return;
			}
		}

		if (srcType != null && srcType.kind == TypeKind.Union && node.nodeType != null
			&& srcType.typeChildren != null && unwrapRefNullUnion(srcType) == null) {
			getTypeDesc(g, srcType);
			const targetDesc = getTypeDesc(g, node.nodeType);
			for (let vi = 0; vi < srcType.typeChildren.length; vi += 1) {
				const variant = srcType.typeChildren[vi];
				if (variant != null && getTypeDesc(g, variant) == targetDesc) {
					addCGenError(g, "internal: `as " + d.asType + "` from a union to its member " + vi.toString() + " reached codegen unprojected at " + g.modulePath + ":" + node.location.line.toString(), node.location.line, node.location.column);
					ctx.results.push("MS_NIL");
					return;
				}
			}
		}

		// Case 2: Target is Union → wrap object literal into variant
		// `{ field: val } as UnionType` → `(Union){ .vN = (Union_vN){ .field = val } }`
		if (node.nodeType != null && node.nodeType.kind == TypeKind.Union) {
			const unionType = node.nodeType;
			const unionName = getTypeDesc(g, unionType);
			let varIdx = -1;
			if (srcType != null && srcType.kind == TypeKind.Struct && srcType.typeNames != null) {
				varIdx = srcType.typeChildren != null ? findUnionVariant(unionType, srcType.typeNames, srcType.typeChildren) : findUnionVariant(unionType, srcType.typeNames, []);
			}
			if (varIdx < 0 && d.asExpr != null && d.asExpr.kind == NodeKind.ObjectLiteral) {
				const litData = d.asExpr.data as ObjectLiteralData;
				if (litData.keys != null && litData.keys.length > 0) {
					const keyArr: string[] = [];
					const typeArr: Cursor<Readonly<Type>>[] = [];
					for (let ki = 0; ki < litData.keys.length; ki += 1) {
						keyArr.push(litData.keys[ki]);
						if (ki < litData.properties.length && litData.properties[ki] != null && litData.properties[ki].nodeType != null) {
							typeArr.push(litData.properties[ki].nodeType);
						}
					}
					varIdx = findUnionVariant(unionType, keyArr, typeArr);
				}
			}
			if (varIdx >= 0) {
				const varName = `${unionName}_v${varIdx}`;
				// Pointer-based reinterpret: `{ ... } as unknown as Union` (the TS
				// escape-hatch pattern) doesn't propagate target type into the
				// ObjectLiteral, so `expr`'s C type may be an anonymous struct
				// with variant-compatible layout but different C type name. Direct
				// `.vN = expr` would fail C's type check. Reinterpret reads the
				// bytes. Safe here because Case 0 above already handled the
				// same-outer-Union case — srcType here is never Union.
				ctx.results.push(`(${unionName}){ ._tag = ${varIdx}, .v${varIdx} = *(${varName}*)&(${expr}) }`);
				return;
			}
			// Empty object literal (e.g., {} as DocData for Nil/HardLine variants)
			if (d.asExpr != null && d.asExpr.kind == NodeKind.ObjectLiteral) {
				ctx.results.push(`(${unionName}){ ._tag = -1 }`);
				return;
			}
		}

		// Standard reference implementation: generate typed function pointer cast
		// from nodeType (the callee's Function type). Codegen-only concern.
		// (Identity short-circuit already fired at top of TypeAssertion.)
		let targetType = "";
		if (node.nodeType != null) {
			targetType = getTypeDesc(g, node.nodeType);
		} else {
			targetType = mangle(d.asType);
		}
		// Value types (structs) can't be directly C-cast. Use pointer reinterpret.
		if (node.nodeType != null && isNilableValueType(node.nodeType)
			&& d.asExpr != null && d.asExpr.nodeType != null && isNilableValueType(d.asExpr.nodeType)) {
			const fromCarrier = d.asExpr.nodeType;
			if (isMaybeType(node.nodeType) && isMaybeType(fromCarrier) && node.nodeType.typeReturn != null && fromCarrier.typeReturn != null
				&& getTypeDesc(g, node.nodeType.typeReturn) != getTypeDesc(g, fromCarrier.typeReturn)) {
				addCGenError(g, "internal: `as " + d.asType + "` from " + typeDisplayNameUnprofiled(fromCarrier) + " to " + typeDisplayNameUnprofiled(node.nodeType) + " reached codegen as a reinterpret of one carrier as another at " + g.modulePath + ":" + node.location.line.toString(), node.location.line, node.location.column);
				ctx.results.push("MS_NIL");
				return;
			}
			ctx.results.push(`(*(${targetType}*)&(${expr}))`);
			return;
		}
		// Value-struct → Ref/Ptr cast (e.g. test pattern `{} as unknown as Class`):
		// source is a stack struct, target a pointer. Take address-of and
		// reinterpret. Nim's `genCast` (ccgexprs.nim:2562) uses a C union for
		// equivalent value↔pointer casts; ours is simpler and produces a
		// stable stack address (zeroed for empty `{}`) instead of arbitrary
		// struct bytes-as-pointer. Without this, codegen emits `((T*)structVal)`
		// which clang rejects (pointer cast operand must be pointer/integer).
		if (node.nodeType != null && isPointerType(node.nodeType)
			&& d.asExpr != null && d.asExpr.nodeType != null
			&& isNilableValueType(d.asExpr.nodeType) && !isPointerType(d.asExpr.nodeType)) {
			ctx.results.push(`((${targetType})&(${expr}))`);
			return;
		}
		if (node.nodeType != null && isPointerType(node.nodeType)
			&& srcType != null && srcType.kind == TypeKind.Span) {
			ctx.results.push(`((${targetType})(${expr}).data)`);
			return;
		}
		ctx.results.push(`((${targetType})${expr})`);
		return;
	}

	// SpreadExpr
	if (kind == NodeKind.SpreadExpr) {
		const inner = peekResult(ctx, cc, 0);
		truncResults(ctx, cc);
		ctx.results.push("/* spread */ " + inner);
		return;
	}

	// HiddenDeref
	if (kind == NodeKind.HiddenDeref) {
		const inner = peekResult(ctx, cc, 0);
		truncResults(ctx, cc);
		const hd = node.data as ExprStmtData;
		const viewType = hd.expr.kind == NodeKind.Identifier && hd.expr.resolvedSym != null ? hd.expr.resolvedSym.symbolType : hd.expr.nodeType;
		if (borrowIsPointer(g, viewType)) {
			ctx.results.push(inner);
			return;
		}
		if (isRefArrayAccessCall(g, hd.expr) && hd.expr.nodeType != null) {
			const elemDesc = getTypeDesc(g, hd.expr.nodeType);
			if (elemDesc != "void*" && elemDesc != "void") {
				if (isPointerType(hd.expr.nodeType)) {
					// Ref element: cast void* to typed ptr, deref to struct value
					ctx.results.push(`(*(${elemDesc})${inner})`);
				} else {
					// Value struct element: macro returns struct value, no deref needed
					ctx.results.push(inner);
				}
				return;
			}
		}
		ctx.results.push(`(*${inner})`);
		return;
	}

	// HiddenAddr — Reference parity (standard address generation)
	// Reference: if indirect location, return raw snippet (already a pointer); else &(snippet)
	if (kind == NodeKind.HiddenAddr) {
		const inner = peekResult(ctx, cc, 0);
		truncResults(ctx, cc);
		const d = node.data as ExprStmtData;
		if (borrowIsPointer(g, node.nodeType)) {
			ctx.results.push(inner);
		} else if (d.expr.kind == NodeKind.Identifier && isIndirectRef(p, d.expr.resolvedSym, (d.expr.data as IdentifierData).name)) {
			ctx.results.push(indirectParamCName(g, p, d.expr));
		} else if (isRefArrayAccessCall(g, d.expr) && d.expr.nodeType != null && isPointerType(d.expr.nodeType)
			&& getTypeDesc(g, d.expr.nodeType) != "void*") {
			ctx.results.push(`((${getTypeDesc(g, d.expr.nodeType)}*)&(${inner}))`);
		} else {
			ctx.results.push(safeAddrOf(g, p, inner, d.expr, node.nodeType));
		}
		return;
	}

	// HiddenStdConv / HiddenSubConv
	if (kind == NodeKind.HiddenStdConv || kind == NodeKind.HiddenSubConv) {
		const inner = peekResult(ctx, cc, 0);
		truncResults(ctx, cc);
		const d = node.data as HiddenStdConvData;
		const targetC = getTypeDesc(g, d.convType);
		if (d.convExpr.nodeType != null && d.convExpr.nodeType.kind == TypeKind.Null && isMaybeType(d.convType)) {
			dropVoidArg(p, inner, d.convExpr);
			ctx.results.push(`(${targetC})${zeroInit(d.convType)}`);
			return;
		}
		if (kind == NodeKind.HiddenSubConv && node.variantSlot > 0 && !isMaybeType(d.convType)
			&& unwrapRefNullUnion(d.convType) != null && d.convExpr.nodeType != null && isMaybeType(d.convExpr.nodeType)) {
			const rvi = node.variantSlot - 1;
			const srcC = getTypeDesc(g, d.convExpr.nodeType);
			g.labels += 1;
			const tmp = `_mnarrow${g.labels}_`;
			emitProcLocalsLine(p, `${srcC} ${tmp};`);
			emitStmtsLine(p, `${tmp} = ${inner};`);
			const heldUnion = d.convExpr.nodeType.typeReturn;
			const failArgs = heldUnion != null ? variantFailArgs(g, heldUnion, rvi) : "MS_EMPTY_STRING, MS_EMPTY_STRING";
			if (!node.flags.has(NodeFlag.NoFieldCheck)) emitStmtsLine(p, `if (${tmp}.present && ${tmp}.value._tag != ${rvi}) msRaiseFieldError(${failArgs}, (int64_t)${tmp}.value._tag);`);
			ctx.results.push(`(${tmp}.present ? ${tmp}.value.v${rvi} : (${targetC})NULL)`);
			return;
		}
		// Variant struct → discriminated union: construct with tag + variant slot.
		// C layouts differ (variant = small struct, union = tagged union with all
		// variant slots) — a raw cast silently misaligns fields.
		const convUnion = matchUnionBehindInstance(d.convType);
		if (isTagCarriedUnion(convUnion)) {
			const srcType = d.convExpr.nodeType;
			const stampedSlot = node.variantSlot;
			if (stampedSlot > convUnion.typeChildren.length) {
				addCGenError(g, `internal: variant slot ${stampedSlot} is past the ${convUnion.typeChildren.length} arms of union '${typeDisplayNameUnprofiled(convUnion)}' at ${node.location.line}:${node.location.column}`, node.location.line, node.location.column);
			}
			if (stampedSlot > 0) {
				ctx.results.push(`((${targetC}){._tag=${stampedSlot - 1}, .v${stampedSlot - 1}=${inner}})`);
				return;
			}
			if (srcType != null && srcType.kind == TypeKind.Struct) {
				addCGenError(g, `internal: struct/class '${typeDisplayNameUnprofiled(srcType)}' widened to union '${typeDisplayNameUnprofiled(convUnion)}' without a variant slot at ${node.location.line}:${node.location.column}`, node.location.line, node.location.column);
			}
			ctx.results.push(inner);
			return;
		}
		const projSlot = node.variantSlot;
		// Maybe<A> → Maybe<A|B> (widenMaybePayload): the carrier keeps its shape
		// and the payload moves into a tagged slot, so the whole carrier is
		// rebuilt. The operand is read twice — payload and flag — hence the temp.
		// An absent carrier carries no payload worth injecting, and a garbage one
		// would hand refcounting a tagged slot to free, so it takes a zeroed union.
		const srcMaybe = d.convExpr.nodeType;
		if (kind == NodeKind.HiddenSubConv && projSlot > 0 && isMaybeType(d.convType)
			&& d.convType.typeReturn != null && isTagCarriedUnion(d.convType.typeReturn)
			&& srcMaybe != null && (isMaybeType(srcMaybe) || unwrapRefNullUnion(srcMaybe) != null)) {
			const wvi = projSlot - 1;
			const payloadC = getTypeDesc(g, d.convType.typeReturn);
			const srcC = getTypeDesc(g, srcMaybe);
			g.labels += 1;
			const tmp = `_mwiden${g.labels}_`;
			emitProcLocalsLine(p, `${srcC} ${tmp};`);
			emitStmtsLine(p, `${tmp} = ${inner};`);
			const present = isMaybeType(srcMaybe) ? `${tmp}.present` : `(${tmp} != NULL)`;
			const value = isMaybeType(srcMaybe) ? `${tmp}.value` : tmp;
			const payload = `(${present} ? (${payloadC}){._tag=${wvi}, .v${wvi}=${value}} : (${payloadC}){._tag=${wvi}})`;
			ctx.results.push(`((${targetC}){.value=${payload}, .present=${present}})`);
			return;
		}
		if (kind == NodeKind.HiddenSubConv && projSlot > 0 && isMaybeType(d.convType)
			&& srcMaybe != null && isMaybeType(srcMaybe) && srcMaybe != d.convType
			&& srcMaybe.typeReturn != null && isTagCarriedUnion(srcMaybe.typeReturn)) {
			const nvi = projSlot - 1;
			const srcC = getTypeDesc(g, srcMaybe);
			g.labels += 1;
			const tmp = `_mnarrow${g.labels}_`;
			emitProcLocalsLine(p, `${srcC} ${tmp};`);
			emitStmtsLine(p, `${tmp} = ${inner};`);
			if (!node.flags.has(NodeFlag.NoFieldCheck)) emitStmtsLine(p, `if (${tmp}.present && ${tmp}.value._tag != ${nvi}) msRaiseFieldError(${variantFailArgs(g, srcMaybe.typeReturn, nvi)}, (int64_t)${tmp}.value._tag);`);
			const strLitSet = node.flags.has(NodeFlag.ConvCheck) ? strLitPayload(d.convType) : null;
			const slotRead = `${tmp}.value.v${nvi}`;
			const payload = strLitSet != null ? `msStrLitConv(${slotRead}, ${strLitConvArgs(g, strLitSet)})` : slotRead;
			ctx.results.push(`(${tmp}.present ? (${targetC}){.value=${payload}, .present=true} : (${targetC}){0})`);
			return;
		}
		if (kind == NodeKind.HiddenSubConv && projSlot > 0 && !isTagCarriedUnion(convUnion)) {
			const pvi = projSlot - 1;
			ctx.results.push(`(${inner}).v${pvi}`);
			return;
		}
		if (isPlainFunctionPointer(d.convType)) {
			ctx.results.push(`((void*)(${inner}))`);
			return;
		}
		if (d.convType.kind == TypeKind.Function) {
			ctx.results.push(inner);
			return;
		}
		ctx.results.push(`((${targetC})(${inner}))`);
		return;
	}

	// CallExpr
	if (kind == NodeKind.CallExpr) {
		emitCallExpr(g, p, node, item, ctx);
		return;
	}

	// ObjectLiteral
	if (kind == NodeKind.ObjectLiteral) {
		const d = node.data as ObjectLiteralData;
		if (node.flags.has(NodeFlag.Closure)) {
			// Closure literal: (msClosure){ .fn = ..., .env = ... }
			// Standard reference pattern: env is heap-allocated via msAllocTyped, fields initialized,
			// then closure pair references the pointer.
			const fnExpr = peekResult(ctx, cc, 0);
			const envExpr = peekResult(ctx, cc, 1);
			truncResults(ctx, cc);
			if (envExpr == "MS_NIL" || envExpr == "NULL") {
				ctx.results.push(`(msClosure){ .fn = (void*)${fnExpr}, .env = NULL }`);
			} else {
				// Check if env is a pre-allocated named variable (lambda lifting env rewrite)
				// vs inline ObjectLiteral (original pattern needing heap allocation)
				const envNode = d.properties[1];
				if (envNode != null && (envNode.kind == NodeKind.Identifier || (envNode.nodeType != null && envNode.nodeType.kind == TypeKind.Ref))) {
					// Pre-allocated env: already a heap pointer, use directly
					ctx.results.push(`(msClosure){ .fn = (void*)${fnExpr}, .env = (void*)${envExpr} }`);
				} else {
					// Inline env: heap-allocate, init fields, use pointer.
					// The `*envTemp = envExpr` below is a full struct copy that overwrites
					// every byte of the payload (envExpr is always a fully-initialised
					// stack struct from the ObjectLiteral sibling path). Uninit is safe.
					const envTypeName = (envNode != null && envNode.nodeType != null) ? getTypeDesc(g, envNode.nodeType) : "void";
					g.labels += 1;
					const envTemp = `_env${g.labels}_`;
					emitProcLocalsLine(p, `${envTypeName}* ${envTemp};`);
					if (envNode != null && mayCarryForeignAlignment(envNode.nodeType)) throw new Error(`internal: closure environment ${envTypeName} holds an over-aligned C type but is allocated without a TypeInfo, so its free cannot find the block`);
					emitStmtsLine(p, `${envTemp} = (${envTypeName}*)msAllocTypedUninit(sizeof(${envTypeName}), NULL);`);
					emitStmtsLine(p, `*${envTemp} = ${envExpr};`);
					ctx.results.push(`(msClosure){ .fn = (void*)${fnExpr}, .env = (void*)${envTemp} }`);
				}
			}
		} else {
			// Reference-aligned: hoist struct literal to temp variable + field-by-field assignment.
			// Reference implementation (object construction): generate temporary → assign fields → use temporary.
			// Never emits inline compound literals — works with C89+ and avoids &({...}) issues.
			const shape = objLitShape(g, node, true);
			const cType = shape.cType;
			const isClassObj = shape.isClassObj;
			const unionWrapName = shape.unionWrapName;
			const unionWrapIdx = shape.unionWrapIdx;
			const isRefUnion = shape.isRefUnion;
			if (cType != "") {
				// Reference pattern: allocate temp, zero-init, assign fields
				const dest = destOf(ctx, node);
				if (dest == "") p.labels += 1;
				const tmpName = dest != "" ? objLitTarget(dest, shape) : `_lit${p.labels}_`;
				const access = isClassObj ? "->" : ".";
				if (isClassObj) {
					// Class: heap-allocate (Reference parity: managed object construction).
					// msAllocTyped now zero-fills payload, so the redundant memset is dropped.
					// Upgrade to msAllocTypedUninit when the literal writes every declared
					// field (Nim nimNewObjUninit parity). The NullLiteral-skip logic below
					// relies on the field already being zero, so we must also require that
					// no property in this literal is a bare NullLiteral.
					const litType = node.nodeType != null && unwrapRefNullUnion(node.nodeType) != null ? unwrapRefNullUnion(node.nodeType) : node.nodeType;
					const innerStruct = (litType != null && litType.kind == TypeKind.Ref) ? litType.typeReturn : litType;
					emitProcLocalsLine(p, `${cType}* ${tmpName};`);
					const fieldNames = (innerStruct != null && innerStruct.typeNames != null) ? innerStruct.typeNames : null;
					// Bare-NullLiteral keys are skipped by the assignment loop below and
					// rely on the field being pre-zeroed; that's incompatible with Uninit.
					let hasNullProp = false;
					for (const prop of d.properties) {
						if (prop.kind == NodeKind.NullLiteral) { hasNullProp = true; break; }
					}
					const keysCover = fieldNames != null && d.keys.length == fieldNames.length && !hasNullProp;
					emitStmtsLine(p, `${tmpName} = ${pickAllocExpr(g, cType, innerStruct, keysCover)};`);
				} else if (dest == "") {
					// Value type: stack-allocate (no slab zero available — memset explicitly)
					emitProcLocalsLine(p, `${cType} ${tmpName};`);
					emitStmtsLine(p, `memset(&${tmpName}, 0, sizeof(${cType}));`);
				}
				const owner = peelToStructOrUnion(objLitFieldsType(node, shape.unionWrapIdx));
				let i = 0;
				while (i < d.keys.length) {
					const val = peekResult(ctx, cc, i);
					if (owner != null && owner.kind == TypeKind.Struct && storesNothing(owner, fieldTypeView(owner, d.keys[i]))) {
						if (d.properties[i].kind != NodeKind.BooleanLiteral) emitStmtsLine(p, `(void)(${val});`);
						i += 1;
						continue;
					}
					// Skip NullLiteral fields — memset already zeroed them.
					// This avoids void* → value-type errors for self-referential pointer fields
					// where the C field is T* but the MS type is T (e.g. Type.typeReturn).
					const slot = `${tmpName}${access}${mangleFieldName(d.keys[i])}`;
					if (d.properties[i].kind != NodeKind.NullLiteral && val != slot) {
						const fieldType = owner != null && owner.kind == TypeKind.Struct && owner.sym != null && hasFlag(owner.sym, SymbolFlag.ImportC) ? fieldTypeView(owner, d.keys[i]) : null;
						const lhs = fieldType != null && fieldType.kind == TypeKind.SizedArray ? `(*(${getTypeDesc(g, fieldType)}*)(${slot}))` : slot;
						emitStmtsLine(p, `${lhs} = ${wrapLitFieldValue(g, node, d.keys[i], d.properties[i].nodeType, val)};`);
					}
					i += 1;
				}
				truncResults(ctx, cc);
				if (dest != "") {
					ctx.results.push(dest);
				} else if (unionWrapIdx >= 0 && isRefUnion) {
					// Ref<Union>: heap-allocate union, assign variant
					p.labels += 1;
					const refTmp = `_ref${p.labels}_`;
					emitProcLocalsLine(p, `${unionWrapName}* ${refTmp};`);
					emitStmtsLine(p, `${refTmp} = ${genAllocCall(g, unionWrapName, objLitUnionWrapType(node, shape.unionWrapIdx), "msAllocTyped")};`);
					emitStmtsLine(p, `${refTmp}->_tag = ${unionWrapIdx};`);
					emitStmtsLine(p, `${refTmp}->v${unionWrapIdx} = ${tmpName};`);
					ctx.results.push(refTmp);
				} else if (unionWrapIdx >= 0) {
					// Value union: hoist temp + field-by-field assign (mirrors the
					// Ref<Union> path above, and matches Nim's `genObjConstr` pattern
					// in compiler/ccgexprs.nim — never emit inline compound literal
					// for variant objects). The inline form `(Union){...}` would
					// break when used as a C macro argument (commas inside braces
					// aren't protected from preprocessor arg-counting).
					p.labels += 1;
					const wrapTmp = `_uw${p.labels}_`;
					emitProcLocalsLine(p, `${unionWrapName} ${wrapTmp};`);
					emitStmtsLine(p, `${wrapTmp}._tag = ${unionWrapIdx};`);
					emitStmtsLine(p, `${wrapTmp}.v${unionWrapIdx} = ${tmpName};`);
					ctx.results.push(wrapTmp);
				} else {
					ctx.results.push(tmpName);
				}
			} else {
				// Reference-aligned fallback: hoist to temp even without type info.
				// Generate anonymous struct type from field names + inferred C types.
				// Reference implementation: object construction always has type info. We approximate by using field values' types.
				p.labels += 1;
				const tmpName = `_lit${p.labels}_`;
				// Build anonymous struct definition from values
				let structDef = "struct { ";
				let i = 0;
				while (i < d.keys.length) {
					if (i > 0) structDef = structDef + " ";
					const propNode = d.properties[i];
					let fieldType = "double";  // default
					if (propNode != null && propNode.nodeType != null) {
						fieldType = getTypeDesc(g, propNode.nodeType);
					}
					structDef = structDef + `${fieldType} ${mangleFieldName(d.keys[i])};`;
					i += 1;
				}
				structDef = structDef + " }";
				emitProcLocalsLine(p, `${structDef} ${tmpName};`);
				emitStmtsLine(p, `memset(&${tmpName}, 0, sizeof(${tmpName}));`);
				i = 0;
				while (i < d.keys.length) {
					const val = peekResult(ctx, cc, i);
					if (d.properties[i].kind != NodeKind.NullLiteral) {
						emitStmtsLine(p, `${tmpName}.${mangleFieldName(d.keys[i])} = ${val};`);
					}
					i += 1;
				}
				truncResults(ctx, cc);
				ctx.results.push(tmpName);
			}
		}
		return;
	}

	// NewExpr handled entirely in discover phase (inline allocation)

	truncResults(ctx, cc);
	pushUnloweredExpr(g, p, ctx, node);
}

// ===== Primitive-union lowering (float32 | string payloads) =====

// Member index in a primitive union for a value of type vt, matched by runtime
// family (every numeric kind is one "number" member at runtime).
function primitiveUnionMemberIdx(u: Readonly<Type>, vt: Readonly<Type | null>): number {
	if (vt == null || u.typeChildren == null) return -1;
	let i = 0;
	while (i < u.typeChildren.length) {
		const m = u.typeChildren[i];
		if (m != null) {
			if (isNumeric(m) && isNumeric(vt)) return i;
			if ((m.kind == TypeKind.String || m.kind == TypeKind.StringLiteral)
				&& (vt.kind == TypeKind.String || vt.kind == TypeKind.StringLiteral)) return i;
			if (m.kind == TypeKind.Boolean
				&& (vt.kind == TypeKind.Boolean || vt.kind == TypeKind.BooleanLiteral)) return i;
		}
		i += 1;
	}
	return -1;
}

// Wrap a C value expression into a tagged primitive-union compound literal.
// Numeric payloads get an explicit cast (float64 literal → float member).
function wrapPrimitiveUnion(g: CGen, u: Readonly<Type>, idx: number, valC: string): string {
	const unionName = getTypeDesc(g, u);
	const member = u.typeChildren[idx];
	let payload = valC;
	if (member != null && isNumeric(member)) {
		payload = `(${getTypeDesc(g, member)})(${valC})`;
	}
	return `(${unionName}){ ._tag = ${idx}, .v${idx} = ${payload} }`;
}

// Declared union type of an object-literal field, or null when the field is
// not primitive-union-typed. All-strlit unions are msString-carried (no _tag)
// — they must NOT wrap.
function wrapLitFieldValue(g: CGen, node: Readonly<Node>, key: string, vt: Readonly<Type | null>, valC: string): string {
	const u = litFieldPrimitiveUnion(node, key);
	const mIdx = u != null ? primitiveUnionMemberIdx(u, vt) : -1;
	return mIdx >= 0 ? wrapPrimitiveUnion(g, u!, mIdx, valC) : valC;
}

function litFieldPrimitiveUnion(node: Readonly<Node>, key: string): Readonly<Type | null> {
	if (node.nodeType == null) return null;
	return tagCarriedOrNull(fieldTypeView(node.nodeType, key));
}

function tagCarriedOrNull(ft: Readonly<Type>): Readonly<Type | null> {
	return isTagCarriedUnion(ft) ? ft : null;
}

// typeof runtime lowering. Primitive unions dispatch on _tag; Maybe adds a
// present-gate (typeof null === "object", TS parity); everything else folds to
// a constant from the static type.
function genTypeofExpr(g: CGen, opNode: Readonly<Node>, opC: string): string {
	const t = opNode != null && opNode.nodeType != null ? peelTransparentInstance(opNode.nodeType) : null;
	// All-strlit unions are msString-carried — no _tag to switch on.
	if (t != null && isTagCarriedUnion(t)) {
		return typeofTagSwitch(g, t, opC);
	}
	if (t != null && isMaybeType(t) && t.typeReturn != null) {
		const inner = t.typeReturn;
		const innerExpr = isTagCarriedUnion(inner)
			? typeofTagSwitch(g, inner, `(${opC}).value`)
			: typeofConst(g, inner);
		return `((${opC}).present ? ${innerExpr} : ${typeofStr(g, "object")})`;
	}
	return typeofConst(g, t);
}

function typeofTagSwitch(g: CGen, u: Readonly<Type>, valC: string): string {
	let out = "";
	let close = 0;
	let i = 0;
	while (i < u.typeChildren.length) {
		const m = u.typeChildren[i];
		if (i == u.typeChildren.length - 1) {
			out = out + typeofConst(g, m);
		} else {
			out = out + `((${valC})._tag == ${i} ? ${typeofConst(g, m)} : `;
			close += 1;
		}
		i += 1;
	}
	while (close > 0) { out = out + ")"; close -= 1; }
	return out;
}

function typeofConst(g: CGen, t: Readonly<Type | null>): string {
	return typeofStr(g, typeofTagOf(t));
}

function typeofStr(g: CGen, s: string): string {
	return msStringPoolRef(internString(g.stringPool, s), cStringByteLen(s));
}

// ===== genClosureCall — Standard reference parity (closure calling convention) =====
// Generates:  (cl.env) ? ((RetType(*)(Params, void*))cl.fn)(args, cl.env)
//                       : ((RetType(*)(Params))cl.fn)(args)
// env is LAST parameter (Standard reference pattern).
// No forward declarations — closure struct is self-contained.

// A struct-typed NRVO out-temp must read as zero when the callee exits on an
// exception without writing it; primitives and pointers carry no destructor.
function nrvoTempNeedsZero(cType: string): boolean {
	if (cType == "" || cType == "void" || cType == "void*") return false;
	if (cType == "double" || cType == "float" || cType == "bool"
		|| cType == "int32_t" || cType == "int64_t" || cType == "int16_t" || cType == "int8_t"
		|| cType == "uint8_t" || cType == "uint16_t" || cType == "uint32_t" || cType == "uint64_t") return false;
	if (cType.byteLength > 0 && cType.charAt(cType.byteLength - 1) == "*") return false;
	return true;
}

function dropVoidArg(p: CProc, arg: string, node: Readonly<Node>): void {
	if (node.kind == NodeKind.Identifier || node.kind == NodeKind.NullLiteral) return;
	emitStmtsLine(p, `(void)(${arg});`);
	if (!p.suppressRaiseCheck && statementCanRaise(node)) emitStmtsLine(p, `if (MS_UNLIKELY(msErr)) goto ${raiseTarget(p)};`);
}

function genClosureCall(g: CGen, p: CProc, callee: string, argsStr: string, calleeType: Readonly<Type>, node: Readonly<Node>, ctx: ExprEvalCtx): void {
	// Reference implementation pattern: extract environment and function pointers from closure pair
	const envExpr = callee + ".env";
	const fnExpr = callee + ".fn";

	// NRVO for closures: pass &dest as first param (our convention; reference uses last param)
	const nrvoRet = getCalleeReturnType(node);
	const nrvoFuncType = getCalleeFuncType(node);
	const nrvoType = (nrvoRet != null && isNrvoReturnType(nrvoRet, nrvoFuncType)) ? nrvoRet : null;

	if (nrvoType != null) {
		// NRVO: pass the result slot as first arg, read it after call
		const cType = getTypeDesc(g, nrvoType);
		const slot = nrvoSlot(p, ctx, node, nrvoType, cType);
		const nrvoArg = "&" + slot;
		let fullArgs = "";
		if (argsStr != "") {
			fullArgs = `${nrvoArg}, ${argsStr}`;
		} else {
			fullArgs = nrvoArg;
		}
		// Cast with NRVO-aware signature (void return, ResultType* first param)
		const clFull = genClFullCastNrvo(g, calleeType, cType);
		const clHalf = genClHalfCastNrvo(g, calleeType, cType);
		const callWithEnv = `((${clFull})${fnExpr})(${fullArgs}, ${envExpr})`;
		const callNoEnv = `((${clHalf})${fnExpr})(${fullArgs})`;
		emitStmtsLine(p, `(${envExpr} ? ${callWithEnv} : ${callNoEnv});`);
		ctx.results.push(slot);
		return;
	}

	// Non-NRVO: inline expression form
	const clFull = genClFullCast(g, calleeType);
	const clHalf = genClHalfCast(g, calleeType);

	// With env: fn(args..., env) — env LAST
	let callWithEnv = "";
	if (argsStr != "") {
		callWithEnv = `((${clFull})${fnExpr})(${argsStr}, ${envExpr})`;
	} else {
		callWithEnv = `((${clFull})${fnExpr})(${envExpr})`;
	}

	// Without env: ((cast)fn)(args...)
	let callNoEnv = "";
	if (argsStr != "") {
		callNoEnv = `((${clHalf})${fnExpr})(${argsStr})`;
	} else {
		callNoEnv = `((${clHalf})${fnExpr})()`;
	}

	// Reference parity: procedure call dispatch
	// Closure calls generate inline if/else dispatch on env != NULL.
	ctx.results.push(`(${envExpr} ? ${callWithEnv} : ${callNoEnv})`);
}

function nrvoSlot(p: CProc, ctx: ExprEvalCtx, node: Readonly<Node>, t: Readonly<Type>, cType: string): string {
	const dest = destOf(ctx, node);
	if (dest != "") return dest;
	const tmp = getTemp(p, cType);
	if (nrvoTempNeedsZero(cType)) emitStmtsLine(p, `(${tmp.snippet}) = (${cType})${zeroInit(t)};`);
	return tmp.snippet;
}

function emitNrvoOrValueCall(g: CGen, p: CProc, ctx: ExprEvalCtx, node: Readonly<Node>, calleeName: string, argsStr: string, retType: Readonly<Type | null>, funcType: Readonly<Type | null>): void {
	if (retType != null && isNrvoReturnType(retType, funcType)) {
		const slot = nrvoSlot(p, ctx, node, retType, getTypeDesc(g, retType));
		let nrvoArgs = "&" + slot;
		if (argsStr != "") nrvoArgs = `${nrvoArgs}, ${argsStr}`;
		emitStmtsLine(p, `${calleeName}(${nrvoArgs});`);
		ctx.results.push(slot);
		return;
	}
	ctx.results.push(`${calleeName}(${argsStr})`);
}

// ===== Emit CallExpr =====

enum CallMagic {
	None,
	StringConcatArr, StringArrayFromArr, StringAppendArr,
	SinkBoxStruct, UnboxStruct, BoxRefArray, BoxArc,
	BoxLocked, LockedLoad, LockedStore,
	FutureCreateInline, SpawnInto, WaitForStruct, FutureThenBoxed,
	OrcDisownValue,
}

function closureFunctionSym(node: Readonly<Node>): Readonly<Symbol | null> {
	if (node.kind == NodeKind.ObjectLiteral && node.flags.has(NodeFlag.Closure)) {
		return (node.data as ObjectLiteralData).properties.length > 0 ? (node.data as ObjectLiteralData).properties[0].resolvedSym : null;
	}
	return node.resolvedSym != null && node.resolvedSym.symbolKind == SymbolKind.Function ? node.resolvedSym : null;
}

function callMagicOf(sym: Readonly<Symbol | null>): CallMagic {
	if (sym == null || sym.builtinKind == BuiltinKind.None) return CallMagic.None;
	return match (sym.builtinKind) {
		BuiltinKind.StringConcatArr => CallMagic.StringConcatArr,
		BuiltinKind.StringArrayFromArr => CallMagic.StringArrayFromArr,
		BuiltinKind.StringAppendArr => CallMagic.StringAppendArr,
		BuiltinKind.SinkBoxStruct => CallMagic.SinkBoxStruct,
		BuiltinKind.UnboxStruct => CallMagic.UnboxStruct,
		BuiltinKind.BoxRefArray => CallMagic.BoxRefArray,
		BuiltinKind.BoxArc => CallMagic.BoxArc,
		BuiltinKind.BoxLocked => CallMagic.BoxLocked,
		BuiltinKind.LockedLoad => CallMagic.LockedLoad,
		BuiltinKind.LockedStore => CallMagic.LockedStore,
		BuiltinKind.FutureCreateInline => CallMagic.FutureCreateInline,
		BuiltinKind.SpawnInto => CallMagic.SpawnInto,
		BuiltinKind.WaitForStruct => CallMagic.WaitForStruct,
		BuiltinKind.FutureThenBoxed => CallMagic.FutureThenBoxed,
		BuiltinKind.OrcDisownValue => CallMagic.OrcDisownValue,
		_ => CallMagic.None,
	};
}

function namesRoutine(callee: Readonly<Node>, sym: Readonly<Symbol | null>): boolean {
	if (callee.kind != NodeKind.Identifier && callee.kind != NodeKind.MemberExpr) return false;
	if (sym == null) return callee.kind == NodeKind.Identifier;
	return sym.symbolKind != SymbolKind.Variable && sym.symbolKind != SymbolKind.Temp
		&& sym.symbolKind != SymbolKind.Parameter && sym.symbolKind != SymbolKind.Property;
}

function emitCallExpr(g: CGen, p: CProc, node: Readonly<Node>, item: Readonly<ExprStackItem>, ctx: ExprEvalCtx): void {
	const cd = node.data as CallExprData;
	const cc = item.childCount;
	const tag = item.tag;
	const sym = node.resolvedSym;

	if (tag == TAG_CALL_OVERLOAD) {
		// Overloaded: all cc children are args (no callee child).
		const emitIdx = resolveOverloadWinner(sym!, cd.resolvedOverloadIdx);
		const emitSym = overloadAt(sym!, emitIdx);
		// ABI shim uses the EMITTED (impl) function type — that's the
		// actual C function signature we're calling into.
		let ovType = emitSym != null && emitSym.symbolType != null
			? emitSym.symbolType
			: sym.symbolType;
		const hasOvParams = ovType != null && ovType.kind == TypeKind.Function && ovType.typeChildren != null;
		// Resolve nativeName from the EMITTED sym (the impl owns the binding).
		let ovNativeName = "";
		if (emitSym != null && emitSym.nativeName != "") {
			ovNativeName = emitSym.nativeName;
		}
		const ovNeedsAddr = hasAddrPrefix(ovNativeName);
		// Build args with pointer/value ABI shim (genArg via shimCallArg)
		let argsStr = "";
		let ai = 0;
		while (ai < cc) {
			let arg = ctx.results[ctx.results.length - cc + ai];
			if (hasOvParams && ai < ovType.typeChildren.length && ai < cd.arguments.length && hasNoRuntimeRepr(ovType.typeChildren[ai])) {
				dropVoidArg(p, arg, cd.arguments[ai]);
				ai += 1;
				continue;
			}
			if (argsStr != "") argsStr = argsStr + ", ";
			if (ovNeedsAddr && ai == 0) {
				arg = nativeAddressReceiver(g, p, arg, cd.arguments[ai]);
			} else if (hasOvParams && ai < ovType.typeChildren.length && ai < cd.arguments.length) {
				const ovMutBits: int32 = emitSym != null ? emitSym.mutatedParams : sym.mutatedParams;
				arg = shimCallArg(g, p, arg, ovType.typeChildren[ai], cd.arguments[ai], ovMutBits, ai, ai == 0 && returnsBorrow(ovType));
			}
			argsStr = argsStr + arg;
			ai += 1;
		}
		truncResults(ctx, cc);
		if (ovNativeName != "") {
			ctx.results.push(`${stripAddrPrefix(ovNativeName)}(${argsStr})`);
			return;
		}
		const ovIdx = emitIdx >= 0 ? emitIdx : 0;
		const ovCalleeName = mangledFunctionName(g.emissionFacts.moduleNameRoots!, emitSym, emitSym.name, ovIdx);
		// On-demand cross-module prototype (reference parity: genProcPrototype)
		ensureCrossModuleProto(g, ovCalleeName, ovType, emitSym != null ? emitSym : sym);
		const ovRet = (ovType != null && ovType.kind == TypeKind.Function) ? ovType.typeReturn : null;
		emitNrvoOrValueCall(g, p, ctx, node, ovCalleeName, argsStr, ovRet, ovType);
		return;
	}

	// Direct or closure: first child is callee, rest are args
	const callee = peekResult(ctx, cc, 0);
	const magic = callMagicOf(sym != null ? sym : cd.callee.resolvedSym);

	// Stack-local array calls (ABI-portable, avoids aarch64-windows-gnu variadic
	// 16-byte struct ABI bug — LLVM #89615):
	//   msStringConcatArr(count, a, b, c)       → msStringConcatArr(arr, count)
	//   msStringArrayFromArr(count, a, b, c)    → msStringArrayFromArr(arr, count)
	//   msStringAppendArr(dest, count, a, b, c) → msStringAppendArr(dest, arr, count)
	// Each variant shares the stack-array fill; differs only in the surrounding
	// call shape.
	if (magic == CallMagic.StringConcatArr || magic == CallMagic.StringArrayFromArr) {
		if (cc >= 3) {
			const countStr = peekResult(ctx, cc, 1);
			const tmpName = emitStringArrayLocal(g, p, ctx, cc, 2, "_mscc");
			truncResults(ctx, cc);
			ctx.results.push(`${callee}(${tmpName}, ${countStr})`);
			return;
		}
	} else if (magic == CallMagic.StringAppendArr && cc >= 4) {
		const destStr = peekResult(ctx, cc, 1);
		const countStr = peekResult(ctx, cc, 2);
		const tmpName = emitStringArrayLocal(g, p, ctx, cc, 3, "_msap");
		truncResults(ctx, cc);
		ctx.results.push(`msStringAppendArr(${destStr}, ${tmpName}, ${countStr})`);
		return;
	}

	// Resolve callee's function type for parameter type checking. For
	// closure-pair callees (post-lift IIFE), neither sym.symbolType nor
	// cd.callee.nodeType holds the Function type (callee is an ObjectLiteral
	// whose nodeType is a struct). Fall back to getCalleeFuncType which
	// peeks inside the closure pair's `fn` property's nodeType.
	let calleeType: Readonly<Type | null> = sym != null && sym.symbolType != null ? sym.symbolType : cd.callee.nodeType;
	if (calleeType == null || calleeType.kind != TypeKind.Function) {
		const cpType = getCalleeFuncType(node);
		if (cpType != null) calleeType = cpType;
	}
	const hasParamTypes = calleeType != null && calleeType.kind == TypeKind.Function && calleeType.typeChildren != null;
	let argsStr = "";
	// Per-argument snippets, kept alongside the joined string for the intercepts
	// below that need an argument in isolation (the joined form cannot be split
	// back apart — an argument may itself contain a comma).
	const argList: string[] = [];
	let i = 1;
	while (i < cc) {
		let arg = peekResult(ctx, cc, i);
		if (hasParamTypes && i - 1 < calleeType.typeChildren.length && i - 1 < cd.arguments.length && hasNoRuntimeRepr(calleeType.typeChildren[i - 1])) {
			dropVoidArg(p, arg, cd.arguments[i - 1]);
			i += 1;
			continue;
		}
		if (argsStr != "") argsStr = argsStr + ", ";
		if (hasParamTypes && magic == CallMagic.None) {
			const argIdx = i - 1;
			if (argIdx < calleeType.typeChildren.length && argIdx < cd.arguments.length) {
				const callMutBits: int32 = sym != null ? sym.mutatedParams : 0;
				arg = shimCallArg(g, p, arg, calleeType.typeChildren[argIdx], cd.arguments[argIdx], callMutBits, argIdx, argIdx == 0 && returnsBorrow(calleeType));
			}
		}
		argsStr = argsStr + arg;
		argList.push(arg);
		i += 1;
	}
	truncResults(ctx, cc);

	// ===== Reference parity: closure call (standard reference pattern) =====
	// Closure calls generate inline if/else dispatch on env != NULL.
	// No forward declarations — closure is a self-contained struct value.
	if (tag == TAG_CALL_CLOSURE) {
		if (calleeType == null) throw new Error(`internal: closure call '${callee}' has no callee type`);
		genClosureCall(g, p, callee, argsStr, calleeType, node, ctx);
		return;
	}

	// ===== genPrefixCall (TAG_CALL_DIRECT) =====
	// On-demand cross-module prototype (reference parity: genProcPrototype)
	const protoSym = sym != null ? sym : (cd.callee.resolvedSym);
	const protoType = protoSym != null && protoSym.symbolType != null ? protoSym.symbolType : calleeType;
	if (magic == CallMagic.None && namesRoutine(cd.callee, protoSym)) ensureCrossModuleProto(g, callee, protoType, protoSym);
	// DRC hooks — emit forward declaration on-demand
	ensureDrcProto(g, callee, protoSym);

	// msSinkBoxStruct(val) → malloc + memcpy + memset (DRC-aware boxing)
	// spawnLower emits this for struct returns. The boxed value's type is the
	// argument's nodeType (the value being boxed) — the call's own nodeType is
	// void* (heap pointer). Reading T from args[0] keeps `nodeType` = result type
	// throughout, preserving DRC's cross-pass contract.
	// After memcpy, zeros source so DRC destroy is no-op on ref-counted fields.
	if (magic == CallMagic.SinkBoxStruct && cd.arguments.length >= 1 && cd.arguments[0].nodeType != null) {
		const sinkType = getTypeDesc(g, cd.arguments[0].nodeType);
		const boxTmp = getTemp(p, "void*");
		// `&` needs an lvalue; a call/rvalue arg (e.g. a boxed array literal) is first
		// hoisted into a temp so the source can be taken-address-of and then neutralized.
		const argK = cd.arguments[0].kind;
		const argIsLValue = argK == NodeKind.Identifier || argK == NodeKind.MemberExpr || argK == NodeKind.ArrayAccess || argK == NodeKind.HiddenDeref;
		let addrArg = argsStr.length > 0 && argsStr.charAt(0) == "&" ? argsStr : "&(" + argsStr + ")";
		if (!argIsLValue) {
			const valTmp = getTemp(p, sinkType);
			emitStmtsLine(p, `${valTmp.snippet} = ${argsStr};`);
			addrArg = "&" + valTmp.snippet;
		}
		emitStmtsLine(p, `${boxTmp.snippet} = msMemAlloc(sizeof(${sinkType}));`);
		emitStmtsLine(p, `memcpy(${boxTmp.snippet}, ${addrArg}, sizeof(${sinkType}));`);
		// Neutralize source: zero all bytes so DRC destroy sees no refs to release
		emitStmtsLine(p, `memset(${addrArg}, 0, sizeof(${sinkType}));`);
		ctx.results.push(boxTmp.snippet);
		return;
	}

	// msBoxRefArray(valueArray) → refcounted heap cell holding the array, giving
	// Ref<Array<T>> reference semantics. The cell's TypeInfo.destroyFn frees the
	// array payload when rc hits 0; the DRC then frees the cell. The source value
	// is neutralized (move) so the boxed payload has a single owner.
	if (magic == CallMagic.OrcDisownValue && cd.arguments.length >= 1) {
		const addrArg = argsStr.length > 0 && argsStr.charAt(0) == "&" ? argsStr : "&(" + argsStr + ")";
		ctx.results.push(`msOrcDisownValue(${addrArg}, ${valueCustodyRef(g, cd.arguments[0].nodeType)})`);
		return;
	}

	if (magic == CallMagic.BoxRefArray && cd.arguments.length >= 1 && cd.arguments[0].nodeType != null && node.nodeType != null) {
		const arrCType = getTypeDesc(g, cd.arguments[0].nodeType);
		const cellCType = getTypeDesc(g, node.nodeType);
		const tiArg = ensureRefArrayCellTypeInfo(g, cd.arguments[0].nodeType);
		const valTmp = getTemp(p, arrCType);
		emitStmtsLine(p, `${valTmp.snippet} = ${argsStr};`);
		const cellTmp = getTemp(p, cellCType);
		emitStmtsLine(p, `${cellTmp.snippet} = (${cellCType})msAllocTyped(sizeof(${arrCType}), ${tiArg});`);
		emitStmtsLine(p, `memcpy(${cellTmp.snippet}, &${valTmp.snippet}, sizeof(${arrCType}));`);
		emitStmtsLine(p, `memset(&${valTmp.snippet}, 0, sizeof(${arrCType}));`);
		ctx.results.push(cellTmp.snippet);
		return;
	}

	// msBoxArc(value) → atomic-rc heap cell holding the pointee inline, allocated at
	// rc=MS_RC_INCREMENT (msAllocArc) per the atomic-decref convention. Source is moved
	// (memset) so the boxed payload has a single owner.
	if (magic == CallMagic.BoxArc && cd.arguments.length >= 1 && cd.arguments[0].nodeType != null && node.nodeType != null) {
		const pointeeType = cd.arguments[0].nodeType;
		const cType = getTypeDesc(g, pointeeType);
		const cellCType = getTypeDesc(g, node.nodeType);
		const tiArg = ensureArcCellTypeInfo(g, pointeeType);
		const valTmp = getTemp(p, cType);
		emitStmtsLine(p, `${valTmp.snippet} = ${argsStr};`);
		const cellTmp = getTemp(p, cellCType);
		const arcAlloc = cellNeedsAlignment(pointeeType) ? "msAllocArcAligned" : "msAllocArc";
		const arcAlign = cellNeedsAlignment(pointeeType) ? `, _Alignof(${cType})` : "";
		emitStmtsLine(p, `${cellTmp.snippet} = (${cellCType})${arcAlloc}(sizeof(${cType}), ${tiArg}${arcAlign});`);
		emitStmtsLine(p, `memcpy(${cellTmp.snippet}, &${valTmp.snippet}, sizeof(${cType}));`);
		emitStmtsLine(p, `memset(&${valTmp.snippet}, 0, sizeof(${cType}));`);
		ctx.results.push(cellTmp.snippet);
		return;
	}

	// msBoxLocked(payload) → the Locked<T> cell: one msAllocArc allocation holding
	// the inline ticket lock followed by the payload. The lock needs no init — the
	// allocator zeroes the payload, and a zeroed ticket lock is the unlocked state.
	// The store goes through the generated struct's own field, so the payload's
	// offset is never hand-computed.
	if (magic == CallMagic.BoxLocked && node.nodeType != null && node.nodeType.typeReturn != null
			&& argList.length == 1) {
		const cellType = node.nodeType.typeReturn;
		const cellCType = getTypeDesc(g, cellType);
		const handleCType = getTypeDesc(g, node.nodeType);
		const tiArg = ensureArcCellTypeInfo(g, cellType);
		const cellTmp = getTemp(p, handleCType);
		const lockedAlloc = cellNeedsAlignment(cellType) ? "msAllocArcAligned" : "msAllocArc";
		const lockedAlign = cellNeedsAlignment(cellType) ? `, _Alignof(${cellCType})` : "";
		emitStmtsLine(p, `${cellTmp.snippet} = (${handleCType})${lockedAlloc}(sizeof(${cellCType}), ${tiArg}${lockedAlign});`);
		emitStmtsLine(p, `${cellTmp.snippet}->value = ${argList[0]};`);
		ctx.results.push(cellTmp.snippet);
		return;
	}

	// Locked<T> payload access. The handle is a pointer to the generated cell
	// struct `{ lock; value }`, so both ops are a field access on it — the field
	// offset comes from the generated struct, never from a hand-computed one.
	// They exist as intercepts because the surface cannot spell them: a bare
	// `l.value` read escapes the critical section and a write through an atomic
	// handle is rejected by the checker (PARALOCK Amendment I).
	if (magic == CallMagic.LockedLoad && argList.length == 1) {
		ctx.results.push(`(${argList[0]})->value`);
		return;
	}
	if (magic == CallMagic.LockedStore && argList.length == 2) {
		ctx.results.push(`((${argList[0]})->value = (${argList[1]}))`);
		return;
	}

	// msUnboxStruct(ptr) → copy out + free shell (DRC-aware unboxing)
	// WaitFor builtin emits this for struct returns from spawn. nodeType carries the target type.
	if (magic == CallMagic.UnboxStruct && node.nodeType != null) {
		const unboxType = getTypeDesc(g, node.nodeType);
		const ptrTmp = getTemp(p, "void*");
		const valTmp = getTemp(p, unboxType);
		emitStmtsLine(p, `${ptrTmp.snippet} = ${argsStr};`);
		emitStmtsLine(p, `if (${ptrTmp.snippet} != NULL) ${valTmp.snippet} = *(${unboxType}*)${ptrTmp.snippet};`);
		emitStmtsLine(p, `msMemFree(${ptrTmp.snippet});`);
		ctx.results.push(valTmp.snippet);
		return;
	}

	// msFutureCreateInline() → typed-sized future allocation for inline struct storage.
	// asyncBridge emits this when an async function returns a struct type that would
	// overflow the generic msFutureCreate() 16-byte value slot. The call's own nodeType
	// is Promise<T> (its true result type); T is extracted via awaitedType so DRC's
	// cross-pass contract (`nodeType = result type`) is preserved.
	if (magic == CallMagic.FutureCreateInline && node.nodeType != null) {
		const innerT = awaitedType(node.nodeType);
		if (innerT != null) {
			const innerC = getTypeDesc(g, innerT);
			const futStructName = "msFuture_" + mangle(innerC);
			addLine(sec(g, CSection.Types), `#ifndef ${futStructName}_DEFINED`);
			addLine(sec(g, CSection.Types), `#define ${futStructName}_DEFINED`);
			addLine(sec(g, CSection.Types), `MS_FUTURE_STRUCT(${futStructName}, ${innerC});`);
			addLine(sec(g, CSection.Types), `#endif`);
			if (mayCarryForeignAlignment(innerT)) throw new Error(`internal: future of over-aligned C type ${innerC} shares msFutureTypeInfo, which records no alignment, so its free cannot find the block`);
			ctx.results.push(`(${futStructName}*)msAllocTyped(sizeof(${futStructName}), &msFutureTypeInfo)`);
			return;
		}
	}

	// msSpawnInto(fut, closure, sizeof_T, offsetof_value) → T is read from the first
	// arg's nodeType. Post cleanup: args[0] is the msFutureCreateInline call whose
	// nodeType is Promise<T>, so we extract T via awaitedType. sizeof + offsetof are
	// needed because the worker memcpys into the typed inline value slot, whose offset
	// differs from msFuture_ptr.value on 32-bit WASM due to alignment.
	if (magic == CallMagic.SpawnInto && cd.arguments.length >= 1 && cd.arguments[0].nodeType != null) {
		const arg0T = cd.arguments[0].nodeType;
		const innerT = awaitedType(arg0T) != null ? awaitedType(arg0T) : arg0T;
		const innerC = getTypeDesc(g, innerT);
		const futStructName = "msFuture_" + mangle(innerC);
		addLine(sec(g, CSection.Types), `#ifndef ${futStructName}_DEFINED`);
		addLine(sec(g, CSection.Types), `#define ${futStructName}_DEFINED`);
		addLine(sec(g, CSection.Types), `MS_FUTURE_STRUCT(${futStructName}, ${innerC});`);
		addLine(sec(g, CSection.Types), `#endif`);
		ctx.results.push(`${callee}(${argsStr}, sizeof(${innerC}), offsetof(${futStructName}, value))`);
		return;
	}

	// msWaitForStruct(fut) → blocking wait + typed inline read of struct value.
	// Emitted by WaitFor builtin for struct return types. Assumes the source future
	// was allocated via msFutureCreateInline (or asyncBridge for struct returns).
	// Casts to the actual typed future struct (msFuture_<T>) to read .value at the
	// correct offset — msFuture_ptr cast would be wrong on 32-bit (WASM) where
	// double/struct alignment differs from void* alignment.
	if (magic == CallMagic.WaitForStruct && node.nodeType != null) {
		const structType = getTypeDesc(g, node.nodeType);
		const futStructName = "msFuture_" + mangle(structType);
		// Ensure the typed future struct is defined
		addLine(sec(g, CSection.Types), `#ifndef ${futStructName}_DEFINED`);
		addLine(sec(g, CSection.Types), `#define ${futStructName}_DEFINED`);
		addLine(sec(g, CSection.Types), `MS_FUTURE_STRUCT(${futStructName}, ${structType});`);
		addLine(sec(g, CSection.Types), `#endif`);
		const futTmp = getTemp(p, "void*");
		const valTmp = getTemp(p, structType);
		emitStmtsLine(p, `${futTmp.snippet} = ${argsStr};`);
		emitStmtsLine(p, `msWaitForReady(${futTmp.snippet});`);
		emitStmtsLine(p, `${valTmp.snippet} = ((${futStructName}*)${futTmp.snippet})->value;`);
		ctx.results.push(valTmp.snippet);
		return;
	}

	// msFutureThenBoxed(input, cb[, onRejected]) → the per-T MS_DEFINE_FUTURE_THEN_BOXED instance,
	// T from the input's Promise<T>. promiseLower picks it for boxed value types.
	if (magic == CallMagic.FutureThenBoxed && cd.arguments.length >= 2 && cd.arguments[0].nodeType != null) {
		const innerT = awaitedType(cd.arguments[0].nodeType!);
		if (innerT != null) {
			const callback = closureFunctionSym(cd.arguments[1]);
			const cbType = callback != null ? callback.symbolType : cd.arguments[1].nodeType;
			const paramType = cbType != null && cbType.kind == TypeKind.Function && cbType.typeChildren.length > 0 ? cbType.typeChildren[0] : innerT;
			const mutated = callback != null && (callback.mutatedParams & 1) != 0;
			const byRef = shouldIndirectParam(g.target, paramType, mutated);
			const withRejected = cd.arguments.length > 2 ? "WithRejected" : "";
			ctx.results.push(`${ensureFutureThenBoxedInstance(g, innerT, byRef)}${withRejected}(${argsStr})`);
			return;
		}
	}

	// Lazy MS_PROMISE_ALL_FOR emission — side-effect only, falls through to normal
	// call emission. When the transform dispatched Promise.all to the typed variant
	// `msPromiseAllFor_msFuture_<T>`, ensure the matching runtime instance is emitted
	// in this translation unit. The #ifndef guard inside emitPromiseAllInstance
	// dedups across repeat calls.
	let finalCallee = callee;
	if (cd.arguments.length >= 1 && cd.arguments[0].nodeType != null
		&& cd.callee.resolvedSym != null && cd.callee.resolvedSym.builtinKind == BuiltinKind.PromiseAllFor) {
		let resultArr = node.nodeType != null ? awaitedType(node.nodeType) : null;
		if (resultArr != null && resultArr.kind == TypeKind.Ref) resultArr = resultArr.typeReturn;
		if (resultArr == null || resultArr.kind != TypeKind.Array) throw new Error(`internal: typed Promise.all call does not resolve to an array: ${typeDisplayNameUnprofiled(node.nodeType)}`);
		const typedName = ensurePromiseAllInstance(g, resultArr);
		if (typedName != "") finalCallee = typedName;
	}
	const firstKind = cd.callee.resolvedSym != null ? cd.callee.resolvedSym.builtinKind : BuiltinKind.None;
	if ((firstKind == BuiltinKind.PromiseRaceFor || firstKind == BuiltinKind.PromiseAnyFor) && node.nodeType != null) {
		finalCallee = ensurePromiseFirstInstance(g, node.nodeType) + (firstKind == BuiltinKind.PromiseRaceFor ? "Race" : "Any");
	}

	emitNrvoOrValueCall(g, p, ctx, node, finalCallee, argsStr, getCalleeReturnType(node), getCalleeFuncType(node));
}
// ===== genExprAssign — evaluate expression and assign to dest =====
// For statement-level: `dest = expr;`

export function genExprAssign(g: CGen, p: CProc, node: Node, destSnippet: string): void {
	const snippet = genExpr(g, p, node);
	addLine(pStmts(p), `${destSnippet} = ${snippet};`);
}

// ===== Binary helpers =====

// Reference parity — ccgexprs.nim:3068: genMagicExpr's default arm is
// internalError("genMagicExpr: " & $op). An operator that reaches codegen without
// having resolved to a C operator or to a call is a checker bug, never codegen
// leniency — emitting the token verbatim hands clang a mis-parse (`a ** b` becomes
// `a * (*b)`). Population measured 0 (self-build + battery 3446 + Neon sweep)
// before this was armed.
function mapBinaryOp(g: CGen, op: string): string {
	const mapped = match (op) {
		"===" | "==" => "==",
		"!==" | "!=" => "!=",
		"&&" => "&&",
		"||" => "||",
		_ => op,
	};
	const isValidCOp = match (mapped) {
		"+" | "-" | "*" | "/" | "%" => true,
		"==" | "!=" | "<" | ">" | "<=" | ">=" => true,
		"&&" | "||" => true,
		"&" | "|" | "^" | "<<" | ">>" => true,
		"=" | "+=" | "-=" | "*=" | "/=" | "%=" => true,
		"&=" | "|=" | "^=" | "<<=" | ">>=" | "," => true,
		_ => false,
	};
	if (!isValidCOp) {
		const pn = g.currentProc != null ? g.currentProc.name : "<toplevel>";
		addCGenError(g, "internal: operator '" + op + "' reached codegen unresolved in " + g.modulePath + " proc " + pn, 0, 0);
	}
	return mapped;
}

function shiftOperandBits(t: Readonly<Type | null>): int32 {
	if (t == null) return 32;
	if ((t.kind == TypeKind.Distinct || t.kind == TypeKind.Alias) && t.typeReturn != null) return shiftOperandBits(t.typeReturn);
	return match (t.kind) {
		TypeKind.Int8 | TypeKind.Uint8 => 8,
		TypeKind.Int16 | TypeKind.Uint16 => 16,
		TypeKind.Int64 | TypeKind.Uint64 => 64,
		_ => 32,
	};
}

function genLogicalShr(g: CGen, node: Readonly<Node>, leftType: Readonly<Type | null>, left: string, right: string): string {
	const bits = shiftOperandBits(leftType);
	const unsignedType = `uint${bits}_t`;
	const resultType = node.nodeType != null ? getTypeDesc(g, node.nodeType) : unsignedType;
	return `((${resultType})${atLeftWidth(g, leftType, bits, resultType)}((${unsignedType})(${left}) >> ((${unsignedType})(${right}) & ${bits - 1})))`;
}

// An 8- or 16-bit shift is computed in the promoted int, so it wraps at the
// left operand's width before it widens to the result type.
function atLeftWidth(g: CGen, leftType: Readonly<Type | null>, bits: int32, resultType: string): string {
	if (bits >= 32) return "";
	const lt = integerTypeOf(leftType);
	if (lt == null) return "";
	const leftC = getTypeDesc(g, lt);
	return leftC == resultType ? "" : `(${leftC})`;
}

function integerTypeOf(t: Type | null): Type | null;
function integerTypeOf(t: Readonly<Type | null>): Readonly<Type | null>;
function integerTypeOf(t: Readonly<Type | null>): Readonly<Type | null> {
	if (t == null) return null;
	if ((t.kind == TypeKind.Distinct || t.kind == TypeKind.Alias) && t.typeReturn != null) return integerTypeOf(t.typeReturn);
	return isIntegerType(t) ? t : null;
}

function isShiftOperand(t: Readonly<Type | null>): boolean {
	return t == null || integerTypeOf(t) != null;
}

function isUnsignedInteger(t: Readonly<Type>): boolean {
	return t.kind == TypeKind.Uint8 || t.kind == TypeKind.Uint16 || t.kind == TypeKind.Uint32 || t.kind == TypeKind.Uint64;
}

function genShift(g: CGen, node: Readonly<Node>, op: string, leftType: Readonly<Type | null>, left: string, right: string): string {
	const bits = shiftOperandBits(leftType);
	const lt = integerTypeOf(leftType);
	if (op == ">>" && lt != null && isUnsignedInteger(lt)) return genLogicalShr(g, node, leftType, left, right);
	const countType = `uint${bits}_t`;
	const resultType = node.nodeType != null ? getTypeDesc(g, node.nodeType) : `int${bits}_t`;
	const operandType = op == "<<" ? countType : `int${bits}_t`;
	return `((${resultType})${atLeftWidth(g, leftType, bits, resultType)}((${operandType})(${left}) ${op} ((${countType})(${right}) & ${bits - 1})))`;
}

function genShiftAssign(op: string, leftType: Readonly<Type | null>, left: string, right: string): string {
	const bits = shiftOperandBits(leftType);
	const unsignedType = `uint${bits}_t`;
	const count = `((${unsignedType})(${right}) & ${bits - 1})`;
	const lt = integerTypeOf(leftType);
	if (op == ">>=" || (lt != null && isUnsignedInteger(lt))) return `(${left} ${op == "<<=" ? "<<=" : ">>="} ${count})`;
	return `(*(${unsignedType}*)&(${left}) ${op == "<<=" ? "<<=" : ">>="} ${count})`;
}

// The operands go unsigned so C's promotion to int cannot overflow (uint16 *
// uint16), and the result wraps at its own width.
function subIntTypeDesc(g: CGen, t: Readonly<Type | null>): string {
	const it = integerTypeOf(t);
	if (it == null || shiftOperandBits(it) >= 32) return "";
	return getTypeDesc(g, t);
}

function isWrappingArithOp(op: string): boolean {
	return op == "+" || op == "-" || op == "*";
}

// (genUnaryExpr, genHiddenDeref, genMemberExpr, genArrayAccess, genConditionalExpr, genTypeAssertion
//  absorbed into iterative discoverExpr/emitExpr above)

// ===== Call Expression =====
// Direct call: foo(args)
// Closure call: callee.fn(callee.env, args) — detected via isDirectCall flag from closureCallMarker

// Emit an extern native call: strip & prefix → &first_arg, add array type suffix.
// Strip & prefix from nativeName. Returns [cleanName, needsAddr].
function stripAddrPrefix(nativeName: string): string {
	if (nativeName.length > 0 && nativeName.charAt(0) == "&") {
		return nativeName.slice(1, nativeName.length);
	}
	return nativeName;
}

function hasAddrPrefix(nativeName: string): boolean {
	return nativeName.length > 0 && nativeName.charAt(0) == "&";
}

function nativeRefArrayReceiver(receiver: Readonly<Node>): Readonly<Type | null> {
	if (receiver.nodeType == null) return null;
	return refArrayBehindUnion(peelTransparentInstance(receiver.nodeType));
}

function refArrayBehindUnion(t: Readonly<Type>): Readonly<Type | null> {
	return t.kind == TypeKind.Union ? refArrayOrNull(unwrapRefNullUnion(t)) : refArrayOrNull(t);
}

function refArrayOrNull(t: Readonly<Type | null>): Readonly<Type | null> {
	return t != null && t.kind == TypeKind.Ref && t.typeReturn != null
		&& t.typeReturn.kind == TypeKind.Array ? t : null;
}

function nativeAddressReceiver(g: CGen, p: CProc, snippet: string, receiver: Readonly<Node>): string {
	return nativeRefArrayReceiver(receiver) != null ? snippet : safeAddrOf(g, p, snippet, receiver, null);
}

function emitNativeCall(g: CGen, p: CProc, nativeName: string, args: Readonly<Node[]>, sym: Readonly<Symbol>): string {
	const needsAddr = hasAddrPrefix(nativeName);
	let cName = stripAddrPrefix(nativeName);

	// reference array: a Ref<Array> receiver is already the msXxxArray* the runtime
	// helper expects. The `&`-prefix convention takes the address of a value-array
	// receiver to form that pointer; for a Ref the address-of and the implied deref
	// cancel (the Ref IS the pointer), so pass the receiver through unchanged.
	const refReceiver = args.length > 0 ? nativeRefArrayReceiver(args[0]) : null;
	const recvT: Readonly<Type | null> = refReceiver != null ? refReceiver
		: args.length > 0 && args[0].nodeType != null ? peelTransparentInstance(args[0].nodeType) : null;
	const recvIsRefArray = refReceiver != null;

	// Array type suffix: ms_array_X → ms_array_X_number/_string/_ref
	if (recvT != null) {
		const recvType: Readonly<Type | null> = recvIsRefArray ? recvT.typeReturn : recvT;
		if (recvType != null && recvType.kind == TypeKind.Array) {
			if (cName.length >= 9 && cName.slice(0, 9) == "ms_array_") {
				if (recvType.typeReturn != null) {
					const ek = recvType.typeReturn.kind;
					if (ek == TypeKind.Number || ek == TypeKind.Float64) {
						cName = cName + "_number";
					} else if (ek == TypeKind.String) {
						cName = cName + "_string";
					} else {
						cName = cName + "_ref";
					}
				}
			}
		}
	}

	// Build call with & on first arg if mutating
	if (needsAddr && args.length > 0) {
		const firstArg = genExpr(g, p, args[0]);
		const recvSnippet = nativeAddressReceiver(g, p, firstArg, args[0]);
		let result = `${cName}(${recvSnippet}`;
		let i = 1;
		while (i < args.length) {
			result = result + `, ${genExpr(g, p, args[i])}`;
			i = i + 1;
		}
		return result + ")";
	}
	return `${cName}(${joinArgs(g, p, args)})`;
}

// ===== Array Literal =====
// Emits runtime array construction based on element type:
//   number[]  → ms_array_number_from(count, (double)e1, ...)
//   string[]  → ms_string_array_new_with(count, e1, ...)
//   other[]   → temp + ms_array_push_ref pattern

function genConstInit(g: CGen, p: CProc, node: Readonly<Node>): string {
	if (node.kind == NodeKind.ObjectLiteral) {
		const d = node.data as ObjectLiteralData;
		const items: string[] = [];
		for (let i = 0; i < d.keys.length; i += 1) items.push(`.${mangleFieldName(d.keys[i])} = ${genConstInit(g, p, d.properties[i])}`);
		return `{ ${items.join(", ")} }`;
	}
	if (node.kind == NodeKind.ArrayLiteral) {
		const d = node.data as ArrayLiteralData;
		const items: string[] = [];
		for (let i = 0; i < d.elements.length; i += 1) items.push(`._${i} = ${genConstInit(g, p, d.elements[i])}`);
		return `{ ${items.join(", ")} }`;
	}
	return genExpr(g, p, node);
}

function genArrayLiteral(g: CGen, p: CProc, node: Readonly<Node>): string {
	const d = node.data as ArrayLiteralData;

	// Tuple literal: C99 compound literal with designated initializers
	if (node.nodeType != null && node.nodeType.kind == TypeKind.Tuple) {
		const typeName = getTypeDesc(g, node.nodeType);
		let result = `(${typeName}){ `;
		let i = 0;
		while (i < d.elements.length) {
			if (i > 0) result = result + ", ";
			result = result + `._${i} = ${genExpr(g, p, d.elements[i])}`;
			i += 1;
		}
		result = result + " }";
		return result;
	}

	// Determine array type name from nodeType — delegates to genArrayType for accurate dispatch
	let arrayTypeName = "msRefArray";
	if (node.nodeType != null) {
		if (node.nodeType.kind == TypeKind.Array || node.nodeType.kind == TypeKind.SizedArray) {
			arrayTypeName = getTypeDesc(g, node.nodeType);
		} else if (node.nodeType.typeName != null && node.nodeType.typeName != "") {
			// Fallback: use string annotation (e.g. "string[]" → "msStringArray")
			arrayTypeName = annotationToC(node.nodeType.typeName);
		}
	}

	// Empty array: C99 compound literal zero-init
	if (d.elements.length == 0) {
		return `(${arrayTypeName})${zeroInit(node.nodeType)}`;
	}

	// A sequence allocates its payload once, then assigns each element in place
	// (string arrays already lowered to an msStringArrayFromArr CallExpr by nativeLower)
	const isSizedArray = node.nodeType != null && node.nodeType.kind == TypeKind.SizedArray;
	const tmp = getTemp(p, arrayTypeName);
	const tmpName = tmp.snippet;
	emitStmtsLine(p, `${tmpName} = (${arrayTypeName})${zeroInit(node.nodeType)};`);
	if (!isSizedArray) {
		const literalElem = node.nodeType != null ? node.nodeType.typeReturn : null;
		const literalPayload = mayCarryForeignAlignment(literalElem)
			? `msArrayPayloadNewAligned(${d.elements.length}, sizeof(${tmpName}.p->data[0]), _Alignof(__typeof__(${tmpName}.p->data[0])))`
			: `msArrayPayloadNew(${d.elements.length}, sizeof(${tmpName}.p->data[0]))`;
		emitStmtsLine(p, `${tmpName}.p = (__typeof__(${tmpName}.p))${literalPayload};`);
		emitStmtsLine(p, `${tmpName}.len = ${d.elements.length};`);
	}
	const slots = isSizedArray ? `${tmpName}.data` : `${tmpName}.p->data`;
	if (node.flags.has(NodeFlag.ConstData)) {
		const blobItems: string[] = [];
		for (const e of d.elements) blobItems.push(genConstInit(g, p, e));
		emitStmtsLine(p, `{ static const __typeof__(${slots}[0]) blob[] = { ${blobItems.join(", ")} }; memcpy(${slots}, blob, sizeof(blob)); }`);
		return tmpName;
	}
	let i = 0;
	while (i < d.elements.length) {
		emitStmtsLine(p, `${slots}[${i}] = ${genExpr(g, p, d.elements[i])};`);
		i += 1;
	}
	return tmpName;
}

// ===== Tests =====

import { parseSource } from "../../parser/statements/validation";
import "../../parser/statements/core";

function exprSnippet(input: string): string {
	const pr = parseSource(input);
	if (!pr.ok) return "PARSE_ERROR";
	const prog = pr.value;
	const pd = prog.data as ProgramData;
	if (pd.programStmts.length == 0) return "NO_STMTS";
	const stmt = pd.programStmts[0];
	if (stmt.kind != NodeKind.ExprStmt) return "NOT_EXPR_STMT";
	const es = stmt.data as ExprStmtData;
	const facts = new CEmissionFacts();
	const alive = createAliveSet();
	const g = createCGen(null as unknown as CheckerContext, "", alive, facts);
	const p = createProc("test", "void", true);
	return genExpr(g, p, es.expr);
}

test "integer" { assert exprSnippet("42;") == "42"; }

test "float" { assert exprSnippet("3.14;") == "3.14"; }

test "zero" { assert exprSnippet("0;") == "0"; }

test "simple string uses pool ref" {
	const result = exprSnippet("\"hello\";");
	assert result == "MS_STRING_LIT(&TMP_STR_1, 5)";
}

test "true" { assert exprSnippet("true;") == "MS_TRUE"; }

test "false" { assert exprSnippet("false;") == "MS_FALSE"; }

test "null literal" { assert exprSnippet("null;") == "MS_NIL"; }

test "simple name" { assert exprSnippet("foo;") == "foo"; }

test "addition" { assert exprSnippet("a + b;") == "(a + b)"; }

test "equality" { assert exprSnippet("x === y;") == "(x == y)"; }

test "not equal" { assert exprSnippet("x !== y;") == "(x != y)"; }

test "nested" { assert exprSnippet("a + b * c;") == "(a + (b * c))"; }

test "negation" { assert exprSnippet("-x;") == "(-(x))"; }

test "logical not" { assert exprSnippet("!flag;") == "(!(flag))"; }

test "no args" { assert exprSnippet("foo();") == "foo()"; }

test "with args" { assert exprSnippet("foo(a, b);") == "foo(a, b)"; }

test "nested call" { assert exprSnippet("foo(bar(x));") == "foo(bar(x))"; }

test "dot access" { assert exprSnippet("obj.x;") == "obj.x"; }

test "bracket access" { assert exprSnippet("arr[0];") == "arr[0]"; }

test "expression index" { assert exprSnippet("arr[i + 1];") == "arr[(i + 1)]"; }

test "conditional" { assert exprSnippet("a ? b : c;") == "(a ? b : c)"; }

test "empty array" {
	// Without nodeType, falls back to generic msRefArray
	assert exprSnippet("[];") == "(msRefArray){0}";
}

test "array with elements no type" {
	// Without nodeType (no checker), falls back to a generic msRefArray temp
	const result = exprSnippet("[1, 2, 3];");
	// Returns temp name (setup emitted to proc stmts)
	assert result.length > 0;
}

test "postfix increment" { assert exprSnippet("x++;") == "(x++)"; }

test "prefix increment" { assert exprSnippet("++x;") == "(++x)"; }

test "postfix decrement" { assert exprSnippet("x--;") == "(x--)"; }

test "prefix decrement" { assert exprSnippet("--x;") == "(--x)"; }

test "a new expression whose type did not resolve is refused, not given a TypeInfo by name" {
	const pr = parseSource("new Foo();");
	assert pr.ok;
	if (!pr.ok) return;
	const stmt = (pr.value.data as ProgramData).programStmts[0];
	const facts = new CEmissionFacts();
	const alive = createAliveSet();
	const g = createCGen(null as unknown as CheckerContext, "", alive, facts);
	const p = createProc("test", "void", true);
	genExpr(g, p, (stmt.data as ExprStmtData).expr);
	assert g.errors.length == 1;
	assert g.errors[0].message.contains("TypeInfo");
}

test "move identifier" { assert exprSnippet("move x;") == "x"; }

test "move call" { assert exprSnippet("move f();") == "f()"; }

test "deeply nested binary (100 levels)" {
	// Build: a + a + a + ... (100 times) → deeply nested left-recursive BinaryExpr
	let input = "a";
	let i = 0;
	while (i < 99) {
		input = input + " + a";
		i += 1;
	}
	input = input + ";";
	const result = exprSnippet(input);
	// Should not stack overflow and should produce valid output
	assert result.length > 0;
	// Innermost pair should be (a + a)
	let hasInner = false;
	let j = 0;
	while (j < result.length - 7) {
		if (result.slice(j, j + 7) == "(a + a)") {
			hasInner = true;
		}
		j += 1;
	}
	assert hasInner;
}

test "deeply nested calls (50 levels)" {
	// Build: f(f(f(... f(x) ...)))
	let input = "";
	let i = 0;
	while (i < 50) {
		input = input + "f(";
		i += 1;
	}
	input = input + "x";
	i = 0;
	while (i < 50) {
		input = input + ")";
		i += 1;
	}
	input = input + ";";
	const result = exprSnippet(input);
	assert result.length > 0;
	// Should contain f(f( pattern
	let hasNested = false;
	let j = 0;
	while (j < result.length - 4) {
		if (result.slice(j, j + 4) == "f(f(") {
			hasNested = true;
		}
		j += 1;
	}
	assert hasNested;
}

test "deeply nested ternary (30 levels)" {
	// Build: a ? b : (a ? b : (a ? b : ... c))
	let input = "";
	let i = 0;
	while (i < 30) {
		input = input + "a ? b : ";
		i += 1;
	}
	input = input + "c;";
	const result = exprSnippet(input);
	assert result.length > 0;
}

function exprErrors(input: string): string {
	const pr = parseSource(input);
	if (!pr.ok) return "PARSE_ERROR";
	const pd = pr.value.data as ProgramData;
	const es = pd.programStmts[0].data as ExprStmtData;
	const facts = new CEmissionFacts();
	const alive = createAliveSet();
	const g = createCGen(null as unknown as CheckerContext, "", alive, facts);
	genExpr(g, createProc("test", "void", true), es.expr);
	let messages = "";
	for (const e of g.errors) messages = messages + e.message + "\n";
	return messages;
}

test "an await that reaches codegen unlowered is an internal error naming it" {
	assert exprErrors("await p;").contains("internal: AwaitExpr reached C codegen unlowered at 1:");
}

test "an unlowered kind nested in a lowered one is still an internal error" {
	assert exprErrors("a + (await p);").contains("internal: AwaitExpr reached C codegen unlowered");
}

test "unsigned right shift is a logical shift of the operand width with a masked count" {
	assert exprSnippet("a >>> b;") == "((uint32_t)((uint32_t)(a) >> ((uint32_t)(b) & 31)))";
}

import { checkProgram } from "../../checker/checkPass";

function lastNewRunsInit(input: string): boolean {
	const pr = parseSource(input);
	if (!pr.ok) return false;
	const ctx = checkProgram(pr.value);
	const stmts = (pr.value.data as ProgramData).programStmts;
	const last = stmts[stmts.length - 1];
	if (last.kind != NodeKind.ExprStmt) return false;
	const newExpr = (last.data as ExprStmtData).expr;
	if (newExpr.kind != NodeKind.NewExpr) return false;
	const p = createProc("test", "void", true);
	const facts = new CEmissionFacts();
	const alive = createAliveSet();
	const tmp = genExpr(createCGen(ctx, "owner.ms", alive, facts), p, newExpr);
	return readProcStmts(p).contains(`_init(${tmp});`);
}

test "a bare new of a generic class instance runs the instance class's _init" {
	assert lastNewRunsInit("class Box<T> { tag: string = \"init\"; items: T[] = []; }\nnew Box<string>();");
}

test "a bare new of a two-parameter or nested generic class instance runs its _init" {
	assert lastNewRunsInit("class Pair<A, B> { a: A[] = []; b: B[] = []; }\nnew Pair<string, int32>();");
	assert lastNewRunsInit("class Box<T> { items: T[] = []; }\nnew Box<Box<string>>();");
}

test "a bare new of a plain class runs its _init" {
	assert lastNewRunsInit("class Plain { tag: string = \"init\"; }\nnew Plain();");
}
