// The alive set settled from each unit's reach rows alone: a mark and sweep from the roots the rows name over
// the edges the rows give (the reference's merge settles the live set the same way, from per-module uses and roots).
// A row is `kind \t n \t fields`, and the n rows after it are its block, descendants included.
//   P import of the unit        N a symbol's own facts and the rows a visit of it runs first
//   D a top-level declaration   S a symbol marked    X a compile-time routine reached    G a generated hook used here
//   M a module made alive by a mark whose symbol no reader of the alive set asks for (a local, a parameter, a member)
//   I a type's TypeInfo demand  K a cell TypeInfo demand
//   Rt Ri Rg Ry roots of the unit in statement order: test, init statement, global destroys, name walk
//   H a key of the unit's own op table: seeded, rank text, the routine it holds (`#` when another module's routine replaced
//     its own), generated, the routine's lowered key; equal rank texts rank by the unit's order
// `O:<key>` stands for the routine the tables' merge keeps for a hook key, `=O:<key>\u001f<fallback>` for its home.
import { isCHeaderPath } from "../module/loader";

export class SettledDemand {
	cell: int32 = -1;
	key: string = "";
	owner: string = "";
	user: string = "";
	baseKey: string = "";
	ops: string[] = [];
}

export class ReachSettled {
	syms: HashSet<string> = new HashSet<string>();
	modules: HashSet<string> = new HashSet<string>();
	typeInfos: string[] = [];
	demands: SettledDemand[] = [];
	foreignOps: HashMap<string, string[]> = new HashMap<string, string[]>();
	compileTimeReaches: string[] = [];
}

class NodeAt {
	unit: int32 = 0;
	at: int32 = 0;
	winner: string = "";
	immortal: boolean = false;
	symModule: string = "";
	copies: string[] = [];
}

class DeclAt {
	unit: int32 = 0;
	at: int32 = 0;
	path: string = "";
	symKey: string = "";
	name: string = "";
	generic: boolean = false;
	bodyLen: int32 = 0;
	len: int32 = 0;
}

class ReachBlock {
	unit: int32 = 0;
	from: int32 = 0;
	to: int32 = 0;
}

class Demand {
	cell: int32 = -1;
	user: string = "";
	key: string = "";
	owner: string = "";
	baseKey: string = "";
	destroy: string = "";
	trace: string = "";
	custody: string = "";
	finalize: string = "";
	release: string = "";
	reach: string = "";
	reachOp: string = "";
	demanders: string[] = [];
	blocks: ReachBlock[] = [];
}

class HookAt {
	seeded: boolean = false;
	rank: string = "";
	symKey: string = "";
	lowered: string = "";
	generated: boolean = false;
	path: string = "";
	order: int32 = 0;
}

class Import {
	source: string = "";
	names: string[] = [];
	aliases: string[] = [];
}

const ANY_EXPORT = "*";

let _rows: string[][] = [];
let _paths: string[] = [];
let _out: ReachSettled = new ReachSettled();
let _nodes = new HashMap<string, NodeAt>();
let _decls = new HashMap<string, DeclAt>();
let _declsOfSym = new HashMap<string, string[]>();
let _declsOfName = new HashMap<string, string[]>();
let _imports = new HashMap<string, Import[]>();
let _visited = new HashSet<string>();
let _walked = new HashSet<string>();
let _named = new HashSet<string>();
let _typeInfoKeys = new HashSet<string>();
let _demands: Demand[] = [];
let _cells = new HashMap<string, Demand>();
let _reached = new HashSet<string>();
let _stack: string[] = [];
let _immortalizes = false;
let _hooks = new HashMap<string, HookAt>();
let _hookOwners = new HashMap<string, string>();

function keyOrEmpty(key: string): string {
	return key == "-" ? "" : key;
}

function hookOf(key: string): HookAt {
	const hook = _hooks.get(key);
	if (hook == null) throw new Error(`internal: reach rows settle names the hook ${key} no unit's op table holds`);
	if (hook.symKey == "#") {
		const owned = _hookOwners.get(hook.lowered);
		if (owned == null || owned == "") throw new Error(`internal: reach rows settle keeps ${hook.path}'s copy of the hook ${key}, whose routine '${hook.lowered}' ${owned == null ? "no" : "more than one"} module's op table holds as its own`);
		hook.symKey = owned;
	}
	return hook;
}

