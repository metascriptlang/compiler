import { ModuleGraph, ModuleError, ErrorSeverity, createModuleError, findModule } from "../module/graph";
import { Node, NodeKind, Symbol, SymbolKind } from "../ast/node";
import { forEachChild } from "../ast/visitor";
import { lookupModuleProgram } from "./instantiate";
import { hasFlag, isDeclaredCompileTime, markInferredCompileTime, SymbolFlag } from "./symbol";
import { flowTally } from "../compiler/flows";

export interface Reference {
	owner: Symbol | null;
	callee: Symbol;
	modulePath: string;
	line: int32;
	column: int32;
}

function isVmOnlyExtern(sym: Symbol, stdPath: string): boolean {
	return sym.symbolKind == SymbolKind.Function && hasFlag(sym, SymbolFlag.ImportC) && sym.modulePath.startsWith(stdPath + "/meta/");
}

function collectReferences(program: Node, modulePath: string): Reference[] {
	const refs: Reference[] = [];
	const visit = (n: Node, owner: Symbol | null): void => {
		const k = n.kind;
		if (k == NodeKind.MacroDecl || k == NodeKind.ComptimeBlock || k == NodeKind.MethodDecl || k == NodeKind.ConstructorDecl) return;
		let inner = owner;
		if (k == NodeKind.FunctionDecl && n.resolvedSym != null) inner = n.resolvedSym;
		const sym = n.resolvedSym;
		if ((k == NodeKind.Identifier || k == NodeKind.MemberExpr) && sym != null && sym.symbolKind == SymbolKind.Function) {
			refs.push({ owner, callee: sym, modulePath, line: n.location.line, column: n.location.column });
		}
		forEachChild(n, (child: Node): void => visit(child, inner));
	};
	visit(program, null);
	return refs;
}

export interface KeptReferences {
	program: Node;
	refs: Reference[];
}

class VmOnlyGroup {
	members: string[] = [];
	remaining: int32 = 0;
	waitingOn: int32 = 0;
	importers: int32[] = [];
	ran: boolean = false;
}

interface VmOnlyError {
	path: string;
	error: ModuleError;
}

// A routine that calls a vm-only callee is vm-only. A module's routines are decided once the module and
// every module it imports is checked, together as one import-cycle group, because members of a cycle call each
// other: the callees are then final flags of earlier groups or the group's own fixpoint.
export class VmOnlyPass {
	groups: VmOnlyGroup[] = [];
	groupOf = new HashMap<string, int32>();
	done = new HashSet<string>();
	rechecked = new HashSet<string>();
	inferred = new HashMap<Symbol, string>();
	errors: VmOnlyError[] = [];

	constructor(public graph: ModuleGraph, public stdPath: string, public kept: HashMap<string, KeptReferences> | null) {}
}

export function createVmOnlyPass(graph: ModuleGraph, stdPath: string, kept: HashMap<string, KeptReferences> | null = null): VmOnlyPass {
	const pass = new VmOnlyPass(graph, stdPath, kept);
	const order = new HashMap<string, int32>();
	const low = new HashMap<string, int32>();
	const onStack = new HashSet<string>();
	const stack: string[] = [];
	let counter: int32 = 0;
	const importsOf = (path: string): string[] => {
		const out: string[] = [];
		const mod = findModule(graph, path);
		if (mod == null) return out;
		for (const imp of mod.imports) if (imp.sourcePath != "" && findModule(graph, imp.sourcePath) != null) out.push(imp.sourcePath);
		return out;
	};
	const visit = (path: string): void => {
		order.set(path, counter);
		low.set(path, counter);
		counter += 1;
		stack.push(path);
		onStack.add(path);
		for (const to of importsOf(path)) {
			if (!order.has(to)) {
				visit(to);
				if (low.get(to)! < low.get(path)!) low.set(path, low.get(to)!);
			} else if (onStack.has(to) && order.get(to)! < low.get(path)!) {
				low.set(path, order.get(to)!);
			}
		}
		if (low.get(path)! != order.get(path)!) return;
		const group = new VmOnlyGroup();
		const index = pass.groups.length as int32;
		let member = stack.pop();
		onStack.delete(member);
		group.members.push(member);
		pass.groupOf.set(member, index);
		while (member != path) {
			member = stack.pop();
			onStack.delete(member);
			group.members.push(member);
			pass.groupOf.set(member, index);
		}
		group.remaining = group.members.length as int32;
		pass.groups.push(group);
	};
	for (const mod of graph.modules) if (!order.has(mod.path)) visit(mod.path);
	for (let g: int32 = 0; g < pass.groups.length; g += 1) {
		const seen = new HashSet<int32>();
		for (const path of pass.groups[g].members) {
			for (const to of importsOf(path)) {
				const other = pass.groupOf.get(to)!;
				if (other == g || seen.has(other)) continue;
				seen.add(other);
				pass.groups[other].importers.push(g);
				pass.groups[g].waitingOn += 1;
			}
		}
	}
	return pass;
}

