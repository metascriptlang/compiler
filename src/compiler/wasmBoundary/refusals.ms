import { ImportEntry } from "../../module/graph";
import {
	Node,
	NodeKind,
	NodeFlag,
	Symbol,
	SymbolKind,
	Type,
	TypeKind,
	BuiltinKind,
	MemberExprData,
	CallExprData,
	BinaryExprData,
	UpdateExprData,
	ArrayAccessData,
	HiddenDerefData,
	HiddenStdConvData,
	TypeAssertionData,
	ProgramData,
	PropertyDeclData,
	MethodDeclData,
	SourceLocation,
} from "../../ast/node";
import { DispatchRegistry } from "../../checker/dispatchRegistry";
import { unwrapDecl } from "../../checker/visibility";
import { membersOf } from "../../checker/unitsInCheck";
import { classDeclNodeOf, parentClassSymOf } from "../../checker/symbol";
import { forEachChild } from "../../ast/visitor";
import { isAssignOp } from "../../ast/operators";
import { PEEL_ALIAS, getBuiltinKind, peelThrough, typeDisplayName } from "../../checker/types";
import { jsMethodMemberName } from "../../codegen/js/expressions";
import {
	BoundaryRefusal,
	HeldAccess,
	MemberAccess,
	MemberUse,
	classSymOf,
	handleTarget,
	isHandleType,
} from "./manifest";
import { HeldUse, JsObjectFinder } from "./jsCalls";

function unlocated(
	file: string,
	code: string,
	message: string,
): BoundaryRefusal {
	return { file, code, message, line: 0, column: 0, endLine: 0, endColumn: 0 };
}

export function placedModuleErrors(placed: string[], lazy: HashSet<string>): BoundaryRefusal[] {
	const errors: BoundaryRefusal[] = [];
	for (const path of placed) {
		if (lazy.has(path)) {
			const message = `'${path}' has @wasm functions but is loaded lazily `
				+ "with import(): a module with @wasm functions must be imported "
				+ "statically";
			errors.push(unlocated(path, "lazy-module", message));
		}
	}
	return errors;
}

export function placedImportErrors(
	importerPath: string,
	imports: ImportEntry[],
	placed: string[],
): BoundaryRefusal[] {
	const errors: BoundaryRefusal[] = [];
	for (const imp of imports) {
		if (!placed.includes(imp.sourcePath) || !imp.names.includes("*")) continue;
		const message = `'${importerPath}' imports '*' from '${imp.sourcePath}', `
			+ "which has @wasm functions: a namespace import is not supported "
			+ "there, import the functions by name";
		errors.push(unlocated(importerPath, "namespace-import", message));
	}
	return errors;
}

function wasmOwnedClass(t: Type | null, handles: Symbol[]): Symbol | null {
	if (t == null) return null;
	const handle = peelThrough(t!, PEEL_ALIAS);
	if (handle == null || !isHandleType(handle!)) return null;
	const target = handleTarget(handle!);
	if (target == null || target!.sym == null || !handles.includes(target!.sym!)) return null;
	if (getBuiltinKind(target!) == BuiltinKind.FfiVecBox) return null;
	return target!.sym!;
}

function isHandleRead(node: Node, handles: Symbol[]): boolean {
	if (node.kind != NodeKind.MemberExpr) return false;
	const d = node.data as MemberExprData;
	if (d.property != "value" && d.property != "take" && d.property != "ptr") {
		return false;
	}
	const t = d.object.nodeType;
	if (t == null) return false;
	const handle = peelThrough(t!, PEEL_ALIAS);
	if (handle == null || !isHandleType(handle!)) return false;
	const target = handleTarget(handle!);
	return target != null && target!.sym != null && handles.includes(target!.sym!);
}

function ownedValueCall(node: Node, handles: Symbol[]): Symbol | null {
	if (node.kind != NodeKind.CallExpr) return null;
	const d = node.data as CallExprData;
	if (d.arguments.length != 0 || d.callee.kind != NodeKind.MemberExpr) return null;
	const m = d.callee.data as MemberExprData;
	if (m.property != "value") return null;
	return wasmOwnedClass(m.object.nodeType, handles);
}

