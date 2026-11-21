import { membersOf } from "./unitsInCheck";
import { Node, NodeKind, NodeFlag, Symbol, SymbolKind, Type, TypeKind, ClassDeclData, PropertyDeclData, MethodDeclData, ConstructorDeclData, DecoratedDeclData, ExportDeclData, InterfaceDeclData, CallExprData, MemberExprData, HiddenStdConvData, IdentifierData, FunctionDeclData, TypeObjectData } from "../ast/node";
import { classDeclNodeOf, parentClassSymOf, Scope, SymbolFlag, hasFlag } from "./symbol";
import { CheckerContext, addError, extReceiverSym, isLifecycleHookName, getExtReceiverType, isNativePattern, extensionOfSym } from "./context";
import { skipModifier, distinctBody, isStructType, isMaybeType, hasNullMember, typeDisplayName, literalSetLacksZero } from "./types";
import { markInitialized } from "./initTracker";

export function unwrapDecl(node: Node | null): Node | null {
	let n = node;
	while (n != null) {
		if (n.kind == NodeKind.ExportDecl) n = (n.data as ExportDeclData).exportedDecl;
		else if (n.kind == NodeKind.DecoratedDecl) n = (n.data as DecoratedDeclData).decoratedNode;
		else return n;
	}
	return null;
}

function isClassLike(sym: Symbol): boolean {
	return sym.symbolKind == SymbolKind.Class || sym.symbolKind == SymbolKind.Actor;
}

function originOf(sym: Symbol): Symbol {
	let s = sym;
	let depth = 0;
	while (s.instantiatedFrom != null && depth < 16) {
		s = s.instantiatedFrom;
		depth += 1;
	}
	return s;
}

enum DeclaredVisibility { NotDeclared, Public, Private, Protected }

function memberVisibility(written: string): DeclaredVisibility {
	if (written == "private") return DeclaredVisibility.Private;
	if (written == "protected") return DeclaredVisibility.Protected;
	return DeclaredVisibility.Public;
}

function ownVisibility(sym: Symbol, field: string): DeclaredVisibility {
	if (isClassLike(sym)) {
		const decl = classDeclNodeOf(sym);
		if (decl == null || decl.kind != NodeKind.ClassDecl) return DeclaredVisibility.NotDeclared;
		for (const member of membersOf(decl)) {
			const m = unwrapDecl(member);
			if (m == null || m.kind != NodeKind.PropertyDecl) continue;
			const pd = m.data as PropertyDeclData;
			if (pd.propIsStatic || pd.propName != field) continue;
			return memberVisibility(pd.propVisibility);
		}
		return DeclaredVisibility.NotDeclared;
	}
	const decl = unwrapDecl(sym.declNode);
	if (decl != null && decl.kind == NodeKind.TypeAliasDecl) {
		const body = aliasObjectBody(decl);
		return body != null && (body.data as TypeObjectData).typExprFieldNames.indexOf(field) >= 0 ? DeclaredVisibility.Public : DeclaredVisibility.NotDeclared;
	}
	if (decl == null || (decl.kind != NodeKind.StructDecl && decl.kind != NodeKind.InterfaceDecl)) return DeclaredVisibility.NotDeclared;
	const d = decl.data as InterfaceDeclData;
	for (let i = 0; i < d.interfaceFields.length; i += 1) {
		if (d.interfaceFields[i] != field) continue;
		const vis = d.interfaceFieldVisibility;
		return vis != null && i < vis.length && hasFieldModifier(vis[i], "private") ? DeclaredVisibility.Private : DeclaredVisibility.Public;
	}
	return DeclaredVisibility.NotDeclared;
}

export function aliasObjectBody(decl: Node): Node | null {
	return decl.typeExpr != null && decl.typeExpr.kind == NodeKind.TypeObject ? decl.typeExpr : null;
}

// A struct or interface field's modifiers, as written before its name.
export function hasFieldModifier(modifiers: string, word: string): boolean {
	return modifiers.split(" ").indexOf(word) >= 0;
}