function symOf(token: string): string {
	return token.startsWith("O:") ? hookOf(token.substring(2)).symKey : token;
}

function homeOf(symKey: string, user: string): string {
	const node = _nodes.get(symKey);
	if (node == null) throw new Error(`internal: reach rows settle '${symKey}' has no node row`);
	if (node.symModule != "") return node.symModule;
	const decls = _declsOfSym.get(symKey) ?? [];
	for (const id of decls) if (declOf(id).path == user) return user;
	return decls.length > 0 ? declOf(decls[0]).path : "";
}

function pathOf(token: string): string {
	if (!token.startsWith("=O:")) return token;
	const at = token.indexOf("\u001f");
	const fallback = token.substring(at + 1);
	const home = homeOf(hookOf(token.substring(3, at)).symKey, fallback);
	return home != "" ? home : fallback;
}

function markSym(key: string, user: string): void {
	if (_visited.has(key)) return;
	_visited.add(key);
	const node = _nodes.get(key);
	if (node == null) throw new Error(`internal: reach rows settle '${key}' has no node row`);
	if (node.winner.startsWith("O:")) {
		if (_hooks.has(node.winner.substring(2))) markSym(hookOf(node.winner.substring(2)).symKey, user);
	} else if (node.winner != "") markSym(node.winner, user);
	if (node.immortal) _immortalizes = true;
	_out.syms.add(key);
	const home = node.symModule != "" ? node.symModule : user;
	if (home != "") _out.modules.add(home);
	runNode(node);
	const decls = _declsOfSym.get(key);
	if (decls == null) {
		for (const id of node.copies) {
			_out.syms.add(declOf(id).symKey);
			walkDecl(id);
		}
		return;
	}
	for (const id of decls) walkDecl(id);
}

function runNode(node: NodeAt): void {
	const f = _rows[node.unit][node.at].split("\t");
	execRange(node.unit, node.at + 1, node.at + 1 + (parseInt(f[1]) as int32));
}

function declOf(id: string): DeclAt {
	const decl = _decls.get(id);
	if (decl == null) throw new Error(`internal: reach rows settle names the declaration '${id}' no unit declares`);
	return decl;
}

function walkDecl(id: string): void {
	if (_walked.has(id)) return;
	_walked.add(id);
	const decl = declOf(id);
	if (decl.symKey == "-") throw new Error(`internal: declaration '${decl.name}' of ${decl.path} reached reachability without a symbol`);
	_out.syms.add(decl.symKey);
	const own = _nodes.get(decl.symKey);
	if (own == null) throw new Error(`internal: reach rows settle '${decl.symKey}' has no node row`);
	runNode(own);
	_out.modules.add(decl.path);
	if (decl.generic) return;
	_stack.push(decl.name);
	execRange(decl.unit, decl.at + 1, decl.at + 1 + decl.bodyLen);
	_stack.pop();
	execRange(decl.unit, decl.at + 1 + decl.bodyLen, decl.at + 1 + decl.len);
}

function execRange(unit: int32, from: int32, to: int32): void {
	const rows = _rows[unit];
	let i = from;
	while (i < to) {
		const f = rows[i].split("\t");
		const n = parseInt(f[1]) as int32;
		const kind = f[0];
		if (kind == "S") markSym(symOf(f[2]), pathOf(f[3]));
		else if (kind == "M") _out.modules.add(f[2]);
		else if (kind == "X") {
			if (!_reached.has(f[2])) {
				_reached.add(f[2]);
				const chain = _stack.slice(0);
				chain.push(f[3]);
				_out.compileTimeReaches.push(chain.join(" -> "));
			}
		} else if (kind == "G") noteForeignOp(f[2], pathOf(f[3])); else if (kind == "I") settleObject(unit, i, f);
		else if (kind == "K") settleCell(unit, i, f);
		else throw new Error(`internal: reach rows settle meets the row '${kind}' where an event belongs`);
		i += 1 + n;
	}
}

function noteForeignOp(token: string, user: string): void {
	const hook = token.startsWith("O:") ? hookOf(token.substring(2)) : null;
	if (hook != null && !hook.generated) return;
	const key = hook != null ? hook.symKey : token;
	const home = homeOf(key, user);
	if (home == "" || home == user) return;
	const users = _out.foreignOps.get(key);
	if (users == null) _out.foreignOps.set(key, [user]);
	else if (!users.includes(user)) users.push(user);
}