function isAssignTarget(parent: Node, child: Node): boolean {
	if (parent.kind == NodeKind.BinaryExpr) {
		const b = parent.data as BinaryExprData;
		return b.left == child && isAssignOp(b.operator);
	}
	if (parent.kind == NodeKind.UpdateExpr) {
		return (parent.data as UpdateExprData).updateArg == child;
	}
	return false;
}

function isCallee(parent: Node, child: Node): boolean {
	return parent.kind == NodeKind.CallExpr && (parent.data as CallExprData).callee == child;
}

function isHiddenDeref(parent: Node, child: Node): boolean {
	return parent.kind == NodeKind.HiddenDeref && (parent.data as HiddenDerefData).expr == child;
}

function writesThroughCopy(member: Node, above: Node[]): boolean {
	const t = member.nodeType;
	if (t != null && peelThrough(t!, PEEL_ALIAS)?.kind == TypeKind.String) return false;
	let child = member;
	for (let i = above.length - 1; i >= 0; i -= 1) {
		const parent = above[i];
		if (isAssignTarget(parent, child) || isCallee(parent, child)) return true;
		const extends_ = (parent.kind == NodeKind.MemberExpr
			&& (parent.data as MemberExprData).object == child)
			|| (parent.kind == NodeKind.ArrayAccess
				&& (parent.data as ArrayAccessData).array == child)
			|| isHiddenDeref(parent, child);
		if (!extends_) return false;
		child = parent;
	}
	return false;
}

interface MemberScan {
	path: string;
	handles: Symbol[];
	inWasm: Node[];
	uses: MemberUse[];
	errors: BoundaryRefusal[];
}

function refuseAtNode(s: MemberScan, node: Node, code: string, message: string): void {
	const at = node.location;
	s.errors.push({
		file: s.path,
		code,
		message,
		line: at.line,
		column: at.column,
		endLine: at.line,
		endColumn: at.column,
	});
}

function noteUse(
	s: MemberScan,
	cls: Symbol,
	member: Node,
	access: MemberAccess,
	method: Symbol | null,
	site: Node | null,
	receiver: Node | null,
): void {
	const property = (member.data as MemberExprData).property;
	const jsName = method != null ? jsMethodMemberName(property, method) : property;
	s.uses.push({
		classSym: cls,
		property,
		jsName,
		access,
		method,
		valueType: method != null ? null : member.nodeType,
		file: s.path,
		at: member.location,
		site,
		receiver,
	});
}

function memberUseAt(s: MemberScan, cls: Symbol, valueCall: Node, scope: Node[]): void {
	let call = valueCall;
	const above = scope.slice(0);
	while (above.length > 0 && isHiddenDeref(above[above.length - 1], call)) {
		call = above.pop()!;
	}
	const parent = above.length > 0 ? above[above.length - 1] : null;
	const shown = cls.name;
	if (parent == null || parent.kind != NodeKind.MemberExpr
			|| (parent.data as MemberExprData).object != call) {
		refuseAtNode(
			s,
			call,
			"handle-read",
			`Handle<${shown}>.value() reads a wasm-owned object, which the JS side `
				+ `reaches only through its members: call a method or read or write a `
				+ `field as h.value().member, or pass the handle to a @wasm function`,
		);
		return;
	}
	const member = parent!;
	const grand = above.length > 1 ? above[above.length - 2] : null;
	const handle = ((valueCall.data as CallExprData).callee.data as MemberExprData).object;
	if (grand != null && isCallee(grand!, member)) {
		const method = grand!.resolvedSym ?? member.resolvedSym;
		if (method == null || method!.symbolKind != SymbolKind.Function) {
			refuseAtNode(s, member, "handle-member", `'${(member.data as MemberExprData).property}' of `
				+ `wasm-owned ${shown} is not a method of it`);
			return;
		}
		noteUse(s, cls, member, MemberAccess.Call, method, grand!, handle);
		return;
	}
	if (grand != null && isAssignTarget(grand!, member)) {
		const plain = grand!.kind == NodeKind.BinaryExpr
			&& (grand!.data as BinaryExprData).operator == "=";
		const statement = above.length > 2 && above[above.length - 3].kind == NodeKind.ExprStmt;
		if (!plain) noteUse(s, cls, member, MemberAccess.Get, null, null, null);
		const direct = plain && statement;
		noteUse(s, cls, member, MemberAccess.Set, null, direct ? grand! : null, direct ? handle : null);
		return;
	}
	if (writesThroughCopy(member, above.slice(0, above.length - 1))) {
		const field = (member.data as MemberExprData).property;
		refuseAtNode(
			s,
			member,
			"handle-copy-write",
			`h.value().${field} is a copy of the field '${field}' of wasm-owned `
				+ `${shown}, so a write or a method call through it would not reach `
				+ `the object: call a method of ${shown} that does it`,
		);
		return;
	}
	noteUse(s, cls, member, MemberAccess.Get, null, member, handle);
}

