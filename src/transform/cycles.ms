// canFormAcycle (NIM-REF AN-20). Answers "can a reference cycle pass THROUGH
// cells of this type", not "does this type transitively contain a ref".
// A walk is cyclic only when it returns to the origin through >=1 Ref hop,
// or reaches a closure (reference tyProc ccClosure arm).
//
// Identity for the back-edge check and the recursion guard is the resolved
// type NAME (typeName | anonTypeName | monoInstanceName, which an instance body shares
// with its instance; typeKey for an array) —
// the MS-native ItemId under per-module type copies (NIM-REF CK-19).
//
// Intermediate results depend on the walk origin and MUST NOT be memoized;
// only entry-level answers go to the caller-owned caches (the reference uses
// a fresh marker per query and no cache at all).
//
// Unknown pointee (Ref with null typeReturn) is conservatively cyclic.
// A class that is extended (OpenClass) is open to the subclasses noted on it, as an interface
// or unnamed record is open to the object types the checker accepted behind it: a cycle can run
// through any of them, so a hierarchy whose subtypes cannot reach back and cannot form a cycle
// themselves stays acyclic. An extended class without notes is cyclic, the reference non-final rule.

import { Symbol, Type, TypeKind, TypeFlag, SymbolKind } from "../ast/node";
import { NameSet, createNameSet, createSharingNameSet, nameSetTypeKey, nameSetRememberTypeKey, nameSetAdd, nameSetContains } from "./context";
import { isAwaitable, unwrapRefNullUnion, isUnknownType, genericParamsOf, instantiateGenericBody, nominalTypeKey, countedEvictElement, isAtomicRef, isOwnedRef, isUnownedRef, genericOwnerOf, unwrapRef, heldBeyond, heldBeyondRecord, heldBeyondSym, heldRecordKey, opensToHeld, subclassesOf, isOwnedClosure, isPlainFunctionPointer, hasGenericParams, hasTypeIdentity, isStdCollection, createPrimitive, createArray, createTypeRef, numberType } from "../checker/types";
import { anonTypeName, isAnonTypeName, typeKey } from "../codegen/c/types";
import { monoInstanceName } from "../monomorphize/registry";
import { hasSymbolKey } from "../checker/symbol";
import { lowerReadsOn, lowerReadsModule, lowerSymKey, recordLowerRead, SUBCLASSES_READ, HELD_READ } from "../compiler/transam/lowerReads";

// The holder keeps a type's identity for its own lifetime: a pass that rewrites a type's
// fields in place between two classifications of it must use a fresh cache.
// A debug or test build keeps a class whose cycles all pass an owned edge under the collector, so a
// garbage owned cycle is found and reported instead of leaking as it does in a release build.
let _checkOwnedCycles = true;

export function setOwnedCycleCheck(on: boolean): void {
	_checkOwnedCycles = on;
}

// The class can form a cycle in this build only because owned edges count as plain ones here.
export function formsOnlyOwnedCycles(t: Type): boolean {
	if (!_checkOwnedCycles) return false;
	_checkOwnedCycles = false;
	try {
		return !canFormAcycle(t, createNameSet(), createNameSet());
	} finally {
		_checkOwnedCycles = true;
	}
}

// The debug classification, where owned edges count as plain ones: a type it accepts can hold a chain of any depth.
export function canFormAcycleCountingOwned(t: Type | null, cyclicCache: NameSet, acyclicCache: NameSet): boolean {
	const was = _checkOwnedCycles;
	_checkOwnedCycles = true;
	try {
		return canFormAcycle(t, cyclicCache, acyclicCache);
	} finally {
		_checkOwnedCycles = was;
	}
}

// The release classification, which a build-independent rule (an owned closure's environment) must use.
export function canFormAcycleInRelease(t: Type): boolean {
	const was = _checkOwnedCycles;
	_checkOwnedCycles = false;
	try {
		return canFormAcycle(t, createNameSet(), createNameSet());
	} finally {
		_checkOwnedCycles = was;
	}
}

function typeIdentity(t: Type, holder: NameSet): string {
	const known = nameSetTypeKey(holder, t);
	if (known != null) return known;
	const key = identityOf(t);
	nameSetRememberTypeKey(holder, t, key);
	return key;
}

function identityOf(t: Type): string {
	if (t.typeInst != null) return identityOf(t.typeInst);
	if (t.kind == TypeKind.GenericInstance) {
		if (t.typeName != "") return monoInstanceName(t) + edgeKindsOf(t.typeChildren);
		return "";
	}
	if (t.kind == TypeKind.Array || t.kind == TypeKind.SizedArray || t.kind == TypeKind.Span) return typeKey(t) + edgeMarks(edgeKindAt(t.typeReturn, 0));
	if (t.typeName != "" && !isAnonTypeName(t.typeName)) {
		if (t.kind != TypeKind.Struct && t.kind != TypeKind.Union) return t.typeName;
		return t.sym != null && t.sym.instantiatedFrom != null ? t.typeName : nominalTypeKey(t);
	}
	if (t.typeNames.length > 0) return anonTypeName(t);
	return "";
}

// The output spelling of an instance is the same for `Vec<Owned<T>>` and `Vec<T>`, but an owned and a plain
// element are different edges here, so the visited key carries each argument's edge kinds.
function edgeKindsOf(args: Readonly<Unowned<Type>[]>): string {
	let marks = "";
	for (const a of args) marks = marks + edgeKindAt(a, 0) + ",";
	return edgeMarks(marks);
}

function edgeMarks(marks: string): string {
	return marks.includes("o") || marks.includes("u") ? "#" + marks : "";
}

function edgeKindAt(t: Readonly<Type | null>, depth: int32): string {
	if (t == null || depth > 8) return "";
	return match (t.kind) {
		TypeKind.Ref => (isOwnedRef(t) ? "o" : isUnownedRef(t) ? "u" : "p") + edgeKindAt(t.typeReturn, depth + 1),
		TypeKind.Array | TypeKind.SizedArray | TypeKind.Span => "[" + edgeKindAt(t.typeReturn, depth + 1) + "]",
		TypeKind.GenericInstance => "<" + t.typeChildren.map((c: Readonly<Type>): string => edgeKindAt(c, depth + 1)).join(",") + ">",
		TypeKind.Union => {
			const held = unwrapRefNullUnion(t);
			return held == null ? "" : edgeKindAt(held, depth + 1);
		},
		_ => "",
	};
}