function opOf(token: string): string {
	return token == "-" ? "" : symOf(token);
}

function settleObject(unit: int32, at: int32, f: string[]): void {
	const key = f[2];
	if (_typeInfoKeys.has(key)) return;
	_typeInfoKeys.add(key);
	const baseLen = parseInt(f[11]) as int32;
	const opsLen = parseInt(f[12]) as int32;
	const n = parseInt(f[1]) as int32;
	execRange(unit, at + 1, at + 1 + baseLen);
	const demand = new Demand();
	demand.key = key;
	demand.user = _paths[unit];
	demand.owner = pathOf(f[3]);
	demand.baseKey = keyOrEmpty(f[4]);
	demand.destroy = opOf(f[5]);
	demand.trace = opOf(f[6]);
	demand.custody = opOf(f[7]);
	demand.finalize = opOf(f[8]);
	demand.release = opOf(f[9]);
	demand.reachOp = opOf(f[10]);
	const block = new ReachBlock();
	block.unit = unit;
	block.from = at + 1 + baseLen + opsLen;
	block.to = at + 1 + n;
	demand.blocks.push(block);
	_demands.push(demand);
	_out.modules.add(demand.owner);
	execRange(unit, at + 1 + baseLen, at + 1 + baseLen + opsLen);
}

function settleCell(unit: int32, at: int32, f: string[]): void {
	const key = f[2];
	const user = f[4];
	const opsLen = parseInt(f[8]) as int32;
	const n = parseInt(f[1]) as int32;
	let demand = _cells.get(key);
	if (demand == null) {
		if (_typeInfoKeys.has(key)) throw new Error(`internal: cell TypeInfo key ${key} is already demanded as another kind`);
		_typeInfoKeys.add(key);
		demand = new Demand();
		demand.cell = parseInt(f[3]) as int32;
		demand.user = user;
		demand.key = key;
		demand.destroy = opOf(f[5]);
		demand.trace = opOf(f[6]);
		demand.custody = opOf(f[7]);
		demand.reachOp = opOf(f[9]);
		_demands.push(demand);
		_cells.set(key, demand);
	}
	if (demand.demanders.includes(user)) return;
	demand.demanders.push(user);
	_out.modules.add(user);
	const block = new ReachBlock();
	block.unit = unit;
	block.from = at + 1 + opsLen;
	block.to = at + 1 + n;
	demand.blocks.push(block);
	execRange(unit, at + 1, at + 1 + opsLen);
}

function walkNamed(path: string, name: string): void {
	const key = `${path}:${name}`;
	if (_named.has(key)) return;
	_named.add(key);
	for (const id of _declsOfName.get(key) ?? []) walkDecl(id);
}

function declaredNameAlive(path: string, name: string): boolean {
	for (const id of _declsOfName.get(`${path}:${name}`) ?? []) {
		if (_out.syms.has(declOf(id).symKey)) return true;
	}
	return false;
}

function reachesAliveThroughReexports(path: string, name: string, memo: HashMap<string, boolean>): boolean {
	const anyName = name == ANY_EXPORT;
	if (anyName ? _out.modules.has(path) : declaredNameAlive(path, name)) return true;
	const key = `${path}:${name}`;
	const known = memo.get(key);
	if (known != null) return known;
	memo.set(key, false);
	const imports = _imports.get(path);
	if (imports == null) return false;
	let reached = false;
	for (const imp of imports) {
		for (let i = 0; i < imp.names.length; i += 1) {
			const isStar = imp.names[i] == ANY_EXPORT;
			const isNamespaceImport = isStar && imp.aliases[i] != ANY_EXPORT;
			if (isNamespaceImport) continue;
			let sourceName = "";
			if (isStar) sourceName = name;
			else if (anyName || imp.aliases[i] == name) sourceName = imp.names[i];
			if (sourceName == "") continue;
			if (reachesAliveThroughReexports(imp.source, sourceName, memo)) reached = true;
		}
	}
	if (reached) {
		memo.set(key, true);
		_out.modules.add(path);
	}
	return reached;
}