export function declaresReadonlyField(sym: Symbol, field: string): boolean {
	const decl = unwrapDecl(sym.declNode);
	if (decl == null || (decl.kind != NodeKind.StructDecl && decl.kind != NodeKind.InterfaceDecl)) return false;
	const d = decl.data as InterfaceDeclData;
	for (let i = 0; i < d.interfaceFields.length; i += 1) {
		if (d.interfaceFields[i] != field) continue;
		const vis = d.interfaceFieldVisibility;
		return vis != null && i < vis.length && hasFieldModifier(vis[i], "readonly");
	}
	return false;
}

function parentOf(sym: Symbol): Symbol | null {
	if (isClassLike(sym)) return parentClassSymOf(sym);
	const t = sym.symbolType;
	if (t == null || t.kind != TypeKind.Struct || t.typeExtra == null) return null;
	let p = t.typeExtra;
	if (p.kind == TypeKind.Ref && p.typeReturn != null) p = p.typeReturn;
	return p.sym;
}

export function privateFieldOwner(typeSym: Symbol | null, field: string): Symbol | null {
	let sym: Symbol | null = typeSym != null ? originOf(typeSym) : null;
	let depth = 0;
	while (sym != null && depth < 64) {
		const vis = ownVisibility(sym, field);
		if (vis == DeclaredVisibility.Private || vis == DeclaredVisibility.Protected) return sym;
		if (vis == DeclaredVisibility.Public) return null;
		const parent = parentOf(sym);
		sym = parent != null ? originOf(parent) : null;
		depth += 1;
	}
	return null;
}

function declaredParents(sym: Symbol): Symbol[] {
	const parents: Symbol[] = [];
	if (isClassLike(sym)) {
		const p = parentClassSymOf(sym);
		if (p != null) parents.push(p);
		return parents;
	}
	if (sym.symbolKind == SymbolKind.TypeAlias) {
		const t = sym.symbolType;
		const own = t != null && (t.kind == TypeKind.Alias || t.sym == sym) && t.typeReturn != null;
		const target = declaringSymOf(own ? t.typeReturn : t);
		if (target != null && target != sym) parents.push(target);
		return parents;
	}
	const decl = unwrapDecl(sym.declNode);
	if (decl == null || decl.baseExprs == null) return parents;
	for (const base of decl.baseExprs) {
		const p = declaringSymOf(base.nodeType);
		if (p != null) parents.push(p);
	}
	return parents;
}

// The type whose own declaration holds the field, searched up every `extends` parent.
export function fieldDeclarer(typeSym: Symbol | null, field: string, depth: int32 = 0): Symbol | null {
	if (typeSym == null || depth > 64) return null;
	const sym = originOf(typeSym);
	if (ownVisibility(sym, field) != DeclaredVisibility.NotDeclared) return sym;
	for (const parent of declaredParents(sym)) {
		const found = fieldDeclarer(parent, field, depth + 1);
		if (found != null) return found;
	}
	return null;
}

function derivesFrom(cls: Symbol, owner: Symbol): boolean {
	let c: Symbol | null = cls;
	let depth = 0;
	while (c != null && depth < 64) {
		if (originOf(c) == owner) return true;
		c = parentClassSymOf(c);
		depth += 1;
	}
	return false;
}

const everyFieldGrant = "*every-field*";

function enclosingGrant(ctx: CheckerContext, owner: Symbol, protectedMember: boolean): Symbol | null {
	let scope: Scope | null = ctx.table.current;
	while (scope != null) {
		const granted = scope.privateAccess;
		if (granted != null) {
			const cls = originOf(granted);
			if (cls == owner || (protectedMember && derivesFrom(cls, owner))) return cls;
		}
		scope = scope.parent;
	}
	return null;
}

function reportClassMember(ctx: CheckerContext, owner: Symbol, name: string, what: string, protectedMember: boolean, receiver: Symbol | null, line: int32, column: int32): boolean {
	const through = enclosingGrant(ctx, owner, protectedMember);
	if (through == null && befriends(ctx, everyFieldGrant)) return false;
	if (through == null) {
		const where = protectedMember ? "inside that class and its subclasses" : "inside that class";
		addError(ctx, `'${name}' is a ${protectedMember ? "protected" : "private"} ${what} of class '${owner.name}' and is only accessible ${where}`, line, column);
		return true;
	}
	if (!protectedMember || receiver == null || derivesFrom(originOf(receiver), through)) return false;
	addError(ctx, `'${name}' is a protected ${what} of class '${owner.name}' and is only accessible through an instance of class '${through.name}'; this is an instance of class '${originOf(receiver).name}'`, line, column);
	return true;
}