function heldKey(held: Type, holder: NameSet): string {
	const named = held.typeName != "" && !isAnonTypeName(held.typeName);
	return hasGenericParams(held) || (named && !hasTypeIdentity(held)) ? "" : typeIdentity(held, holder);
}

function visitKey(key: string, sawPlainEdge: boolean): string {
	return sawPlainEdge ? key + "+" : key;
}

function cfaAux(t: Type | null, origKey: string, withRef: boolean, sawPlainEdge: boolean, marker: NameSet, hopCounted: boolean = false): boolean {
	if (t == null) return false;
	return match (t.kind) {
		TypeKind.Ref => {
			if (t.typeReturn == null) return true;
			if (isUnownedRef(t)) return false;
			const ownedHop = !_checkOwnedCycles && isOwnedRef(t);
			const collectionCell = t.typeReturn.kind == TypeKind.Array || isStdCollection(t.typeReturn);
			return cfaAux(t.typeReturn, origKey, true, sawPlainEdge || !(ownedHop || collectionCell), marker, t.typeReturn.kind == TypeKind.GenericInstance);
		},
		TypeKind.Function => !isOwnedClosure(t),
		TypeKind.Unknown => true,
		TypeKind.Struct => {
			if (extendedWithoutNotes(t, t)) return true;
			const key = typeIdentity(t, marker);
			if (withRef && key != "" && key == origKey) return sawPlainEdge;
			if (key != "") {
				if (nameSetContains(marker, visitKey(key, sawPlainEdge))) return false;
				nameSetAdd(marker, visitKey(key, sawPlainEdge));
			}
			return cfaStructFields(t, t, origKey, withRef, sawPlainEdge, marker);
		},
		TypeKind.Union => {
			const key = typeIdentity(t, marker);
			if (withRef && key != "" && key == origKey) return sawPlainEdge;
			if (key != "") {
				if (nameSetContains(marker, visitKey(key, sawPlainEdge))) return false;
				nameSetAdd(marker, visitKey(key, sawPlainEdge));
			}
			for (const variant of t.typeChildren) {
				if (cfaAux(variant, origKey, withRef, sawPlainEdge, marker)) return true;
			}
			return false;
		},
		TypeKind.Tuple => {
			for (const child of t.typeChildren) {
				if (cfaAux(child, origKey, withRef, sawPlainEdge, marker)) return true;
			}
			return false;
		},
		TypeKind.GenericInstance => {
			// A Promise is a reference to a future, an inheritable object holding its value and
			// its callbacks' closures (NIM-REF AN-20).
			if (isAwaitable(t)) return true;
			if (t.typeReturn == null) {
				const params = genericParamsOf(t);
				if (params != "") instantiateGenericBody(t, params);
			}
			const key = typeIdentity(t, marker);
			if (withRef && key != "" && key == origKey) return sawPlainEdge;
			if (key != "") {
				if (nameSetContains(marker, visitKey(key, sawPlainEdge))) return false;
				nameSetAdd(marker, visitKey(key, sawPlainEdge));
			}
			return cfaInstanceBody(t.typeReturn, t, origKey, withRef, sawPlainEdge, marker, hopCounted);
		},
		TypeKind.Array | TypeKind.SizedArray | TypeKind.Span => {
			const key = typeIdentity(t, marker);
			if (withRef && key == origKey) return sawPlainEdge;
			if (nameSetContains(marker, visitKey(key, sawPlainEdge))) return false;
			nameSetAdd(marker, visitKey(key, sawPlainEdge));
			return cfaAux(t.typeReturn, origKey, withRef, sawPlainEdge, marker);
		},
		TypeKind.Varargs => {
			if (t.typeChildren.length > 0) return cfaAux(t.typeChildren[0], origKey, withRef, sawPlainEdge, marker);
			return false;
		},
		TypeKind.Distinct | TypeKind.Alias | TypeKind.Var | TypeKind.Sink | TypeKind.Lent | TypeKind.Result => cfaAux(t.typeReturn, origKey, withRef, sawPlainEdge, marker),
		_ => holdsNoCell(t),
	};
}

function holdsNoCell(t: Type): boolean {
	return match (t.kind) {
		TypeKind.Number | TypeKind.String | TypeKind.Boolean | TypeKind.Void | TypeKind.Char | TypeKind.Null | TypeKind.Never
			| TypeKind.Int8 | TypeKind.Int16 | TypeKind.Int32 | TypeKind.Int64
			| TypeKind.Uint8 | TypeKind.Uint16 | TypeKind.Uint32 | TypeKind.Uint64
			| TypeKind.Float32 | TypeKind.Float64 | TypeKind.BigInt | TypeKind.CString
			| TypeKind.Enum | TypeKind.StringLiteral | TypeKind.EnumLiteral | TypeKind.BooleanLiteral | TypeKind.NumberLiteral
			| TypeKind.Set | TypeKind.None | TypeKind.NonPrimitive
			| TypeKind.Ptr | TypeKind.Borrow | TypeKind.Cursor | TypeKind.Module | TypeKind.GenericParam | TypeKind.Inferred => false,
		TypeKind.Ref | TypeKind.Varargs | TypeKind.Span | TypeKind.Sink | TypeKind.Lent | TypeKind.Var | TypeKind.Result => false,
		TypeKind.Pending | TypeKind.TypeReference | TypeKind.Error | TypeKind.Conditional
			| TypeKind.IndexedAccess | TypeKind.KeyOf | TypeKind.Mapped | TypeKind.Intersection
			| TypeKind.Struct | TypeKind.Union | TypeKind.Tuple | TypeKind.GenericInstance | TypeKind.Array | TypeKind.SizedArray
			| TypeKind.Function | TypeKind.Unknown | TypeKind.Distinct | TypeKind.Alias => {
			throw new Error(`internal: cycle classification reached ${t.kind.toString()} (type "${t.typeName}")`);
		},
		_ => {
			throw new Error(`internal: cycle classification reached an unlisted type kind ${t.kind.toString()}`);
		},
	};
}