function markReexportConduitsAlive(): void {
	const memo = new HashMap<string, boolean>();
	for (const [path, imports] of _imports) {
		if (!_out.modules.has(path)) continue;
		for (const imp of imports) {
			for (let i = 0; i < imp.names.length; i += 1) {
				const isStarExport = imp.names[i] == ANY_EXPORT && imp.aliases[i] == ANY_EXPORT;
				if (isStarExport) continue;
				reachesAliveThroughReexports(imp.source, imp.names[i], memo);
			}
		}
	}
}

function markSideEffectImportsAlive(): void {
	const pending: string[] = [];
	for (const path of _out.modules) pending.push(path);
	while (pending.length > 0) {
		const imports = _imports.get(pending.pop()!);
		if (imports == null) continue;
		for (const imp of imports) {
			if ((imp.names.length > 0 && !isCHeaderPath(imp.source)) || _out.modules.has(imp.source)) continue;
			_out.modules.add(imp.source);
			pending.push(imp.source);
		}
	}
}

function markImportedModulesAlive(): void {
	let known: int32 = -1;
	while (_out.modules.size != known) {
		known = _out.modules.size;
		markSideEffectImportsAlive();
		markReexportConduitsAlive();
	}
}

function noteHook(f: string[], path: string, order: int32): void {
	const hook = new HookAt();
	hook.seeded = f[3] == "1";
	hook.rank = f[4];
	hook.symKey = f[5];
	hook.generated = f[6] == "1";
	hook.lowered = f[7];
	hook.path = path;
	hook.order = order;
	if (hook.generated && hook.symKey != "#") {
		const held = _hookOwners.get(hook.lowered);
		_hookOwners.set(hook.lowered, held != null && held != hook.symKey ? "" : hook.symKey);
	}
	const held = _hooks.get(f[2]);
	if (held != null) {
		if (held.order == hook.order) throw new Error(`internal: reach rows settle the hook ${f[2]} twice for ${path}`);
		const first = held.rank != hook.rank ? held.rank < hook.rank : held.order < hook.order;
		if (held.seeded != hook.seeded ? held.seeded : first) return;
	}
	_hooks.set(f[2], hook);
}

function demandEntry(d: Demand): string {
	return `t\t${d.key}\t${d.owner}\t${d.destroy}\t${d.trace}\t${d.baseKey}\t${d.custody}\t${d.finalize}\t${d.release}\t${d.reach}`;
}