function befriends(ctx: CheckerContext, modulePath: string): boolean {
	let scope: Scope | null = ctx.table.current;
	while (scope != null) {
		if (scope.friendModules.indexOf(modulePath) >= 0) return true;
		scope = scope.parent;
	}
	return false;
}

export function befriend(ctx: CheckerContext, modules: string[]): Scope {
	const scope: Scope = ctx.table.current;
	for (const m of modules) scope.friendModules.push(m);
	return scope;
}

export function unfriend(scope: Scope, modules: string[]): void {
	for (let i = 0; i < modules.length; i += 1) scope.friendModules.pop();
}

const noFriends: string[] = [];

export function expansionFriendsOf(ctx: CheckerContext, node: Node): string[] {
	if (ctx.expansionFriends.size == 0) return noFriends;
	const friends = ctx.expansionFriends.get(node);
	return friends != null ? friends : noFriends;
}

export function markExpansion(ctx: CheckerContext, node: Node | null, friends: string[]): void {
	if (node != null && friends.length > 0) ctx.expansionFriends.set(node, friends);
}

// A routine the compiler synthesizes per value type (`valueDump<T>`) reads every field of T through
// the macro it expands: the access is built from the field list, so it carries no visibility.
function readsEveryField(ctx: CheckerContext): boolean {
	const fn = ctx.currentFunction;
	if (fn == null) return false;
	return hasFlag(originOf(fn), SymbolFlag.CompilerProc);
}

export function expansionOf(ctx: CheckerContext, origin: Node, macroModule: string): string[] {
	const inherited = expansionFriendsOf(ctx, origin);
	const friends: string[] = [];
	for (const m of inherited) friends.push(m);
	if (macroModule != "") friends.push(macroModule);
	if (readsEveryField(ctx)) friends.push(everyFieldGrant);
	return friends;
}

function isProtectedMember(owner: Symbol, name: string): boolean {
	return isClassLike(owner) && ownVisibility(owner, name) == DeclaredVisibility.Protected;
}

function structFieldVisible(ctx: CheckerContext, owner: Symbol): boolean {
	return owner.modulePath == ctx.modulePath || befriends(ctx, owner.modulePath) || befriends(ctx, everyFieldGrant);
}

export function methodOwnerClass(ctx: CheckerContext, method: Symbol): Symbol | null {
	const decl = unwrapDecl(method.declNode);
	if (decl == null || decl.kind != NodeKind.MethodDecl || ctx.extensionRegistry == null) return null;
	const ext = extensionOfSym(ctx.extensionRegistry!, method);
	if (ext == null) return null;
	const owner = ext.isStatic ? method.staticOwner : extReceiverSym(ext);
	return owner != null && isClassLike(owner) ? owner : null;
}

export function refusePrivateField(ctx: CheckerContext, typeSym: Symbol | null, field: string, line: int32, column: int32): boolean {
	return refuseMemberAccess(ctx, typeSym, field, typeSym, line, column);
}

export function refuseMemberAccess(ctx: CheckerContext, typeSym: Symbol | null, field: string, receiver: Symbol | null, line: int32, column: int32): boolean {
	const owner = privateFieldOwner(typeSym, field);
	if (owner == null) return false;
	if (isClassLike(owner)) return reportClassMember(ctx, owner, field, "field", isProtectedMember(owner, field), receiver, line, column);
	if (structFieldVisible(ctx, owner)) return false;
	addError(ctx, `'${field}' is a private field of '${owner.name}' and is only accessible in the module that declares it`, line, column);
	return true;
}

export function refuseActorAsObject(ctx: CheckerContext, typeSym: Symbol | null, verb: string, line: int32, column: int32): boolean {
	if (typeSym == null || originOf(typeSym).symbolKind != SymbolKind.Actor) return false;
	addError(ctx, `cannot ${verb} an actor: a reference to '${typeSym.name}' is its pid — read its state as 'this.field' inside its own methods, a @nonisolated field as 'ref.field', or call a method`, line, column);
	return true;
}