// A subclass holds its parent's fields flattened among its own, so its parent is no edge to walk.
function cfaStructFields(t: Type, noted: Type, origKey: string, withRef: boolean, sawPlainEdge: boolean, marker: NameSet): boolean {
	if (t.typeExtra != null && !t.typeFlags.has(TypeFlag.HasInheritedFields) && cfaAux(t.typeExtra, origKey, withRef, sawPlainEdge, marker)) return true;
	for (const child of t.typeChildren) {
		if (cfaAux(child, origKey, withRef, sawPlainEdge, marker)) return true;
	}
	return cfaHeldBeyond(t, noted, origKey, withRef, sawPlainEdge, marker);
}

function extendedWithoutNotes(t: Type, noted: Type): boolean {
	const holder = genericOwnerOf(noted);
	if (holder != null && notingSubclassFacts(holder)) noteSubclassFact(WALK_OPEN, instanceArg(holder, t, noted), holder);
	return t.typeFlags.has(TypeFlag.OpenClass) && subclassesOf(noted) == null;
}

// Whether a class is extended anywhere in the program, a fact of the whole program a lowering that reads it records.
export function isOpenClass(t: Type): boolean {
	if (t.sym != null) {
		const holder = t.sym.instantiatedFrom ?? t.sym;
		if (notingSubclassFacts(holder)) noteSubclassFact(WALK_FLAG, instanceArg(holder, t, t), holder);
	}
	return t.typeFlags.has(TypeFlag.OpenClass);
}

// The subclasses noted on a class are a fact of the whole program (NIM-REF AN-20): what a walk
// gets from them is recorded under the class as the answer a fresh walk from the subclasses gives,
// and asked again of the program as it stands, so a subclass that changes no answer changes no unit.
// The walks inside that part are covered by its answer and record nothing of their own.
const WALK_CFA = "cfa";
const WALK_IMPL = "impl";
const WALK_REACH = "reach";
const WALK_CUSTODY = "custody";
const WALK_OPEN = "open";
const WALK_FLAG = "flag";
const WALK_ADDS = "adds";
const WALK_SET = "set";

let _inPart = 0;
let _recomputing = false;
let _factsModule = "";
let _factsTaken = new HashSet<string>();

// A kept session's lowering is reused across builds, so it takes each subclass fact it read with the walk that answers it
// again; the session asks the walk before it reuses the lowering, as a stored unit's reads are asked before it loads.
export type SubclassFactSink = (key: string, holder: Symbol, digest: string, now: () => string) => void;
let _keptFacts: SubclassFactSink | null = null;

export function installSubclassFactSink(sink: SubclassFactSink | null): SubclassFactSink | null {
	const outer = _keptFacts;
	_keptFacts = sink;
	return outer;
}

function subclassPart(walk: string, args: string, noted: Type, each: (sub: Type) => boolean): boolean {
	const holder = genericOwnerOf(noted);
	if (holder != null) noteSubclassFact(walk, args, holder);
	const subs = subclassesOf(noted);
	if (subs == null) return false;
	_inPart += 1;
	try {
		for (const sub of subs) if (each(sub)) return true;
		return false;
	} finally {
		_inPart -= 1;
	}
}

function notingSubclassFacts(holder: Symbol): boolean {
	return holder.symbolKind == SymbolKind.Class && (notingFacts() || (_keptFacts != null && _inPart == 0 && !_recomputing));
}

function notingFacts(): boolean {
	return _inPart == 0 && !_recomputing && lowerReadsOn() && lowerReadsModule() != "";
}

// The types the checker accepted behind an interface or unnamed record are a fact of the whole program
// too: a module added later can give one to a slot a stored unit walked, so they are recorded as the
// subclasses are, under the slot.
function heldPart(walk: string, args: string, slot: Type, each: (held: Type) => boolean): boolean {
	if (heldIsProgramFact(slot) && notingFacts()) noteHeldFact(walk, args, slot);
	const held = heldBeyond(slot);
	if (held.length == 0) return false;
	_inPart += 1;
	try {
		for (const h of held) if (each(h)) return true;
		return false;
	} finally {
		_inPart -= 1;
	}
}

// The types held beyond a slot, for a reader that compares them instead of walking them: the read is the set itself.
export function heldMembers(slot: Type): Type[] {
	noteHeldSet(slot);
	return heldBeyond(slot);
}

export function noteHeldSet(slot: Type): void {
	if (heldIsProgramFact(slot) && notingFacts()) noteHeldFact(WALK_SET, "", slot);
}

// A slot whose symbol has no key is local to the module that minted it (a closure environment): only that module can
// accept a type behind it, and its unit carries those notes, so the set is no fact of the rest of the program.
function heldIsProgramFact(slot: Type): boolean {
	return opensToHeld(slot) && (slot.sym == null || hasSymbolKey(slot.sym));
}

function noteHeldFact(walk: string, args: string, slot: Type): void {
	takeFactsOf(lowerReadsModule());
	const key = `${walk}|${_checkOwnedCycles ? "o" : "r"}|${args.length}|${args}${slot.sym != null ? "s" + lowerSymKey(slot.sym) : "a" + heldRecordKey(slot)}`;
	if (_factsTaken.has("held " + key)) return;
	_factsTaken.add("held " + key);
	recordLowerRead("", HELD_READ, key, partFact(walk, _checkOwnedCycles, args, heldBeyond(slot)));
}

function takeFactsOf(module: string): void {
	if (module == _factsModule) return;
	_factsModule = module;
	_factsTaken = new HashSet<string>();
}

