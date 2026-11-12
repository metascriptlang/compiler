import { ModuleGraph, findModule } from "../module/graph";
import { hashContent } from "../utils/contentHash";
import { MapEntry, createMapProvider, loadModuleGraph } from "../module/loader";

export class SegmentGroups {
	members: string[][] = [];
	keys: string[] = [];
	groupOf: HashMap<string, int32> = new HashMap<string, int32>();
}

class GroupWalk {
	graph: ModuleGraph;
	order: HashMap<string, int32> = new HashMap<string, int32>();
	low: HashMap<string, int32> = new HashMap<string, int32>();
	open: string[] = [];
	isOpen: HashSet<string> = new HashSet<string>();
	groups: string[][] = [];

	constructor(graph: ModuleGraph) {
		this.graph = graph;
	}
}

function importedPaths(graph: ModuleGraph, path: string): string[] {
	const mod = findModule(graph, path);
	const out: string[] = [];
	if (mod == null) return out;
	for (const entry of mod.imports) {
		const target = entry.sourcePath;
		if (target != "" && findModule(graph, target) != null) out.push(target);
	}
	return out;
}

function visit(walk: GroupWalk, path: string): void {
	const index = walk.order.size as int32;
	walk.order.set(path, index);
	walk.low.set(path, index);
	walk.open.push(path);
	walk.isOpen.add(path);
	for (const target of importedPaths(walk.graph, path)) {
		if (!walk.order.has(target)) {
			visit(walk, target);
			walk.low.set(path, Math.min(walk.low.get(path)!, walk.low.get(target)!));
		} else if (walk.isOpen.has(target)) {
			walk.low.set(path, Math.min(walk.low.get(path)!, walk.order.get(target)!));
		}
	}
	if (walk.low.get(path)! != index) return;
	const group: string[] = [];
	while (true) {
		const member = walk.open.pop()!;
		walk.isOpen.delete(member);
		group.push(member);
		if (member == path) break;
	}
	walk.groups.push(group);
}

function inLoadOrder(graph: ModuleGraph, group: string[]): string[] {
	const out: string[] = [];
	for (const path of graph.loadOrder) {
		if (group.includes(path)) out.push(path);
	}
	return out;
}

function groupKey(
	graph: ModuleGraph,
	baseKey: string,
	group: string[],
	out: SegmentGroups,
): string {
	const own = out.keys.length as int32;
	const parts: string[] = [baseKey];
	const below = new HashSet<string>();
	for (const path of [...group].sort()) {
		const mod = findModule(graph, path)!;
		const imports: string[] = [];
		for (const entry of mod.imports) {
			imports.push(`${entry.sourceSpecifier}=${entry.sourcePath}`);
			const at = out.groupOf.get(entry.sourcePath);
			if (at != null && at != own) below.add(out.keys[at]);
		}
		parts.push(`${path}\t${hashContent(mod.rawSource)}\t${imports.join(",")}`);
	}
	const belowKeys: string[] = [];
	for (const key of below) belowKeys.push(key);
	parts.push(belowKeys.sort().join(","));
	return hashContent(parts.join("\n"));
}

export function segmentGroups(graph: ModuleGraph, baseKey: string): SegmentGroups {
	const walk = new GroupWalk(graph);
	for (const path of graph.loadOrder) {
		if (!walk.order.has(path)) visit(walk, path);
	}
	const out = new SegmentGroups();
	for (const group of walk.groups) {
		const own = out.keys.length as int32;
		for (const path of group) out.groupOf.set(path, own);
		const key = groupKey(graph, baseKey, group, out);
		out.members.push(inLoadOrder(graph, group));
		out.keys.push(key);
	}
	return out;
}

function chainWithCycle(top: string, cycleSide: string): ModuleGraph {
	const entries: MapEntry[] = [
		{ entryPath: "/p/a.ms", entrySource: `import { b } from "./b"; ${top}` },
		{
			entryPath: "/p/b.ms",
			entrySource: 'import { c } from "./c"; export const b = 1;',
		},
		{
			entryPath: "/p/c.ms",
			entrySource: `import { b } from "./b"; ${cycleSide}`,
		},
	];
	return loadModuleGraph("/p/a.ms", createMapProvider(entries));
}

function keyOf(groups: SegmentGroups, path: string): string {
	return groups.keys[groups.groupOf.get(path)!];
}

test "an import cycle is one group, placed before the group that imports it" {
	const groups = segmentGroups(
		chainWithCycle("export const a = b;", "export const c = 2;"),
		"base",
	);
	assert groups.members.length == 2;
	assert groups.members[0].length == 2 && groups.members[1].length == 1;
	assert groups.groupOf.get("/p/b.ms") == 0 && groups.groupOf.get("/p/c.ms") == 0;
	assert groups.members[1][0] == "/p/a.ms";
}

test "a group's key follows its members and what they import, not its importers" {
	const first = segmentGroups(
		chainWithCycle("export const a = b;", "export const c = 2;"),
		"base",
	);
	const importerEdited = segmentGroups(
		chainWithCycle("export const a = b + 1;", "export const c = 2;"),
		"base",
	);
	assert keyOf(importerEdited, "/p/b.ms") == keyOf(first, "/p/b.ms");
	assert keyOf(importerEdited, "/p/a.ms") != keyOf(first, "/p/a.ms");
	const cycleEdited = segmentGroups(
		chainWithCycle("export const a = b;", "export const c = 3;"),
		"base",
	);
	assert keyOf(cycleEdited, "/p/b.ms") != keyOf(first, "/p/b.ms");
	assert keyOf(cycleEdited, "/p/a.ms") != keyOf(first, "/p/a.ms");
	assert keyOf(first, "/p/b.ms") == keyOf(first, "/p/c.ms");
}

test "another base key gives every group another key" {
	const graph = chainWithCycle("export const a = b;", "export const c = 2;");
	const one = segmentGroups(graph, "base");
	const other = segmentGroups(graph, "other base");
	assert keyOf(one, "/p/a.ms") != keyOf(other, "/p/a.ms");
	assert keyOf(one, "/p/b.ms") != keyOf(other, "/p/b.ms");
}