export function hiddenPrivateField(ctx: CheckerContext, typeSym: Symbol | null, fields: string[]): string {
	for (const f of fields) {
		const owner = privateFieldOwner(typeSym, f);
		if (owner == null) continue;
		const visible = isClassLike(owner)
			? enclosingGrant(ctx, owner, isProtectedMember(owner, f)) != null || befriends(ctx, everyFieldGrant)
			: structFieldVisible(ctx, owner);
		if (!visible) return f;
	}
	return "";
}

export function declaringSymOf(t: Type | null): Symbol | null {
	let cur = t;
	let depth = 0;
	while (cur != null && depth < 16) {
		if (cur.kind == TypeKind.GenericInstance && cur.typeExtra != null) {
			cur = cur.typeExtra;
		} else if ((cur.kind == TypeKind.Ref || cur.kind == TypeKind.Ptr || cur.kind == TypeKind.Alias) && cur.typeReturn != null && cur.sym == null) {
			cur = cur.typeReturn;
		} else {
			return cur.sym;
		}
		depth += 1;
	}
	return null;
}

export function firstPrivateField(typeSym: Symbol | null, fields: string[]): string {
	for (const f of fields) {
		if (privateFieldOwner(typeSym, f) != null) return f;
	}
	return "";
}

function methodClass(ctx: CheckerContext, method: Symbol): Symbol | null {
	const t = method.symbolType;
	const decl = unwrapDecl(method.declNode);
	if (decl != null && decl.kind == NodeKind.MethodDecl) {
		const md = decl.data as MethodDeclData;
		if (!md.methodIsStatic && t != null && t.kind == TypeKind.Function && t.typeChildren != null && t.typeChildren.length > 0) {
			const receiver = declaringSymOf(t.typeChildren[0]);
			if (receiver != null && isClassLike(receiver)) return originOf(receiver);
		}
	}
	const owner = methodOwnerClass(ctx, method);
	return owner != null ? originOf(owner) : null;
}

export function refuseHiddenMethodCall(ctx: CheckerContext, call: Node): void {
	if (call.kind != NodeKind.CallExpr) return;
	const callee = (call.data as CallExprData).callee;
	if (callee == null || callee.resolvedSym == null) return;
	const method = originOf(callee.resolvedSym);
	const decl = unwrapDecl(method.declNode);
	if (decl == null || decl.kind != NodeKind.MethodDecl) return;
	const md = decl.data as MethodDeclData;
	const vis = memberVisibility(md.methodVisibility);
	if (vis != DeclaredVisibility.Private && vis != DeclaredVisibility.Protected) return;
	const owner = methodClass(ctx, method);
	if (owner == null) return;
	const receiver = md.methodIsStatic ? null : receiverClassOf(callee);
	reportClassMember(ctx, owner, md.methodName, "method", vis == DeclaredVisibility.Protected, receiver, call.location.line, call.location.column);
}

function constructorVisibility(cls: Symbol): DeclaredVisibility {
	const decl = classDeclNodeOf(cls);
	if (decl == null || decl.kind != NodeKind.ClassDecl) return DeclaredVisibility.NotDeclared;
	for (const member of membersOf(decl)) {
		const m = unwrapDecl(member);
		if (m != null && m.kind == NodeKind.ConstructorDecl) return memberVisibility((m.data as ConstructorDeclData).ctorVisibility);
	}
	return DeclaredVisibility.NotDeclared;
}

export function refuseHiddenConstructor(ctx: CheckerContext, declaring: Symbol, line: int32, column: int32): void {
	const owner = originOf(declaring);
	const vis = constructorVisibility(owner);
	if (vis != DeclaredVisibility.Private && vis != DeclaredVisibility.Protected) return;
	const protectedCtor = vis == DeclaredVisibility.Protected;
	if (enclosingGrant(ctx, owner, protectedCtor) != null) return;
	addError(ctx, `Constructor of class '${owner.name}' is ${protectedCtor ? "protected" : "private"} and only accessible within the class declaration`, line, column);
}

export function refuseExtendingPrivateConstructor(ctx: CheckerContext, parent: Symbol, line: int32, column: int32): void {
	const owner = originOf(parent);
	if (constructorVisibility(owner) != DeclaredVisibility.Private || enclosingGrant(ctx, owner, false) != null) return;
	addError(ctx, `Cannot extend a class '${owner.name}'. Class constructor is marked as private`, line, column);
}