// The answer a recorded held fact has in the program as it stands, or null when its interface is not one this build holds.
export function heldFactNow(key: string, symOf: (key: string) => Symbol | null): string | null {
	const a = key.indexOf("|");
	const b = key.indexOf("|", a + 1);
	const c = key.indexOf("|", b + 1);
	if (a < 0 || b < 0 || c < 0) throw new Error(`internal: the held fact key '${key}' has no walk, mode and argument length`);
	const len = parseInt(key.substring(b + 1, c)) as int32;
	const args = key.substring(c + 1, c + 1 + len);
	const slot = key.substring(c + 1 + len);
	let held: Type[];
	if (slot.startsWith("s")) {
		const sym = symOf(slot.substring(1));
		if (sym == null) return null;
		held = heldBeyondSym(sym);
	} else if (slot.startsWith("a")) {
		const nl = slot.indexOf("\n");
		if (nl < 0) throw new Error(`internal: the held fact key '${key}' names a record without its identity`);
		held = heldBeyondRecord(slot.substring(1, nl), slot.substring(nl + 1));
	} else throw new Error(`internal: the held fact key '${key}' names neither an interface nor a record`);
	return partFact(key.substring(0, a), key.substring(a + 1, b) == "o", args, held);
}

function noteSubclassFact(walk: string, args: string, holder: Symbol): void {
	if (!notingSubclassFacts(holder)) return;
	const owned = _checkOwnedCycles;
	const question = `${walk}|${owned ? "o" : "r"}|${args.length}|${args}`;
	if (_keptFacts != null) _keptFacts(question, holder, subclassFactOf(walk, owned, args, holder), (): string => subclassFactOf(walk, owned, args, holder));
	if (!notingFacts()) return;
	takeFactsOf(lowerReadsModule());
	const key = question + lowerSymKey(holder);
	if (_factsTaken.has(key)) return;
	_factsTaken.add(key);
	recordLowerRead("", SUBCLASSES_READ, key, subclassFactOf(walk, owned, args, holder));
}

// The answer a recorded subclass fact has in the program as it stands, or null when its class is not one this build holds.
export function subclassFactNow(key: string, holderOf: (key: string) => Symbol | null): string | null {
	const a = key.indexOf("|");
	const b = key.indexOf("|", a + 1);
	const c = key.indexOf("|", b + 1);
	if (a < 0 || b < 0 || c < 0) throw new Error(`internal: the subclass fact key '${key}' has no walk, mode and argument length`);
	const len = parseInt(key.substring(b + 1, c)) as int32;
	const args = key.substring(c + 1, c + 1 + len);
	const holder = holderOf(key.substring(c + 1 + len));
	if (holder == null) return null;
	return subclassFactOf(key.substring(0, a), key.substring(a + 1, b) == "o", args, holder);
}

// The checker marks the body a subclass extends: the class's own struct, or the body of one instance of a generic
// class. A body built for an instance has no name of its own, so the instance holding it names it.
function instanceArg(holder: Symbol, body: Type, noted: Type): string {
	if (declaredStruct(holder) == body) return "";
	const name = identityOf(noted.kind == TypeKind.GenericInstance ? noted : body);
	if (name == "") throw new Error(`internal: an instance of class ${holder.name} has no identity to record a subclass fact under`);
	return name;
}

function extendsInstance(written: Type, instance: string): boolean {
	const base = unwrapRef(written);
	if (base.kind != TypeKind.GenericInstance) return hasTypeIdentity(base) && identityOf(base) == instance;
	if (identityOf(base) == instance) return true;
	const body = instanceBody(base);
	const own = body != null && body.kind == TypeKind.Ref ? body.typeReturn : body;
	return own != null && hasTypeIdentity(own) && identityOf(own) == instance;
}

function extendedBody(holder: Symbol, instance: string): boolean {
	if (instance == "") {
		const own = declaredStruct(holder);
		if (own == null) throw new Error(`internal: class ${holder.name} has no struct of its own to read OpenClass off`);
		return own.typeFlags.has(TypeFlag.OpenClass);
	}
	const subs = subclassListOf(holder);
	if (subs == null) return false;
	for (const sub of subs) if (sub.typeExtra != null && extendsInstance(sub.typeExtra, instance)) return true;
	return false;
}

function declaredStruct(holder: Symbol): Type | null {
	const own = holder.symbolType;
	const body = own != null && own.kind == TypeKind.Ref ? own.typeReturn : own;
	return body != null && body.kind == TypeKind.Struct ? body : null;
}

function subclassListOf(holder: Symbol): Type[] | null {
	if (holder.subclasses != null) return holder.subclasses;
	return holder.instantiatedFrom != null ? holder.instantiatedFrom.subclasses : null;
}

function anyMember(subs: Type[] | null, each: (sub: Type) => boolean): boolean {
	if (subs == null) return false;
	for (const sub of subs) if (each(sub)) return true;
	return false;
}

function subclassFactOf(walk: string, ownedCycles: boolean, args: string, holder: Symbol): string {
	const yes = (b: boolean): string => b ? "1" : "0";
	if (walk == WALK_FLAG) return yes(extendedBody(holder, args));
	if (walk == WALK_OPEN) return yes(subclassListOf(holder) == null && extendedBody(holder, args));
	return partFact(walk, ownedCycles, args, subclassListOf(holder));
}

// The answer a fresh walk of one part gives: whether any of its members, a subclass or a held type, lets the walk's question be answered yes.
function partFact(walk: string, ownedCycles: boolean, args: string, members: Type[] | null): string {
	const wasMode = _checkOwnedCycles;
	const wasRecomputing = _recomputing;
	_checkOwnedCycles = ownedCycles;
	_recomputing = true;
	try {
		const yes = (b: boolean): string => b ? "1" : "0";
		if (walk == WALK_SET) return members == null ? "" : members.map((m: Type): string => typeKey(m)).sort().join(";");
		if (walk == WALK_CFA) {
			const marker = createNameSet();
			const withRef = args.charAt(0) == "1";
			const sawPlainEdge = args.charAt(1) == "1";
			const origKey = args.substring(2);
			return yes(anyMember(members, (sub: Type): boolean => heldKey(sub, marker) == "" || cfaAux(sub, origKey, withRef, sawPlainEdge, marker)));
		}
		if (walk == WALK_IMPL) {
			const cyclicCache = createNameSet();
			const seen = createNameSet();
			const slots: Type[] = [];
			const nested: boolean[] = [];
			if (anyMember(members, (sub: Type): boolean => implementerVisit(sub, seen, slots, nested, false, cyclicCache))) return "1";
			return yes(implementerWalk(slots, nested, seen, cyclicCache));
		}
		if (walk == WALK_REACH) {
			const marker = createNameSet();
			return yes(anyMember(members, (sub: Type): boolean => heldKey(sub, marker) == "" || reachesHolder(sub, args, marker)));
		}
		if (walk == WALK_CUSTODY) {
			const cyclicCache = createNameSet();
			const acyclicCache = createNameSet();
			const marker = createSharingNameSet(cyclicCache);
			return yes(anyMember(members, (sub: Type): boolean => heldKey(sub, marker) == "" || custodyEdgeAux(sub, true, cyclicCache, acyclicCache, marker)));
		}
		if (walk == WALK_ADDS) {
			const cyclicCache = createNameSet();
			const acyclicCache = createNameSet();
			const marker = createSharingNameSet(cyclicCache);
			return yes(anyMember(members, (sub: Type): boolean => heldKey(sub, marker) == "" || addsAux(sub, false, cyclicCache, acyclicCache, marker)));
		}
		throw new Error(`internal: a part fact of unknown walk '${walk}'`);
	} finally {
		_checkOwnedCycles = wasMode;
		_recomputing = wasRecomputing;
	}
}