function handleMade(node: Node, handles: Symbol[]): Symbol | null {
	if (node.kind != NodeKind.CallExpr) return null;
	const d = node.data as CallExprData;
	if (d.callee.kind != NodeKind.MemberExpr) return null;
	const how = (d.callee.data as MemberExprData).property;
	if (how != "retain" && how != "borrow" && how != "at") return null;
	return wasmOwnedClass(node.nodeType, handles);
}

function constructionAt(s: MemberScan, cls: Symbol, call: Node): void {
	const d = call.data as CallExprData;
	const how = (d.callee.data as MemberExprData).property;
	let made = d.arguments.length == 1 ? d.arguments[0] : null;
	while (made != null && made!.kind == NodeKind.HiddenStdConv) {
		made = (made!.data as HiddenStdConvData).convExpr;
	}
	if (how == "retain" && made != null && made!.kind == NodeKind.NewExpr
			&& made!.resolvedSym != null) {
		s.uses.push({
			classSym: cls,
			property: "constructor",
			jsName: "new",
			access: MemberAccess.New,
			method: made!.resolvedSym,
			valueType: null,
			file: s.path,
			at: made!.location,
			site: made!,
			receiver: null,
		});
		return;
	}
	refuseAtNode(
		s,
		call,
		"handle-make",
		`Handle.${how}(…) of ${cls.name}, which lives in wasm: the JS side makes `
			+ `a Handle<${cls.name}> only as Handle.retain(new ${cls.name}(…)), which `
			+ "builds the object in wasm, or takes it from a @wasm function",
	);
}

function scanMembers(s: MemberScan, node: Node, above: Node[]): void {
	if (s.inWasm.includes(node)) return;
	const cls = ownedValueCall(node, s.handles);
	const made = cls == null ? handleMade(node, s.handles) : null;
	if (cls != null) {
		memberUseAt(s, cls!, node, above);
	} else if (made != null) {
		constructionAt(s, made!, node);
	} else if (isHandleRead(node, s.handles) && !(above.length > 0
			&& isCallee(above[above.length - 1], node)
			&& ownedValueCall(above[above.length - 1], s.handles) != null)) {
		const d = node.data as MemberExprData;
		const shown = typeDisplayName(d.object.nodeType!);
		refuseAtNode(s, node, "handle-read", `${shown} reads a wasm-owned handle: `
			+ "pass it to a @wasm function");
	}
	above.push(node);
	forEachChild(node, (child: Node): void => {
		scanMembers(s, child, above);
	});
	above.pop();
}

export function placedMemberUses(
	handles: Symbol[],
	path: string,
	program: Node,
	inWasm: Node[],
	uses: MemberUse[],
): BoundaryRefusal[] {
	const s: MemberScan = { path, handles, inWasm, uses, errors: [] };
	if (handles.length == 0) return s.errors;
	for (const stmt of (program.data as ProgramData).programStmts) {
		scanMembers(s, stmt, []);
	}
	return s.errors;
}