function hookNamed(sym: Symbol): string {
	const decl = unwrapDecl(originOf(sym).declNode);
	if (decl == null) return "";
	if (decl.kind == NodeKind.MethodDecl) {
		const md = decl.data as MethodDeclData;
		return !md.methodIsStatic && isLifecycleHookName(md.methodName) ? md.methodName : "";
	}
	if (decl.kind == NodeKind.FunctionDecl) {
		const fd = decl.data as FunctionDeclData;
		return isLifecycleHookName(fd.fnName) && getExtReceiverType(fd.fnFlags) != "" ? fd.fnName : "";
	}
	return "";
}

const HOOK_RUNS_ONCE = "is a lifecycle hook and runs exactly once, when the compiler releases the value";

export function refuseHookCall(ctx: CheckerContext, call: Node): void {
	if (call.kind != NodeKind.CallExpr) return;
	const d = call.data as CallExprData;
	const set = d.callee == null ? null : call.resolvedSym != null ? call.resolvedSym : d.callee.resolvedSym;
	if (set == null) return;
	const idx = d.resolvedOverloadIdx;
	const hook = hookNamed(idx > 0 && idx - 1 < set.overloads.length ? set.overloads[idx - 1] : set);
	if (hook == "") return;
	const callee = (call.data as CallExprData).callee;
	const viaSuper = callee.kind == NodeKind.MemberExpr && isSuperReceiver((callee.data as MemberExprData).object);
	const why = viaSuper ? "the base class hook runs on its own after this one"
		: "a call by hand would run it again — to end a value early, pass it with 'move' to a function that takes it";
	addError(ctx, `'${hook}' ${HOOK_RUNS_ONCE}: ${why}`, call.location.line, call.location.column);
}

// The class at or above `objType` that declares `name` as an abstract method, or "".
export function abstractMethodOwnerName(objType: Type, name: string): string {
	let cls = declaringSymOf(objType);
	while (cls != null && isClassLike(cls)) {
		const decl = classDeclNodeOf(cls);
		if (decl == null || decl.kind != NodeKind.ClassDecl) return "";
		for (const member of membersOf(decl)) {
			const m = unwrapDecl(member);
			if (m != null && m.kind == NodeKind.MethodDecl && (m.data as MethodDeclData).methodName == name) return m.flags.has(NodeFlag.Abstract) ? (decl.data as ClassDeclData).className : "";
		}
		cls = parentClassSymOf(cls);
	}
	return "";
}

export function refuseHookValue(ctx: CheckerContext, node: Node): void {
	if (node == ctx.calleeExpr || node.resolvedSym == null) return;
	const hook = hookNamed(node.resolvedSym);
	if (hook == "") return;
	addError(ctx, `'${hook}' ${HOOK_RUNS_ONCE}: it has no value to keep and call later`, node.location.line, node.location.column);
}

export function refusePatternExternValue(ctx: CheckerContext, node: Node): void {
	const sym = node.resolvedSym;
	if (node == ctx.calleeExpr || node == ctx.typeExprSlot || sym == null || sym.symbolKind != SymbolKind.Function
			|| !hasFlag(sym, SymbolFlag.ImportC) || !isNativePattern(sym.nativeName)) return;
	addError(ctx,
		`extern function '${sym.name}' is the pattern "${sym.nativeName}", which has a meaning only where it is called, so it has no function value: call it inside an arrow function and pass that`,
		node.location.line, node.location.column);
}

export function isSuperReceiver(object: Node): boolean {
	return object.kind == NodeKind.Identifier && (object.data as IdentifierData).name == "super";
}

function receiverClassOf(callee: Node): Symbol | null {
	if (callee.kind != NodeKind.MemberExpr) return null;
	let object = (callee.data as MemberExprData).object;
	while (object != null && object.kind == NodeKind.HiddenSubConv) object = (object.data as HiddenStdConvData).convExpr;
	if (object == null || isSuperReceiver(object)) return null;
	return declaringSymOf(object.nodeType);
}

export function requiresInit(ctx: CheckerContext, t: Type | null): boolean {
	return noDefaultAt(ctx, t, 0) != null;
}