// An interface, unnamed record or extended class stands for every object type a cell of it can be;
// a cycle can run through any of them. One with generic parameters, or with no key to mark a walk
// by, has fields no walk can see, so it counts as closing one.
function cfaHeldBeyond(t: Type, noted: Type, origKey: string, withRef: boolean, sawPlainEdge: boolean, marker: NameSet): boolean {
	if (heldPart(WALK_CFA, `${withRef ? 1 : 0}${sawPlainEdge ? 1 : 0}${origKey}`, t, (held: Type): boolean => heldKey(held, marker) == "" || cfaAux(held, origKey, withRef, sawPlainEdge, marker))) return true;
	return subclassPart(WALK_CFA, `${withRef ? 1 : 0}${sawPlainEdge ? 1 : 0}${origKey}`, noted, (sub: Type): boolean => heldKey(sub, marker) == "" || cfaAux(sub, origKey, withRef, sawPlainEdge, marker));
}

function cfaInstanceBody(body: Type | null, noted: Type, origKey: string, withRef: boolean, sawPlainEdge: boolean, marker: NameSet, hopCounted: boolean = false): boolean {
	if (body == null) return false;
	if (body.kind == TypeKind.Ref) {
		if (body.typeReturn == null) return true;
		return cfaInstanceBody(body.typeReturn, noted, origKey, true, sawPlainEdge || !hopCounted, marker);
	}
	if (body.kind == TypeKind.Struct) {
		if (extendedWithoutNotes(body, noted)) return true;
		return cfaStructFields(body, noted, origKey, withRef, sawPlainEdge, marker);
	}
	if (body.kind == TypeKind.Union) {
		for (const variant of body.typeChildren) {
			if (cfaAux(variant, origKey, withRef, sawPlainEdge, marker)) return true;
		}
		return false;
	}
	return cfaAux(body, origKey, withRef, sawPlainEdge, marker);
}

function skipAbstract(t: Type): Type {
	let s = t;
	while ((s.kind == TypeKind.Distinct || s.kind == TypeKind.Alias) && s.typeReturn != null) s = s.typeReturn;
	return s;
}

export function canFormAcycle(t: Type | null, cyclicCache: NameSet, acyclicCache: NameSet): boolean {
	if (t == null) return false;
	let subject: Type | null = skipAbstract(t);
	if (subject.kind == TypeKind.Union) {
		const refInner = unwrapRefNullUnion(subject);
		if (refInner != null) subject = skipAbstract(refInner);
	}
	if (subject.kind == TypeKind.Function) return !isPlainFunctionPointer(subject) && !isOwnedClosure(subject);
	if (isUnknownType(subject)) return true;
	if (subject.kind == TypeKind.Ptr) return false;
	if (subject.kind == TypeKind.Ref) {
		if (subject.typeReturn == null) return true;
		subject = subject.typeReturn;
	}
	if (subject == null) return false;
	const key = typeIdentity(subject, cyclicCache);
	if (key != "") {
		if (nameSetContains(cyclicCache, key)) return true;
		if (nameSetContains(acyclicCache, key)) return false;
	}
	const marker = createSharingNameSet(cyclicCache);
	const outerPart = _inPart;
	_inPart = 0;
	let result = false;
	try {
		result = cfaAux(subject, key, false, false, marker) || implementerCanFormAcycle(subject, cyclicCache);
	} finally {
		_inPart = outerPart;
	}
	if (key != "") {
		if (result) { nameSetAdd(cyclicCache, key); } else { nameSetAdd(acyclicCache, key); }
	}
	return result;
}

// A cell typed by an interface or an extended class is a cell of one of the types held beyond it or
// one of its subclasses, so it can form a cycle whenever one of them can, even when no path returns
// to the type itself.
function implementerCanFormAcycle(t: Type, cyclicCache: NameSet): boolean {
	return implementerWalk([t], [false], createNameSet(), cyclicCache);
}

// A slot reached through a subclass part is walked inside that part, whose answer covers it.
function implementerWalk(slots: Type[], nested: boolean[], seen: NameSet, cyclicCache: NameSet): boolean {
	while (slots.length > 0) {
		const slot = slots.pop()!;
		const inPart = nested.pop()!;
		if (inPart) _inPart += 1;
		try {
			const inst = slot.kind == TypeKind.GenericInstance ? instanceBody(slot) : slot;
			const body = inst != null && inst.kind == TypeKind.Ref ? inst.typeReturn : inst;
			if (body == null || body.kind != TypeKind.Struct) continue;
			if (heldPart(WALK_IMPL, "", body, (held: Type): boolean => implementerVisit(held, seen, slots, nested, true, cyclicCache))) return true;
			if (subclassPart(WALK_IMPL, "", slot.kind == TypeKind.GenericInstance ? slot : body, (sub: Type): boolean => implementerVisit(sub, seen, slots, nested, true, cyclicCache))) return true;
		} finally {
			if (inPart) _inPart -= 1;
		}
	}
	return false;
}