interface ObjectScan {
	path: string;
	objects: Symbol[];
	inWasm: Node[];
	errors: BoundaryRefusal[];
}

function heldClassOf(s: ObjectScan, t: Type | null): Symbol | null {
	const cls = t == null ? null : classSymOf(t!);
	return cls != null && s.objects.includes(cls!) ? cls : null;
}

function refuseObjectUse(s: ObjectScan, node: Node, code: string, cls: Symbol, what: string, fix: string): void {
	const at = node.location;
	const message = `${what} '${cls.name}', a JS object that wasm-placed code holds, and wasm reaches `
		+ `a JS object only by passing it to a JS function: ${fix}`;
	s.errors.push({ file: s.path, code, message, line: at.line, column: at.column, endLine: at.line, endColumn: at.column });
}

function heldClassValue(s: ObjectScan, node: Node): Symbol | null {
	const sym = node.resolvedSym;
	return sym != null && sym!.symbolKind == SymbolKind.Class && s.objects.includes(sym!) ? sym : null;
}

function scanObjectUses(s: ObjectScan, node: Node): void {
	if (node.kind == NodeKind.TypeAssertion && (node.data as TypeAssertionData).asType != "!") {
		const from = heldClassOf(s, (node.data as TypeAssertionData).asExpr.nodeType);
		const to = heldClassOf(s, node.nodeType);
		if ((from == null) != (to == null)) {
			refuseObjectUse(s, node, "js-object-cast", (to ?? from)!, "this is a cast to or from",
				"cast between JS classes only, or declare an extern function for JS that converts it");
		}
	} else if (node.kind == NodeKind.BinaryExpr && (node.data as BinaryExprData).operator == "instanceof") {
		const d = node.data as BinaryExprData;
		const left = heldClassOf(s, d.left.nodeType);
		const right = heldClassValue(s, d.right);
		if ((left == null) != (right == null)) {
			refuseObjectUse(s, node, "js-object-test", (left ?? right)!, "this is an instanceof test of",
				"test a JS class against a JS class, or declare an extern function for JS that tests it");
		}
	}
	forEachChild(node, (child: Node): void => {
		if (!s.inWasm.includes(child)) scanObjectUses(s, child);
	});
}

export function placedObjectUses(
	objects: Symbol[],
	path: string,
	inWasm: Node[],
): BoundaryRefusal[] {
	const s: ObjectScan = { path, objects, inWasm, errors: [] };
	if (objects.length == 0) return s.errors;
	for (const routine of inWasm) scanObjectUses(s, routine);
	return s.errors;
}

interface HeldScan {
	path: string;
	finder: JsObjectFinder;
	inWasm: Node[];
	uses: HeldUse[];
	errors: BoundaryRefusal[];
}

function heldSymOf(s: HeldScan, t: Type | null): Symbol | null {
	const cls = t == null ? null : classSymOf(t!);
	return cls != null && s.finder.heldOf(cls!) != null ? cls : null;
}

function refuseHeld(s: HeldScan, node: Node, code: string, message: string): void {
	const at = node.location;
	s.errors.push({ file: s.path, code, message, line: at.line, column: at.column, endLine: at.line, endColumn: at.column });
}

function declaresMember(owner: Symbol, property: string): boolean {
	const decl = classDeclNodeOf(owner);
	if (decl == null || decl.kind != NodeKind.ClassDecl) return false;
	for (const member of membersOf(decl)) {
		const m = unwrapDecl(member);
		if (m == null) continue;
		if (m.kind == NodeKind.PropertyDecl && (m.data as PropertyDeclData).propName == property) return true;
		if (m.kind == NodeKind.MethodDecl && (m.data as MethodDeclData).methodName == property) return true;
	}
	return false;
}

function memberOwnerOf(cls: Symbol, property: string): Symbol {
	let owner: Symbol | null = cls;
	for (let depth = 0; owner != null && depth < 64; depth += 1) {
		if (declaresMember(owner!, property)) return owner!;
		owner = parentClassSymOf(owner!);
	}
	return cls;
}