export function holdsNonNullRef(t: Type | null, depth: int32 = 0): boolean {
	const inner = skipModifier(t);
	if (inner == null || depth > 16 || isMaybeType(inner)) return false;
	if (inner.kind == TypeKind.SizedArray) return inner.typeValue > 0 && holdsNonNullRef(inner.typeReturn, depth + 1);
	if (inner.kind == TypeKind.Array) return false;
	const wrapped = distinctBody(inner);
	if (wrapped != null) return holdsNonNullRef(wrapped, depth + 1);
	if (inner.kind == TypeKind.Union) return !hasNullMember(inner) && anyHoldsNonNullRef(inner.typeChildren, depth);
	const body = inner.kind == TypeKind.GenericInstance && inner.typeReturn != null ? inner.typeReturn : inner;
	if (body.kind == TypeKind.Function || body.kind == TypeKind.Ref || (body.kind == TypeKind.Struct && !isStructType(body))) return true;
	return (body.kind == TypeKind.Tuple || isStructType(body)) && anyHoldsNonNullRef(body.typeChildren, depth);
}

function anyHoldsNonNullRef(parts: readonly Unowned<Type>[] | null, depth: int32): boolean {
	if (parts == null) return false;
	for (const part of parts) {
		if (holdsNonNullRef(part, depth + 1)) return true;
	}
	return false;
}

function noDefaultAt(ctx: CheckerContext, t: Type | null, depth: int32): Type | null {
	const inner = skipModifier(t);
	if (inner == null || depth > 16 || isMaybeType(inner)) return null;
	if (inner.kind == TypeKind.SizedArray) return inner.typeValue > 0 && noDefaultAt(ctx, inner.typeReturn, depth + 1) != null ? inner : null;
	const wrapped = distinctBody(inner);
	if (wrapped != null) return noDefaultAt(ctx, wrapped, depth + 1) != null ? inner : null;
	const body = inner.kind == TypeKind.GenericInstance && inner.typeReturn != null ? inner.typeReturn : inner;
	if (body.kind == TypeKind.Function || body.kind == TypeKind.Ref || (body.kind == TypeKind.Struct && !isStructType(body)) || literalSetLacksZero(body)) return inner;
	if (!isStructType(body) || body.typeChildren == null) return null;
	if (body.typeNames != null && hiddenPrivateField(ctx, declaringSymOf(inner), body.typeNames) != "") return inner;
	for (const field of body.typeChildren) {
		if (noDefaultAt(ctx, field, depth + 1) != null) return inner;
	}
	return null;
}

export function refuseUnassignedRead(ctx: CheckerContext, node: Node, name: string, t: Type | null): void {
	const why = requiresInit(ctx, t) ? ": " + noDefaultReason(ctx, t) : "";
	addError(ctx, "'" + name + "' may be read before it is assigned" + why, node.location.line, node.location.column);
	markInitialized(ctx.initTracker, name);
}

export function noDefaultReason(ctx: CheckerContext, t: Type | null): string {
	const holder = hiddenHolder(ctx, t, 0);
	if (holder == null) return `type '${typeDisplayName(t)}' has no default value`;
	const sealed = `has a private field and can only be built by the module that declares it`;
	return skipModifier(t) == holder ? `type '${typeDisplayName(t)}' ${sealed}` : `type '${typeDisplayName(t)}' holds '${typeDisplayName(holder)}', which ${sealed}`;
}

export function hiddenHolder(ctx: CheckerContext, t: Type | null, depth: int32): Type | null {
	const inner = skipModifier(t);
	if (inner == null || depth > 16 || isMaybeType(inner)) return null;
	if (inner.kind == TypeKind.SizedArray) return hiddenHolder(ctx, inner.typeReturn, depth + 1);
	const body = inner.kind == TypeKind.GenericInstance && inner.typeReturn != null ? inner.typeReturn : inner;
	if (!isStructType(body) || body.typeChildren == null) return null;
	if (body.typeNames != null && hiddenPrivateField(ctx, declaringSymOf(inner), body.typeNames) != "") return inner;
	for (const field of body.typeChildren) {
		const found = hiddenHolder(ctx, field, depth + 1);
		if (found != null) return found;
	}
	return null;
}