function implementerVisit(held: Type, seen: NameSet, slots: Type[], nested: boolean[], inPart: boolean, cyclicCache: NameSet): boolean {
	const key = heldKey(held, cyclicCache);
	if (key == "") return true;
	if (nameSetContains(seen, key)) return false;
	nameSetAdd(seen, key);
	if (nameSetContains(cyclicCache, key) || cfaAux(held, key, false, false, createSharingNameSet(cyclicCache))) return true;
	slots.push(held);
	nested.push(inPart);
	return false;
}

// NIM-REF AN-47: answer yes for a shape the walk cannot follow, because a no skips the keep and leaks.
export function holderInGraphOf(holder: Type, from: Type, cyclicCache: NameSet): boolean {
	const cell = cellTypeOf(holder);
	if (cell == null) return true;
	const marker = createSharingNameSet(cyclicCache);
	const target = typeIdentity(cell, marker);
	if (target == "") return true;
	const start = cellTypeOf(from);
	return start == null || reachesHolder(start, target, marker);
}

function cellTypeOf(t: Type): Type | null {
	let s: Type | null = skipAbstract(t);
	if (s.kind == TypeKind.Union) {
		const held = unwrapRefNullUnion(s);
		if (held != null) s = skipAbstract(held);
	}
	if (s.kind == TypeKind.Ref) s = s.typeReturn;
	return s;
}

function reachesHolder(t: Type | null, target: string, marker: NameSet): boolean {
	if (t == null) return false;
	return match (t.kind) {
		TypeKind.Ref => t.typeReturn == null || (!isUnownedRef(t) && reachesHolder(t.typeReturn, target, marker)),
		TypeKind.Function => !isPlainFunctionPointer(t),
		TypeKind.Unknown => true,
		TypeKind.Struct | TypeKind.Union | TypeKind.Tuple | TypeKind.GenericInstance | TypeKind.Array | TypeKind.SizedArray | TypeKind.Span => {
			const key = typeIdentity(t, marker);
			if (key == target) return true;
			if (key != "") {
				if (nameSetContains(marker, "reach:" + key)) return false;
				nameSetAdd(marker, "reach:" + key);
			}
			return reachesHolderInside(t, target, marker);
		},
		TypeKind.Varargs => t.typeChildren.length > 0 && reachesHolder(t.typeChildren[0], target, marker),
		TypeKind.Distinct | TypeKind.Alias | TypeKind.Var | TypeKind.Sink | TypeKind.Lent | TypeKind.Result => reachesHolder(t.typeReturn, target, marker),
		_ => !ownsNoCell(t),
	};
}

function ownsNoCell(t: Type): boolean {
	return match (t.kind) {
		TypeKind.Number | TypeKind.String | TypeKind.Boolean | TypeKind.Void | TypeKind.Char | TypeKind.Null | TypeKind.Never
			| TypeKind.Int8 | TypeKind.Int16 | TypeKind.Int32 | TypeKind.Int64
			| TypeKind.Uint8 | TypeKind.Uint16 | TypeKind.Uint32 | TypeKind.Uint64
			| TypeKind.Float32 | TypeKind.Float64 | TypeKind.BigInt | TypeKind.CString
			| TypeKind.Enum | TypeKind.StringLiteral | TypeKind.EnumLiteral | TypeKind.BooleanLiteral | TypeKind.NumberLiteral
			| TypeKind.Set | TypeKind.None | TypeKind.NonPrimitive
			| TypeKind.Ptr | TypeKind.Borrow | TypeKind.Cursor | TypeKind.Module | TypeKind.GenericParam | TypeKind.Inferred => true,
		_ => false,
	};
}

function reachesHolderInside(t: Type, target: string, marker: NameSet): boolean {
	if (t.kind == TypeKind.Struct) {
		if (extendedWithoutNotes(t, t)) return true;
		if (t.typeExtra != null && !t.typeFlags.has(TypeFlag.HasInheritedFields) && reachesHolder(t.typeExtra, target, marker)) return true;
		for (const child of t.typeChildren) {
			if (reachesHolder(child, target, marker)) return true;
		}
		if (heldPart(WALK_REACH, target, t, (held: Type): boolean => heldKey(held, marker) == "" || reachesHolder(held, target, marker))) return true;
		return subclassPart(WALK_REACH, target, t, (sub: Type): boolean => heldKey(sub, marker) == "" || reachesHolder(sub, target, marker));
	}
	if (t.kind == TypeKind.GenericInstance) {
		if (isAwaitable(t)) return true;
		if (t.typeReturn == null) {
			const params = genericParamsOf(t);
			if (params != "") instantiateGenericBody(t, params);
		}
		const body = t.typeReturn;
		if (body == null) return true;
		if (body.kind == TypeKind.Struct) {
			if (extendedWithoutNotes(body, t)) return true;
			if (heldPart(WALK_REACH, target, body, (held: Type): boolean => heldKey(held, marker) == "" || reachesHolder(held, target, marker))) return true;
			if (subclassPart(WALK_REACH, target, t, (sub: Type): boolean => heldKey(sub, marker) == "" || reachesHolder(sub, target, marker))) return true;
			return reachesHolderInside(body, target, marker);
		}
		return reachesHolder(body, target, marker);
	}
	if (t.kind == TypeKind.Union || t.kind == TypeKind.Tuple) {
		for (const child of t.typeChildren) {
			if (reachesHolder(child, target, marker)) return true;
		}
		return false;
	}
	return reachesHolder(t.typeReturn, target, marker);
}

export function isAcyclicRefElement(elem: Type | null, cyclicCache: NameSet, acyclicCache: NameSet): boolean {
	const bare = countedEvictElement(elem);
	return bare != null && bare.kind == TypeKind.Ref && !isAtomicRef(bare) && !canFormAcycle(bare, cyclicCache, acyclicCache);
}

// Whether the lifted trace of a cell of type `t` reaches any cell: the reference lifts a
// trace for every type and it is non-trivial when the type can form a cycle itself, or when
// a field held by value (through structs, tuples, unions and arrays) is a closure or a ref
// whose pointee can form a cycle (NIM-REF AN-19).
// A ref to an acyclic pointee ends the walk, as its trace does.
export function traceReachesCycle(t: Type | null, cyclicCache: NameSet, acyclicCache: NameSet): boolean {
	if (canFormAcycle(t, cyclicCache, acyclicCache)) return true;
	if (t == null) return false;
	const subject = t.kind == TypeKind.Ref ? t.typeReturn : t;
	return traceEdgeAux(subject, true, cyclicCache, acyclicCache, createSharingNameSet(cyclicCache));
}