function descendsFromHeld(s: HeldScan, cls: Symbol): Symbol | null {
	let up: Symbol | null = parentClassSymOf(cls);
	for (let depth = 0; up != null && depth < 64; depth += 1) {
		if (s.finder.heldOf(up!) != null) return up;
		up = parentClassSymOf(up!);
	}
	return null;
}

function noteHeld(
	s: HeldScan,
	cls: Symbol,
	access: HeldAccess,
	property: string,
	method: Symbol | null,
	valueType: Type | null,
	at: SourceLocation,
): void {
	s.uses.push({ cls, access, property, method, valueType, file: s.path, at });
}

function heldMemberAt(s: HeldScan, member: Node, above: Node[]): void {
	const d = member.data as MemberExprData;
	const object = d.object.kind == NodeKind.HiddenDeref ? (d.object.data as HiddenDerefData).expr : d.object;
	const named = object.resolvedSym;
	const owned = named != null && named!.symbolKind == SymbolKind.Class && s.finder.heldOf(named!) != null ? named : null;
	const instance = owned == null ? heldSymOf(s, object.nodeType) : null;
	const receiver = instance ?? owned;
	if (receiver == null) return;
	const isStatic = instance == null;
	const shown = `${receiver!.name}.${d.property}`;
	const owner = memberOwnerOf(receiver!, d.property);
	const target = member.resolvedSym == null ? null : member.resolvedSym!.declNode;
	if (target != null && target!.flags.has(NodeFlag.Accessor)) {
		const plain = d.property.startsWith("get_") || d.property.startsWith("set_") ? d.property.slice(4) : d.property;
		refuseHeld(s, member, "js-object-accessor", `'${receiver!.name}.${plain}' is an accessor of a JS class, and a JS class declares fields and methods only: declare '${plain}' as a field`);
		return;
	}
	const parent = above.length > 0 ? above[above.length - 1] : null;
	if (parent != null && isCallee(parent!, member)) {
		const method = parent!.resolvedSym ?? member.resolvedSym;
		if (method == null || method!.symbolKind != SymbolKind.Function) {
			refuseHeld(s, member, "js-object-member", `'${shown}' is called, and wasm-placed code calls only a method a JS class declares`);
			return;
		}
		noteHeld(s, owner, isStatic ? HeldAccess.Static : HeldAccess.Call, d.property, method, null, member.location);
		return;
	}
	const sym = member.resolvedSym;
	if (sym != null && sym!.symbolKind == SymbolKind.Function) {
		refuseHeld(s, member, "js-object-member", `'${shown}' is a method used as a value, and wasm-placed code calls a JS method only where it is written: call it`);
		return;
	}
	if (isStatic) {
		refuseHeld(s, member, "js-object-member", `'${shown}' is a static field of a JS class, and wasm-placed code reaches a static method only: declare an extern function for JS that reads it`);
		return;
	}
	if (parent != null && isAssignTarget(parent!, member)) {
		const plain = parent!.kind == NodeKind.BinaryExpr && (parent!.data as BinaryExprData).operator == "=";
		if (!plain) noteHeld(s, owner, HeldAccess.Get, d.property, null, member.nodeType, member.location);
		noteHeld(s, owner, HeldAccess.Set, d.property, null, member.nodeType, member.location);
		return;
	}
	noteHeld(s, owner, HeldAccess.Get, d.property, null, member.nodeType, member.location);
}