// `rechecked` is false only for a module whose check this build kept from an earlier one, so its tree still holds the
// references read from it then.
export function vmOnlyModuleChecked(pass: VmOnlyPass, path: string, rechecked: boolean = true): void {
	if (!pass.groupOf.has(path)) throw new Error(`internal: the vm-only pass was told '${path}' is checked, a module of no group`);
	if (pass.done.has(path)) return;
	pass.done.add(path);
	if (rechecked) pass.rechecked.add(path);
	const g = pass.groupOf.get(path)!;
	pass.groups[g].remaining -= 1;
	runReadyGroup(pass, g);
}

// A module the check loop never reached (no tree) still has to let its group and its importers decide.
export function vmOnlyFinish(pass: VmOnlyPass): void {
	for (const mod of pass.graph.modules) {
		if (!pass.done.has(mod.path)) vmOnlyModuleChecked(pass, mod.path);
	}
	for (const g of pass.groups) {
		if (!g.ran) throw new Error(`internal: the vm-only pass left the group of '${g.members[0]}' undecided`);
	}
	for (const e of pass.errors) findModule(pass.graph, e.path).errors.push(e.error);
	pass.errors = [];
}

function runReadyGroup(pass: VmOnlyPass, g: int32): void {
	const group = pass.groups[g];
	if (group.ran || group.remaining > 0 || group.waitingOn > 0) return;
	group.ran = true;
	decideGroup(pass, group);
	for (const importer of group.importers) {
		pass.groups[importer].waitingOn -= 1;
		runReadyGroup(pass, importer);
	}
}

// A module the build did not check again keeps its checked tree, so the references read from that tree stand.
function referencesKept(pass: VmOnlyPass, program: Node, modulePath: string): Reference[] {
	const held = pass.kept != null ? pass.kept.get(modulePath) : null;
	if (held != null && held.program == program && !pass.rechecked.has(modulePath)) return held.refs;
	flowTally("vmOnly.walked", 1);
	const refs = collectReferences(program, modulePath);
	if (pass.kept != null) pass.kept.set(modulePath, { program, refs });
	return refs;
}

function decideGroup(pass: VmOnlyPass, group: VmOnlyGroup): void {
	const refs: Reference[] = [];
	for (const mod of pass.graph.modules) {
		if (!group.members.includes(mod.path)) continue;
		const program = lookupModuleProgram(pass.graph.dispatchRegistry.instantiation, mod.path);
		if (program == null) continue;
		for (const r of referencesKept(pass, program, mod.path)) refs.push(r);
	}
	const inferred = pass.inferred;
	let changed = true;
	while (changed) {
		changed = false;
		for (const r of refs) {
			if (r.owner == null || inferred.has(r.owner) || isDeclaredCompileTime(r.owner)) continue;
			if (!isVmOnlyExtern(r.callee, pass.stdPath) && !inferred.has(r.callee)) continue;
			inferred.set(r.owner, r.callee.name);
			markInferredCompileTime(r.owner);
			changed = true;
		}
	}
	for (const r of refs) {
		if (r.owner != null) continue;
		const reason = inferred.has(r.callee) ? inferred.get(r.callee) : isVmOnlyExtern(r.callee, pass.stdPath) ? "" : null;
		if (reason == null) continue;
		const because = reason == "" ? `'${r.callee.name}' is provided by the macro VM only` : `'${r.callee.name}' calls '${reason}', which the macro VM alone provides`;
		pass.errors.push({ path: r.modulePath, error: createModuleError(`${because}, so it has no run-time code: call it from a macro`, r.line, r.column, ErrorSeverity.Error) });
	}
}