// Nothing here reads a tree, a symbol or a table of the compiler: the rows, the unit paths and the entry are its whole input.
export function settleReachRows(rows: string[][], paths: string[], entryPath: string): ReachSettled {
	_rows = rows;
	_paths = paths;
	_out = new ReachSettled();
	_nodes = new HashMap<string, NodeAt>();
	_decls = new HashMap<string, DeclAt>();
	_declsOfSym = new HashMap<string, string[]>();
	_declsOfName = new HashMap<string, string[]>();
	_imports = new HashMap<string, Import[]>();
	_visited = new HashSet<string>();
	_walked = new HashSet<string>();
	_named = new HashSet<string>();
	_typeInfoKeys = new HashSet<string>();
	_demands = [];
	_cells = new HashMap<string, Demand>();
	_reached = new HashSet<string>();
	_stack = [];
	_immortalizes = false;
	_hooks = new HashMap<string, HookAt>();
	_hookOwners = new HashMap<string, string>();
	const unitDecls: string[][] = [];
	const order = new HashMap<string, int32>();
	for (let unit: int32 = 0; unit < rows.length; unit += 1) if (!order.has(paths[unit])) order.set(paths[unit], unit);
	for (let unit: int32 = 0; unit < rows.length; unit += 1) {
		const ids: string[] = [];
		unitDecls.push(ids);
		let i: int32 = 0;
		while (i < rows[unit].length) {
			const f = rows[unit][i].split("\t");
			const n = parseInt(f[1]) as int32;
			if (f[0] == "N") {
				if (!_nodes.has(f[2])) {
					const node = new NodeAt();
					node.unit = unit;
					node.at = i;
					node.winner = f[3] == "-" ? "" : f[3];
					node.immortal = f[4] == "1";
					node.symModule = f[5];
					node.copies = f[6] == "-" ? [] : f[6].split("\u001f");
					_nodes.set(f[2], node);
				}
			} else if (f[0] == "D") {
				const decl = new DeclAt();
				decl.unit = unit;
				decl.at = i;
				decl.len = n;
				decl.path = f[3];
				decl.symKey = f[4];
				decl.name = f[5];
				decl.generic = f[6] == "1";
				decl.bodyLen = parseInt(f[7]) as int32;
				_decls.set(f[2], decl);
				ids.push(f[2]);
				const named = _declsOfName.get(`${decl.path}:${decl.name}`);
				if (named == null) _declsOfName.set(`${decl.path}:${decl.name}`, [f[2]]);
				else named.push(f[2]);
			} else if (f[0] == "H") noteHook(f, paths[unit], order.get(paths[unit])!);
			else if (f[0] == "P") {
				const imp = new Import();
				imp.source = f[2];
				imp.names = f[3] == "" ? [] : f[3].split("\u001f");
				imp.aliases = f[4] == "" ? [] : f[4].split("\u001f");
				const held = _imports.get(paths[unit]);
				if (held == null) _imports.set(paths[unit], [imp]);
				else held.push(imp);
			}
			i += 1 + n;
		}
	}
	for (let unit = rows.length - 1; unit >= 0; unit -= 1) {
		for (const id of unitDecls[unit]) {
			const key = _decls.get(id)!.symKey;
			if (key == "-") continue;
			const held = _declsOfSym.get(key);
			if (held == null) _declsOfSym.set(key, [id]);
			else held.push(id);
		}
	}
	_out.modules.add(entryPath);
	const initModules = new HashSet<string>();
	const pending: ReachBlock[] = [];
	const pendingPaths: string[] = [];
	const pendingDone: boolean[] = [];
	for (let unit = 0; unit < rows.length; unit += 1) {
		let i: int32 = 0;
		while (i < rows[unit].length) {
			const f = rows[unit][i].split("\t");
			const n = parseInt(f[1]) as int32;
			const kind = f[0];
			if (kind == "Rt") execRange(unit, i + 1, i + 1 + n);
			else if (kind == "Ri") {
				execRange(unit, i + 1, i + 1 + n);
				if (f[2] == "1") initModules.add(paths[unit]);
			} else if (kind == "Rg") {
				const block = new ReachBlock();
				block.unit = unit;
				block.from = i + 1;
				block.to = i + 1 + n;
				pending.push(block);
				pendingPaths.push(paths[unit]);
				pendingDone.push(false);
			} else if (kind == "S") markSym(symOf(f[2]), pathOf(f[3]));
			else if (kind == "M") _out.modules.add(f[2]);
			else if (kind == "Ry") walkNamed(paths[unit], f[2]);
			i += 1 + n;
		}
	}
	const seen = new HashSet<string>();
	const walkList: string[] = [entryPath];
	while (walkList.length > 0) {
		const path = walkList.pop()!;
		if (seen.has(path)) continue;
		seen.add(path);
		if (initModules.has(path)) _out.modules.add(path);
		for (const imp of _imports.get(path) ?? []) walkList.push(imp.source);
	}
	markImportedModulesAlive();
	let again = true;
	while (again) {
		again = false;
		for (let g = 0; g < pending.length; g += 1) {
			if (pendingDone[g] || !_out.modules.has(pendingPaths[g])) continue;
			pendingDone[g] = true;
			execRange(pending[g].unit, pending[g].from, pending[g].to);
			again = true;
		}
		if (again) markImportedModulesAlive();
	}
	if (_immortalizes) {
		for (let i = 0; i < _demands.length; i += 1) {
			const demand = _demands[i];
			if (demand.reachOp == "") continue;
			demand.reach = demand.reachOp;
			for (const block of demand.blocks) execRange(block.unit, block.from, block.to);
		}
	}
	for (const demand of _demands) {
		_out.typeInfos.push(demandEntry(demand));
		const settled = new SettledDemand();
		settled.cell = demand.cell;
		settled.key = demand.key;
		settled.owner = demand.owner;
		settled.user = demand.user;
		settled.baseKey = demand.baseKey;
		settled.ops = [demand.destroy, demand.trace, demand.custody, demand.finalize, demand.release, demand.reach];
		_out.demands.push(settled);
	}
	return _out;
}