function scanHeldUses(s: HeldScan, node: Node, above: Node[]): void {
	if (node.kind == NodeKind.MemberExpr) {
		heldMemberAt(s, node, above);
	} else if (node.kind == NodeKind.NewExpr) {
		const cls = node.nodeType == null ? null : classSymOf(node.nodeType!);
		if (cls != null && s.finder.heldOf(cls!) != null) {
			const made = node.resolvedSym;
			const ctor = made != null && made!.symbolKind == SymbolKind.Function ? made : null;
			noteHeld(s, cls!, HeldAccess.New, "constructor", ctor, null, node.location);
		} else if (cls != null) {
			const base = descendsFromHeld(s, cls!);
			if (base != null) {
				refuseHeld(s, node, "js-object-extends", `'${cls!.name}' extends '${base!.name}', a JS class declared for JS only: a class wasm-placed code builds cannot extend a JS class, because its objects live in wasm while a JS class's live in JS`);
			}
		}
	} else if (node.kind == NodeKind.TypeAssertion && (node.data as TypeAssertionData).asType != "!") {
		heldSymOf(s, node.nodeType);
		heldSymOf(s, (node.data as TypeAssertionData).asExpr.nodeType);
	}
	above.push(node);
	forEachChild(node, (child: Node): void => {
		if (!s.inWasm.includes(child)) scanHeldUses(s, child, above);
	});
	above.pop();
}

export function placedHeldUses(
	finder: JsObjectFinder,
	path: string,
	inWasm: Node[],
	uses: HeldUse[],
): BoundaryRefusal[] {
	const s: HeldScan = { path, finder, inWasm, uses, errors: [] };
	for (const routine of inWasm) scanHeldUses(s, routine, []);
	return s.errors;
}

function isPublicName(visibility: string): boolean {
	return visibility != "private" && visibility != "protected";
}

export function publicMemberUses(
	cls: Symbol,
	registry: DispatchRegistry,
	path: string,
	taken: MemberUse[],
): MemberUse[] {
	const out: MemberUse[] = [];
	const add = (u: MemberUse): void => {
		const dup = taken.some((t) => t.access == u.access && t.jsName == u.jsName)
			|| out.some((t) => t.access == u.access && t.jsName == u.jsName);
		if (!dup) out.push(u);
	};
	let owner: Symbol | null = cls;
	for (let depth = 0; owner != null && depth < 64; depth += 1) {
		addOwnMembers(cls, owner!, registry, path, add);
		const parent = parentClassSymOf(owner!);
		owner = parent;
	}
	return out;
}

function addOwnMembers(
	cls: Symbol,
	owner: Symbol,
	registry: DispatchRegistry,
	path: string,
	add: (u: MemberUse) => void,
): void {
	const decl = classDeclNodeOf(owner);
	if (decl == null || decl.kind != NodeKind.ClassDecl) return;
	let body = cls.symbolType;
	if (body != null && body.kind == TypeKind.Ref && body.typeReturn != null) body = body.typeReturn;
	for (const member of membersOf(decl)) {
		const m = unwrapDecl(member);
		if (m == null || m.kind != NodeKind.PropertyDecl) continue;
		const pd = m.data as PropertyDeclData;
		if (pd.propIsStatic || !isPublicName(pd.propVisibility) || body == null) continue;
		const at = body.typeNames.indexOf(pd.propName);
		if (at < 0) continue;
		const field = (access: MemberAccess): MemberUse => ({
			classSym: cls,
			property: pd.propName,
			jsName: pd.propName,
			access,
			method: null,
			valueType: body!.typeChildren[at],
			file: path,
			at: m.location,
			site: null,
			receiver: null,
		});
		add(field(MemberAccess.Get));
		if (!pd.propIsReadonly) add(field(MemberAccess.Set));
	}
	const entries = registry.byClass.get(owner) ?? [];
	for (const e of entries) {
		const m = unwrapDecl(e.sym.declNode);
		if (m == null || m.kind != NodeKind.MethodDecl) continue;
		const md = m.data as MethodDeclData;
		if (md.methodIsStatic || !isPublicName(md.methodVisibility) || md.methodBody == null) continue;
		if (e.methodName == "constructor" || e.methodName.startsWith("#")) continue;
		add({
			classSym: cls,
			property: e.methodName,
			jsName: jsMethodMemberName(e.methodName, e.sym),
			access: MemberAccess.Call,
			method: e.sym,
			valueType: null,
			file: path,
			at: m.location,
			site: null,
			receiver: null,
		});
	}
}