export function cellTraceHasEdge(t: Type | null, cyclicCache: NameSet, acyclicCache: NameSet): boolean {
	if (t == null) return false;
	const subject = t.kind == TypeKind.Ref ? t.typeReturn : t;
	return traceEdgeAux(subject, true, cyclicCache, acyclicCache, createSharingNameSet(cyclicCache));
}

function traceEdgeAux(t: Type | null, top: boolean, cyclicCache: NameSet, acyclicCache: NameSet, marker: NameSet): boolean {
	if (t == null) return false;
	if (!top && (t.kind == TypeKind.Ref || unwrapRefNullUnion(t) != null)) {
		const ref = t.kind == TypeKind.Ref ? t : unwrapRefNullUnion(t)!;
		if (ref.kind != TypeKind.Ref) return traceEdgeAux(ref, false, cyclicCache, acyclicCache, marker);
		if (isAtomicRef(ref)) return false;
		return canFormAcycle(ref, cyclicCache, acyclicCache);
	}
	return match (t.kind) {
		TypeKind.Function => !isPlainFunctionPointer(t),
		TypeKind.Unknown => true,
		TypeKind.Struct | TypeKind.Union | TypeKind.Tuple => firstVisit(typeIdentity(t, marker), marker) && traceEdgeFields(t, cyclicCache, acyclicCache, marker),
		TypeKind.GenericInstance => {
			if (isAwaitable(t)) return true;
			if (t.typeReturn == null) {
				const params = genericParamsOf(t);
				if (params != "") instantiateGenericBody(t, params);
			}
			if (!firstVisit(typeIdentity(t, marker), marker)) return false;
			const body = t.typeReturn;
			if (body == null) return false;
			if (body.kind == TypeKind.Struct || body.kind == TypeKind.Union || body.kind == TypeKind.Tuple) return traceEdgeFields(body, cyclicCache, acyclicCache, marker);
			return traceEdgeAux(body, top, cyclicCache, acyclicCache, marker);
		},
		TypeKind.Array | TypeKind.SizedArray => traceEdgeAux(t.typeReturn, false, cyclicCache, acyclicCache, marker),
		TypeKind.Distinct | TypeKind.Alias => traceEdgeAux(t.typeReturn, top, cyclicCache, acyclicCache, marker),
		_ => holdsNoCell(t),
	};
}

function firstVisit(key: string, marker: NameSet): boolean {
	if (key == "") return true;
	if (nameSetContains(marker, key)) return false;
	nameSetAdd(marker, key);
	return true;
}

function traceEdgeFields(t: Type, cyclicCache: NameSet, acyclicCache: NameSet, marker: NameSet): boolean {
	const base = t.kind == TypeKind.Struct && t.typeExtra != null && t.typeExtra.kind == TypeKind.Ref ? t.typeExtra.typeReturn : t.typeExtra;
	if (t.kind == TypeKind.Struct && traceEdgeAux(base, true, cyclicCache, acyclicCache, marker)) return true;
	for (const child of t.typeChildren) {
		if (traceEdgeAux(child, false, cyclicCache, acyclicCache, marker)) return true;
	}
	return false;
}

// Whether the walk that takes a cell's graph out of its thread's cycle roots reaches a cell
// that can form a cycle. Unlike the trace it goes on through a ref to an acyclic pointee:
// such a cell is never a root, but a cyclic cell behind it can be one.
export function custodyReaches(t: Type | null, cyclicCache: NameSet, acyclicCache: NameSet): boolean {
	if (canFormAcycle(t, cyclicCache, acyclicCache)) return true;
	if (t == null) return false;
	const subject = t.kind == TypeKind.Ref ? t.typeReturn : t;
	return custodyEdgeAux(subject, true, cyclicCache, acyclicCache, createSharingNameSet(cyclicCache));
}

function countedRefOf(t: Type): Type | null {
	const held = t.kind == TypeKind.Ref ? t : unwrapRefNullUnion(t);
	const ref = held != null ? skipAbstract(held) : null;
	if (ref == null || ref.kind != TypeKind.Ref || isAtomicRef(ref)) return null;
	return ref;
}

function isRefLike(t: Type): boolean {
	return t.kind == TypeKind.Ref || unwrapRefNullUnion(t) != null;
}

function custodyEdgeAux(t: Type | null, top: boolean, cyclicCache: NameSet, acyclicCache: NameSet, marker: NameSet): boolean {
	if (t == null) return false;
	if (!top && isRefLike(t)) {
		const ref = countedRefOf(t);
		if (ref == null || isActorRef(ref)) return false;
		if (canFormAcycle(ref, cyclicCache, acyclicCache)) return true;
		return custodyEdgeAux(ref.typeReturn, true, cyclicCache, acyclicCache, marker);
	}
	return match (t.kind) {
		TypeKind.Function => !isPlainFunctionPointer(t),
		TypeKind.Unknown => true,
		TypeKind.Struct | TypeKind.Union | TypeKind.Tuple => firstVisit(typeIdentity(t, marker), marker) && custodyEdgeFields(t, t, cyclicCache, acyclicCache, marker),
		TypeKind.GenericInstance => {
			if (isAwaitable(t)) return true;
			const body = instanceBody(t);
			if (body == null || !firstVisit(typeIdentity(t, marker), marker)) return false;
			if (body.kind == TypeKind.Struct || body.kind == TypeKind.Union || body.kind == TypeKind.Tuple) return custodyEdgeFields(body, t, cyclicCache, acyclicCache, marker);
			return custodyEdgeAux(body, top, cyclicCache, acyclicCache, marker);
		},
		TypeKind.Array | TypeKind.SizedArray => custodyEdgeAux(t.typeReturn, false, cyclicCache, acyclicCache, marker),
		TypeKind.Distinct | TypeKind.Alias => custodyEdgeAux(t.typeReturn, top, cyclicCache, acyclicCache, marker),
		_ => holdsNoCell(t),
	};
}

function custodyEdgeFields(t: Type, noted: Type, cyclicCache: NameSet, acyclicCache: NameSet, marker: NameSet): boolean {
	const base = t.kind == TypeKind.Struct && t.typeExtra != null && t.typeExtra.kind == TypeKind.Ref ? t.typeExtra.typeReturn : t.typeExtra;
	if (t.kind == TypeKind.Struct && custodyEdgeAux(base, true, cyclicCache, acyclicCache, marker)) return true;
	for (const child of t.typeChildren) {
		if (custodyEdgeAux(child, false, cyclicCache, acyclicCache, marker)) return true;
	}
	if (heldPart(WALK_CUSTODY, "", t, (held: Type): boolean => heldKey(held, marker) == "" || custodyEdgeAux(held, true, cyclicCache, acyclicCache, marker))) return true;
	return subclassPart(WALK_CUSTODY, "", noted, (sub: Type): boolean => heldKey(sub, marker) == "" || custodyEdgeAux(sub, true, cyclicCache, acyclicCache, marker));
}

function instanceBody(t: Type): Type | null {
	if (isAwaitable(t)) return null;
	if (t.typeReturn == null) {
		const params = genericParamsOf(t);
		if (params != "") instantiateGenericBody(t, params);
	}
	return t.typeReturn;
}

function isActorRef(ref: Type): boolean {
	return ref.sym != null && ref.sym.symbolKind == SymbolKind.Actor;
}

// Whether the lifted custody walk of a value of type `t` differs from its trace: some edge of
// it is walked by custody and skipped by the trace. Mirrors the gates of the lifted bodies —
// a ref field or element pushed when its pointee is cyclic or reaches a cycle, a value field
// walked when it reaches one, an array element looped when it can form a cycle — so a type
// without a difference keeps its trace as its custody walk.
export function custodyAddsEdge(t: Type | null, cyclicCache: NameSet, acyclicCache: NameSet): boolean {
	return addsAux(t, true, cyclicCache, acyclicCache, createSharingNameSet(cyclicCache));
}

function addsAux(t: Type | null, top: boolean, cyclicCache: NameSet, acyclicCache: NameSet, marker: NameSet): boolean {
	if (t == null) return false;
	if (!top && isRefLike(t)) {
		const ref = countedRefOf(t);
		if (ref == null || isActorRef(ref) || canFormAcycle(ref, cyclicCache, acyclicCache)) return false;
		return custodyReaches(ref.typeReturn, cyclicCache, acyclicCache);
	}
	return match (t.kind) {
		TypeKind.Struct | TypeKind.Union | TypeKind.Tuple => {
			if (!top && !custodyReaches(t, cyclicCache, acyclicCache)) return false;
			if (!top && !traceReachesCycle(t, cyclicCache, acyclicCache)) return true;
			return firstVisit(typeIdentity(t, marker), marker) && addsFields(t, cyclicCache, acyclicCache, marker);
		},
		TypeKind.GenericInstance => {
			const body = instanceBody(t);
			if (body == null) return false;
			if (!top && !custodyReaches(t, cyclicCache, acyclicCache)) return false;
			if (!top && !traceReachesCycle(t, cyclicCache, acyclicCache)) return true;
			if (!firstVisit(typeIdentity(t, marker), marker)) return false;
			if (body.kind == TypeKind.Struct || body.kind == TypeKind.Union || body.kind == TypeKind.Tuple) return addsFields(body, cyclicCache, acyclicCache, marker);
			return addsAux(body, top, cyclicCache, acyclicCache, marker);
		},
		TypeKind.Array => {
			const elem = t.typeReturn;
			if (!custodyReaches(elem, cyclicCache, acyclicCache)) return false;
			if (!canFormAcycle(elem, cyclicCache, acyclicCache)) return true;
			return addsAux(elem, false, cyclicCache, acyclicCache, marker);
		},
		TypeKind.SizedArray => {
			const elem = t.typeReturn;
			if (!custodyReaches(elem, cyclicCache, acyclicCache)) return false;
			if (!traceReachesCycle(elem, cyclicCache, acyclicCache)) return true;
			return addsAux(elem, false, cyclicCache, acyclicCache, marker);
		},
		TypeKind.Distinct | TypeKind.Alias => addsAux(t.typeReturn, top, cyclicCache, acyclicCache, marker),
		TypeKind.Function | TypeKind.Unknown => false,
		_ => holdsNoCell(t),
	};
}

function addsFields(t: Type, cyclicCache: NameSet, acyclicCache: NameSet, marker: NameSet): boolean {
	const base = t.kind == TypeKind.Struct && t.typeExtra != null && t.typeExtra.kind == TypeKind.Ref ? t.typeExtra.typeReturn : t.typeExtra;
	if (t.kind == TypeKind.Struct && addsAux(base, true, cyclicCache, acyclicCache, marker)) return true;
	for (const child of t.typeChildren) {
		if (addsAux(child, false, cyclicCache, acyclicCache, marker)) return true;
	}
	return heldPart(WALK_ADDS, "", t, (held: Type): boolean => heldKey(held, marker) == "" || addsAux(held, false, cyclicCache, acyclicCache, marker));
}

function refusal(t: Type): string {
	try {
		canFormAcycle(t, createNameSet(), createNameSet());
	} catch (e) {
		return e.message;
	}
	return "";
}

test "a kind that holds no cell is acyclic by name" {
	for (const kind of [TypeKind.Number, TypeKind.Uint8, TypeKind.Enum, TypeKind.Cursor, TypeKind.Ptr, TypeKind.Module, TypeKind.GenericParam, TypeKind.Inferred]) {
		assert refusal(createPrimitive(kind)) == "", kind.toString();
		assert !canFormAcycle(createPrimitive(kind), createNameSet(), createNameSet());
	}
	assert !canFormAcycle(createArray(numberType()), createNameSet(), createNameSet());
}

test "an unresolved kind reaching cycle classification is an internal error naming it" {
	assert refusal(createTypeRef("T")).contains("internal: cycle classification reached TypeReference");
	assert refusal(createPrimitive(TypeKind.Conditional)).contains("Conditional");
	assert refusal(createPrimitive(TypeKind.Error)).contains("Error");
	assert refusal(createArray(createPrimitive(TypeKind.Pending))).contains("Pending");
}
