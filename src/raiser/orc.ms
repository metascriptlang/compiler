// Raiser ORC — cycle collector (Bacon synchronous trial deletion).
//
// ARC (rcIncref/rcDecref in value.ms) reclaims everything except reference
// cycles, whose rc never reaches 0. This collector finds garbage cycles via
// trial deletion: tentatively remove every heap-internal edge; objects left
// with rc>0 still have an external (register) reference and are kept; objects
// left at rc==0 are pure garbage cycles and are reclaimed.

import {
	RaiserValue, RaiserValueKind, RaiserHeapKind, handleIndex, raiserArray, raiserObject,
	RaiserArrayHeap, RaiserObjectHeap, rcDecref,
	createArrayHeap, createStructHeap, heapSeqHandles, heapAllocArray, heapAllocObject,
	heapObjectSetField, heapArrayPush, rcIncref, fieldValueAt, arrayHoldsHandles, arrayHeldCount, arrayHeldAt,
	handleHeapKind, raiserNil, RaiserFutureCounts, futureSlot, futureHandle, futureHandleLive, createFutureCounts, orcField, setOrcField, rcDecrefHandle, rcDecIsLast, rcForgetRoot, ORC_COLOR_MASK, ORC_ROOT_SHIFT, heapAllocArrayOf, ORC_DEFAULT_THRESHOLD, RaiserClassType, createClassType, layOutObject,
	isSeqHandle, isObjectCell, objectCellHandle, objectCellClass, objectCellFieldValue, objectCellStoreField, seqCellOf, heapArrayRc, heapArraySetRc, heapArrayCyclic, arrayHeldStore, heapArraySetFlags, handleValue, placeClassType
} from "./value";
import { liveCellBlocks } from "./memory";
import { objectCellNew, objectCellSlot, objectCellSetSlot, objectCellType } from "./objectCell";
import { RaiserRegClass } from "./bytecode";

const COL_BLACK = 0;   // in use / alive (alloc default)
const COL_GRAY = 1;    // under examination
const COL_WHITE = 2;   // condemned (garbage)

export type OrcDestroy = (handle: int64) => void;

const COLOR_MASK = ORC_COLOR_MASK;
const ROOT_SHIFT = ORC_ROOT_SHIFT;
const MIN_THRESHOLD = 16;
const NEVER_COLLECT = 2147483647;

function colorField(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, h: int64): int32 {
	return orcField(arrHeap, objHeap, h);
}

function setColorField(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, h: int64, field: int32): void {
	setOrcField(arrHeap, objHeap, h, field);
}

function colorAt(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, h: int64): int32 {
	return colorField(arrHeap, objHeap, h) & COLOR_MASK;
}

function setColorAt(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, h: int64, col: int32): void {
	setColorField(arrHeap, objHeap, h, (colorField(arrHeap, objHeap, h) & ~COLOR_MASK) | col);
}

function registered(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, h: int64): boolean {
	return (colorField(arrHeap, objHeap, h) >> ROOT_SHIFT) != 0;
}

function futureCounts(arrHeap: RaiserArrayHeap): RaiserFutureCounts {
	const counts = arrHeap.futures;
	if (counts == null) throw new Error("internal: a future handle reached the cycle collector on a heap with no future table");
	return counts;
}

function countAt(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, h: int64): int32 {
	const kind = handleHeapKind(h);
	if (kind == RaiserHeapKind.Seq) return heapArrayRc(arrHeap, h);
	if (kind == RaiserHeapKind.Future) return futureCounts(arrHeap).rc[futureSlot(h)];
	return objHeap.objects[handleIndex(h)].rc;
}

function addCount(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, h: int64, delta: int32): void {
	const kind = handleHeapKind(h);
	if (kind == RaiserHeapKind.Seq) { heapArraySetRc(arrHeap, h, heapArrayRc(arrHeap, h) + delta); }
	else if (kind == RaiserHeapKind.Future) { futureCounts(arrHeap).rc[futureSlot(h)] += delta; }
	else { objHeap.objects[handleIndex(h)].rc += delta; }
}

function setCount(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, h: int64, count: int32): void {
	const kind = handleHeapKind(h);
	if (kind == RaiserHeapKind.Seq) { heapArraySetRc(arrHeap, h, count); }
	else if (kind == RaiserHeapKind.Future) { futureCounts(arrHeap).rc[futureSlot(h)] = count; }
	else { objHeap.objects[handleIndex(h)].rc = count; }
}

interface OrcEnv {
	owners: int64[];
	indices: int32[];
	children: int64[];
	toFree: int64[];
	touched: number;
	edges: number;
	rcSum: number;
	keepThreshold: boolean;
	ownedCycles: boolean;   // a traced cell's class is under the collector only because this build checks owned cycles
}

function collectableHandle(held: RaiserValue): int64 {
	return held.kind == RaiserValueKind.Array || held.kind == RaiserValueKind.Object || held.kind == RaiserValueKind.Future ? held.intVal : 0;
}

function pushSlot(env: OrcEnv, owner: int64, index: int32, held: RaiserValue): void {
	const child = collectableHandle(held);
	if (child == 0) return;
	env.owners.push(owner);
	env.indices.push(index);
	env.children.push(child);
}

function traceCell(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, env: OrcEnv, h: int64): void {
	const kind = handleHeapKind(h);
	if (isObjectCell(h)) {
		const t = objectCellClass(arrHeap.types, h);
		for (let i = 0; i < t.cyclic.length; i += 1) {
			if (!t.cyclic[i]) continue;
			pushSlot(env, h, i as int32, t.kinds[i] == RaiserRegClass.Dyn ? objectCellFieldValue(arrHeap, h, i) : handleValue(objectCellSlot(t, seqCellOf(h), i)));
		}
	} else if (kind == RaiserHeapKind.Future) {
		const edges = futureCounts(arrHeap).edges;
		if (edges == null) throw new Error("internal: a future is traced on a heap whose VM gave its table no edges");
		const count = edges.count(h);
		for (let i = 0; i < count; i += 1) {
			const child = edges.at(h, i as int32);
			if (child == 0) continue;
			env.owners.push(h);
			env.indices.push(i as int32);
			env.children.push(child);
		}
	} else if (kind == RaiserHeapKind.Seq) {
		if (!heapArrayCyclic(arrHeap, h) || !arrayHoldsHandles(arrHeap, h)) return;
		const count = arrayHeldCount(arrHeap, h);
		for (let i = 0; i < count; i += 1) pushSlot(env, h, i as int32, arrayHeldAt(arrHeap, h, i));
	} else {
		const obj = objHeap.objects[handleIndex(h)];
		const cyclic = obj.classType.cyclic;
		for (let i = 0; i < obj.slots.length; i += 1) {
			if (cyclic[i]) pushSlot(env, h, i as int32, fieldValueAt(obj, i));
		}
	}
}

function clearSlot(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, owner: int64, index: int32): void {
	if (isObjectCell(owner)) {
		const t = objectCellClass(arrHeap.types, owner);
		if (t.kinds[index] == RaiserRegClass.Dyn) objectCellStoreField(arrHeap, owner, index, raiserNil());
		else objectCellSetSlot(t, seqCellOf(owner), index, 0);
		return;
	}
	if (handleHeapKind(owner) == RaiserHeapKind.Future) {
		const edges = futureCounts(arrHeap).edges;
		if (edges == null) throw new Error("internal: a future is cleared on a heap whose VM gave its table no edges");
		edges.clear(owner, index);
		return;
	}
	if (isSeqHandle(owner)) {
		arrayHeldStore(arrHeap, owner, index, raiserNil());
		return;
	}
	const obj = objHeap.objects[handleIndex(owner)];
	const kind = obj.classType.kinds[index];
	if (kind == RaiserRegClass.Ref) { obj.slots[index] = 0; }
	else if (kind == RaiserRegClass.Dyn) { obj.values[obj.slots[index]] = raiserNil(); }
	else throw new Error("internal: a collector slot names a field that holds no handle");
}

function popSlot(env: OrcEnv): void {
	env.owners.length = env.owners.length - 1;
	env.indices.length = env.indices.length - 1;
	env.children.length = env.children.length - 1;
}

function markGrayCell(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, env: OrcEnv, h: int64): void {
	if (colorAt(arrHeap, objHeap, h) == COL_GRAY) return;
	setColorAt(arrHeap, objHeap, h, COL_GRAY);
	env.touched += 1;
	env.ownedCycles = env.ownedCycles || cellOwnedCycle(objHeap, h);
	env.rcSum += countAt(arrHeap, objHeap, h);
	traceCell(arrHeap, objHeap, env, h);
	while (env.children.length > 0) {
		const child = env.children[env.children.length - 1];
		popSlot(env);
		addCount(arrHeap, objHeap, child, -1);
		env.edges += 1;
		if (colorAt(arrHeap, objHeap, child) != COL_GRAY) {
			setColorAt(arrHeap, objHeap, child, COL_GRAY);
			env.touched += 1;
			env.ownedCycles = env.ownedCycles || cellOwnedCycle(objHeap, child);
			env.rcSum += countAt(arrHeap, objHeap, child) + 1;
			traceCell(arrHeap, objHeap, env, child);
		}
	}
}

function scanBlackCell(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, env: OrcEnv, h: int64): void {
	setColorAt(arrHeap, objHeap, h, COL_BLACK);
	const until = env.children.length;
	traceCell(arrHeap, objHeap, env, h);
	while (env.children.length > until) {
		const child = env.children[env.children.length - 1];
		popSlot(env);
		addCount(arrHeap, objHeap, child, 1);
		if (colorAt(arrHeap, objHeap, child) != COL_BLACK) {
			setColorAt(arrHeap, objHeap, child, COL_BLACK);
			traceCell(arrHeap, objHeap, env, child);
		}
	}
}

function scanCell(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, env: OrcEnv, h: int64): void {
	if (colorAt(arrHeap, objHeap, h) != COL_GRAY) return;
	if (countAt(arrHeap, objHeap, h) > 0) { scanBlackCell(arrHeap, objHeap, env, h); return; }
	setColorAt(arrHeap, objHeap, h, COL_WHITE);
	traceCell(arrHeap, objHeap, env, h);
	while (env.children.length > 0) {
		const child = env.children[env.children.length - 1];
		popSlot(env);
		if (colorAt(arrHeap, objHeap, child) != COL_GRAY) continue;
		if (countAt(arrHeap, objHeap, child) > 0) {
			scanBlackCell(arrHeap, objHeap, env, child);
		} else {
			setColorAt(arrHeap, objHeap, child, COL_WHITE);
			traceCell(arrHeap, objHeap, env, child);
		}
	}
}

function collectColorCell(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, env: OrcEnv, h: int64, col: int32, clear: boolean): void {
	if (colorAt(arrHeap, objHeap, h) != col || registered(arrHeap, objHeap, h)) return;
	setColorAt(arrHeap, objHeap, h, COL_BLACK);
	env.toFree.push(h);
	traceCell(arrHeap, objHeap, env, h);
	while (env.children.length > 0) {
		const at = env.children.length - 1;
		const owner = env.owners[at];
		const index = env.indices[at];
		const child = env.children[at];
		popSlot(env);
		if (clear) clearSlot(arrHeap, objHeap, owner, index);
		if (colorAt(arrHeap, objHeap, child) == col && !registered(arrHeap, objHeap, child)) {
			setColorAt(arrHeap, objHeap, child, COL_BLACK);
			env.toFree.push(child);
			traceCell(arrHeap, objHeap, env, child);
		}
	}
}

// A future whose last count went waits in `dead` for the VM to destroy it and is no root.
function futureCandidate(arrHeap: RaiserArrayHeap, handle: int64): boolean {
	const counts = arrHeap.futures;
	return counts != null && futureHandleLive(counts, handle) && counts.rc[futureSlot(handle)] > 0;
}

export function orcRegisterCandidate(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, handle: int64): boolean {
	if (handle == 0) return false;
	const kind = handleHeapKind(handle);
	if (kind != RaiserHeapKind.Seq && kind != RaiserHeapKind.Object && kind != RaiserHeapKind.Future) return false;
	if (kind == RaiserHeapKind.Future && !futureCandidate(arrHeap, handle)) return false;
	if (registered(arrHeap, objHeap, handle)) return false;
	const roots = arrHeap.orcRoots;
	setColorField(arrHeap, objHeap, handle, COL_BLACK | ((roots.length + 1) << ROOT_SHIFT));
	roots.push(handle);
	return roots.length - ORC_DEFAULT_THRESHOLD >= arrHeap.orcThreshold;
}

export function orcUnregister(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, handle: int64): void {
	const kind = handleHeapKind(handle);
	if (kind != RaiserHeapKind.Seq && kind != RaiserHeapKind.Object && kind != RaiserHeapKind.Future) return;
	if (!registered(arrHeap, objHeap, handle)) return;
	rcForgetRoot(arrHeap, objHeap, handle);
}

function cellOwnedCycle(objHeap: RaiserObjectHeap, h: int64): boolean {
	if (isObjectCell(h)) return objectCellClass(objHeap.types, h).ownedCycle;
	return handleHeapKind(h) == RaiserHeapKind.Object && objHeap.objects[handleIndex(h)].classType.ownedCycle;
}

function cellClassName(objHeap: RaiserObjectHeap, h: int64): string {
	return isObjectCell(h) ? objectCellClass(objHeap.types, h).name : objHeap.objects[handleIndex(h)].classType.name;
}

// A dead set leaks in a release build only where a cell of an owned-cycle class lies on a cycle
// inside it; an owned tree hanging off a plain garbage cycle is freed there too. The cycles are the
// strongly connected components of the set's own edges (iterative Tarjan), read before any slot is cleared.
function ownedCycleNames(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, env: OrcEnv): string {
	const dead = env.toFree;
	const at = new Map<int64, int32>();
	for (let i = 0; i < dead.length; i += 1) at.set(dead[i], i as int32);
	const start: int32[] = [];
	const adj: int32[] = [];
	for (const h of dead) {
		start.push(adj.length as int32);
		traceCell(arrHeap, objHeap, env, h);
		while (env.children.length > 0) {
			const k = at.get(env.children[env.children.length - 1]);
			popSlot(env);
			if (k != undefined) adj.push(k);
		}
	}
	start.push(adj.length as int32);
	const order: int32[] = [];
	const low: int32[] = [];
	const onStack: boolean[] = [];
	for (let i = 0; i < dead.length; i += 1) { order.push(-1); low.push(0); onStack.push(false); }
	const stack: int32[] = [];
	const frameNode: int32[] = [];
	const framePos: int32[] = [];
	const names: string[] = [];
	let next: int32 = 0;
	for (let root: int32 = 0; root < dead.length; root += 1) {
		if (order[root] >= 0) continue;
		order[root] = next; low[root] = next; next += 1;
		stack.push(root); onStack[root] = true;
		frameNode.push(root); framePos.push(start[root]);
		while (frameNode.length > 0) {
			const top = frameNode.length - 1;
			const v = frameNode[top];
			if (framePos[top] < start[v + 1]) {
				const w = adj[framePos[top]];
				framePos[top] += 1;
				if (order[w] < 0) {
					order[w] = next; low[w] = next; next += 1;
					stack.push(w); onStack[w] = true;
					frameNode.push(w); framePos.push(start[w]);
				} else if (onStack[w] && order[w] < low[v]) low[v] = order[w];
				continue;
			}
			frameNode.length = top;
			framePos.length = top;
			if (top > 0 && low[v] < low[frameNode[top - 1]]) low[frameNode[top - 1]] = low[v];
			if (low[v] != order[v]) continue;
			let base = stack.length;
			do { base -= 1; onStack[stack[base]] = false; } while (stack[base] != v);
			let cycle = stack.length - base > 1;
			for (let e = start[v]; !cycle && e < start[v + 1]; e += 1) cycle = adj[e] == v;
			for (let k = base; cycle && k < stack.length; k += 1) {
				const h = dead[stack[k]];
				if (cellOwnedCycle(objHeap, h) && !names.includes(cellClassName(objHeap, h))) names.push(cellClassName(objHeap, h));
			}
			stack.length = base;
		}
	}
	return names.join(", ");
}

function clearEdges(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, env: OrcEnv, h: int64): void {
	traceCell(arrHeap, objHeap, env, h);
	while (env.children.length > 0) {
		const at = env.children.length - 1;
		clearSlot(arrHeap, objHeap, env.owners[at], env.indices[at]);
		popSlot(env);
	}
}

export function orcCollect(arrHeap: RaiserArrayHeap, objHeap: RaiserObjectHeap, destroy: OrcDestroy, refuseOwnedCycle: ((names: string) => void) | null = null): int32 {
	const roots = arrHeap.orcRoots;
	for (let i = roots.length - 1; i >= 0; i -= 1) {
		if (handleHeapKind(roots[i]) == RaiserHeapKind.Future && !futureCandidate(arrHeap, roots[i])) rcForgetRoot(arrHeap, objHeap, roots[i]);
	}
	if (roots.length == 0) return 0;
	const env: OrcEnv = { owners: [], indices: [], children: [], toFree: [], touched: 0, edges: 0, rcSum: 0, keepThreshold: false, ownedCycles: false };
	const count = roots.length;
	for (let i = count - 1; i >= 0; i -= 1) markGrayCell(arrHeap, objHeap, env, roots[i]);
	let colToCollect = COL_WHITE;
	if (env.rcSum == env.edges) {
		colToCollect = COL_GRAY;
		env.keepThreshold = true;
	} else {
		for (let i = count - 1; i >= 0; i -= 1) scanCell(arrHeap, objHeap, env, roots[i]);
	}
	for (let i = 0; i < count; i += 1) {
		const h = roots[i];
		setColorField(arrHeap, objHeap, h, colorField(arrHeap, objHeap, h) & COLOR_MASK);
		collectColorCell(arrHeap, objHeap, env, h, colToCollect, !env.ownedCycles);
	}
	if (env.ownedCycles) {
		const names = refuseOwnedCycle != null ? ownedCycleNames(arrHeap, objHeap, env) : "";
		if (refuseOwnedCycle != null && names != "") {
			roots.length = 0;
			refuseOwnedCycle(names);
			return 0;
		}
		for (const h of env.toFree) clearEdges(arrHeap, objHeap, env, h);
	}
	const oldThreshold = arrHeap.orcThreshold;
	arrHeap.orcThreshold = NEVER_COLLECT;
	roots.length = 0;
	for (const h of env.toFree) {
		setCount(arrHeap, objHeap, h, 1);
		destroy(h);
	}
	arrHeap.orcThreshold = oldThreshold;
	const freed = env.toFree.length;
	if (!env.keepThreshold) {
		if (freed * 2 >= env.touched) {
			arrHeap.orcThreshold = Math.max(Math.floor(oldThreshold * 2 / 3), MIN_THRESHOLD);
		} else if (oldThreshold < Math.floor(NEVER_COLLECT / 4)) {
			const base = oldThreshold <= 0 ? ORC_DEFAULT_THRESHOLD : oldThreshold;
			arrHeap.orcThreshold = Math.floor(base / 2) + base;
		}
	}
	return freed as int32;
}

// --- Tests ---

function nodeType(): RaiserClassType {
	const type = createClassType("Node", -1, [], ["next", "kids", "more", "spare", "items"], [RaiserRegClass.Dyn, RaiserRegClass.Dyn, RaiserRegClass.Dyn, RaiserRegClass.Dyn, RaiserRegClass.Dyn]);
	for (let i = 0; i < 5; i += 1) type.cyclic[i] = true;
	return type;
}

function allocNode(obj: RaiserObjectHeap): int64 {
	const h = heapAllocObject(obj);
	layOutObject(obj.objects[handleIndex(h)], nodeType());
	obj.objects[handleIndex(h)].rc = 0;
	return h;
}

function linkObjects(arr: RaiserArrayHeap, obj: RaiserObjectHeap, from: int64, to: int64, name: string): void {
	rcIncref(arr, obj, raiserObject(to));
	heapObjectSetField(arr, obj, from, name, raiserObject(to));
}

function freeByCount(arr: RaiserArrayHeap, obj: RaiserObjectHeap): OrcDestroy {
	return (h: int64): void => { rcDecrefHandle(arr, obj, h); };
}

test "orcCollect walks a ring as long as the heap without native recursion, kept and collected" {
	const arr = createArrayHeap();
	const obj = createStructHeap();
	const count = 300000;
	const first = allocNode(obj);
	let prev = first;
	for (let i = 1; i < count; i += 1) {
		const next = allocNode(obj);
		linkObjects(arr, obj, prev, next, "next");
		prev = next;
	}
	linkObjects(arr, obj, prev, first, "next");
	rcIncref(arr, obj, raiserObject(first));
	orcRegisterCandidate(arr, obj, first);
	assert orcCollect(arr, obj, freeByCount(arr, obj)) == 0;
	assert obj.objects[handleIndex(first)].rc == 2 && obj.objects[handleIndex(prev)].rc == 1;
	rcDecref(arr, obj, raiserObject(first));
	orcRegisterCandidate(arr, obj, first);
	assert orcCollect(arr, obj, freeByCount(arr, obj)) == count;
	assert obj.freeList.length == count;
}

test "orcCollect frees a registered garbage cycle and leaves unregistered cells alone" {
	const arr = createArrayHeap();
	const obj = createStructHeap();
	const a = allocNode(obj);
	const b = allocNode(obj);
	linkObjects(arr, obj, a, b, "next");
	linkObjects(arr, obj, b, a, "next");
	const c = allocNode(obj);
	const d = allocNode(obj);
	linkObjects(arr, obj, c, d, "next");
	linkObjects(arr, obj, d, c, "next");
	const live = allocNode(obj);
	rcIncref(arr, obj, raiserObject(live));
	assert !orcRegisterCandidate(arr, obj, a);
	assert arr.orcRoots.length == 1;
	assert orcCollect(arr, obj, freeByCount(arr, obj)) == 2;
	assert obj.freeList.length == 2;
	assert obj.objects[handleIndex(c)].rc == 1 && obj.objects[handleIndex(d)].rc == 1;
	assert obj.objects[handleIndex(live)].rc == 1;
	assert arr.orcRoots.length == 0;
}

test "orcCollect keeps an externally referenced registered cycle and drops it from the roots" {
	const arr = createArrayHeap();
	const obj = createStructHeap();
	const a = allocNode(obj);
	const b = allocNode(obj);
	linkObjects(arr, obj, a, b, "next");
	linkObjects(arr, obj, b, a, "next");
	rcIncref(arr, obj, raiserObject(a));
	orcRegisterCandidate(arr, obj, a);
	assert orcCollect(arr, obj, freeByCount(arr, obj)) == 0;
	assert obj.objects[handleIndex(a)].rc == 2 && obj.objects[handleIndex(b)].rc == 1;
	assert arr.orcRoots.length == 0;
	assert obj.objects[handleIndex(a)].color == 0;
	assert !orcRegisterCandidate(arr, obj, a);
	assert arr.orcRoots.length == 1;
}

test "orcCollect clears each slot of a three-node ring before its destroy runs, once per cell" {
	const arr = createArrayHeap();
	const obj = createStructHeap();
	const a = allocNode(obj);
	const b = allocNode(obj);
	const c = allocNode(obj);
	linkObjects(arr, obj, a, b, "next");
	linkObjects(arr, obj, b, c, "next");
	linkObjects(arr, obj, c, a, "next");
	orcRegisterCandidate(arr, obj, b);
	const calls: int64[] = [];
	const destroy: OrcDestroy = (h: int64): void => {
		const cell = obj.objects[handleIndex(h)];
		assert fieldValueAt(cell, 0).kind == RaiserValueKind.Nil;
		assert cell.rc == 1;
		calls.push(h);
		rcDecrefHandle(arr, obj, h);
	};
	assert orcCollect(arr, obj, destroy) == 3;
	assert calls.length == 3;
	assert calls[0] != calls[1] && calls[1] != calls[2] && calls[0] != calls[2];
	assert obj.freeList.length == 3;
}

test "orcCollect frees a cycle that runs through an array, holding handles as items and as words" {
	const arr = createArrayHeap();
	const obj = createStructHeap();
	const o = allocNode(obj);
	const items = heapAllocArray(arr);
	const words = heapAllocArrayOf(arr, RaiserRegClass.Ref);
	heapArraySetFlags(arr, items, true, false, false);
	heapArraySetFlags(arr, words, true, false, false);
	heapObjectSetField(arr, obj, o, "items", raiserArray(items));
	heapArrayPush(arr, items, raiserArray(words));
	heapArrayPush(arr, words, handleValue(o));
	rcIncref(arr, obj, raiserObject(o));
	orcRegisterCandidate(arr, obj, items);
	assert orcCollect(arr, obj, freeByCount(arr, obj)) == 3;
	assert heapSeqHandles(arr).length == 0 && obj.freeList.length == 1;
}

test "a last release takes an object root and an array root out of the cycle roots before their destroy runs" {
	const arr = createArrayHeap();
	const obj = createStructHeap();
	const o = allocNode(obj);
	rcIncref(arr, obj, raiserObject(o));
	const items = heapAllocArray(arr);
	heapArraySetRc(arr, items, 1);
	orcRegisterCandidate(arr, obj, o);
	orcRegisterCandidate(arr, obj, items);
	assert arr.orcRoots.length == 2;
	assert rcDecIsLast(arr, obj, o);
	assert arr.orcRoots.length == 1 && arr.orcRoots[0] == items;
	assert rcDecIsLast(arr, obj, items);
	assert arr.orcRoots.length == 0;
	assert orcCollect(arr, obj, freeByCount(arr, obj)) == 0;
}

test "orcRegisterCandidate asks for a collection at 128 plus the threshold and the threshold follows the runtime rule" {
	const arr = createArrayHeap();
	const obj = createStructHeap();
	for (let i = 0; i < 255; i += 1) {
		const h = allocNode(obj);
		rcIncref(arr, obj, raiserObject(h));
		assert !orcRegisterCandidate(arr, obj, h);
	}
	const last = allocNode(obj);
	rcIncref(arr, obj, raiserObject(last));
	assert orcRegisterCandidate(arr, obj, last);
	assert orcCollect(arr, obj, freeByCount(arr, obj)) == 0;
	assert arr.orcThreshold == 192;
	assert arr.orcRoots.length == 0;

	const a = allocNode(obj);
	const b = allocNode(obj);
	linkObjects(arr, obj, a, b, "next");
	linkObjects(arr, obj, b, a, "next");
	orcRegisterCandidate(arr, obj, a);
	orcRegisterCandidate(arr, obj, last);
	assert orcCollect(arr, obj, freeByCount(arr, obj)) == 2;
	assert arr.orcThreshold == 128;
}

test "orcCollect keeps the threshold when every reference of the roots is internal" {
	const arr = createArrayHeap();
	const obj = createStructHeap();
	const a = allocNode(obj);
	const b = allocNode(obj);
	linkObjects(arr, obj, a, b, "next");
	linkObjects(arr, obj, b, a, "next");
	orcRegisterCandidate(arr, obj, a);
	assert orcCollect(arr, obj, freeByCount(arr, obj)) == 2;
	assert arr.orcThreshold == 128;
}

test "orcUnregister swaps the last root into the freed slot and a freed cell stays out of the collection" {
	const arr = createArrayHeap();
	const obj = createStructHeap();
	const a = allocNode(obj);
	const b = allocNode(obj);
	const c = allocNode(obj);
	rcIncref(arr, obj, raiserObject(a));
	rcIncref(arr, obj, raiserObject(b));
	rcIncref(arr, obj, raiserObject(c));
	orcRegisterCandidate(arr, obj, a);
	orcRegisterCandidate(arr, obj, b);
	orcRegisterCandidate(arr, obj, c);
	orcUnregister(arr, obj, a);
	assert arr.orcRoots.length == 2;
	assert obj.objects[handleIndex(a)].color == 0;
	assert obj.objects[handleIndex(c)].color >> 2 == 1;
	orcUnregister(arr, obj, c);
	assert obj.objects[handleIndex(b)].color >> 2 == 1;
	assert orcCollect(arr, obj, freeByCount(arr, obj)) == 0;
	assert obj.objects[handleIndex(a)].rc == 1 && obj.objects[handleIndex(c)].rc == 1;
}

test "orcCollect frees a ring of object cells, clearing each slot before its destroy runs" {
	const types: RaiserClassType[] = [];
	const arr = createArrayHeap(types);
	const obj = createStructHeap(types);
	const ring = placeClassType(types, createClassType("Ring", -1, [], ["next"], [RaiserRegClass.Ref]));
	ring.cyclic[0] = true;
	const a = objectCellNew(arr.mem, ring, 1);
	const b = objectCellNew(arr.mem, ring, 1);
	objectCellSetSlot(objectCellType(types, a), a, 0, objectCellHandle(b));
	objectCellSetSlot(objectCellType(types, b), b, 0, objectCellHandle(a));
	orcRegisterCandidate(arr, obj, objectCellHandle(a));
	const calls: int64[] = [];
	const destroy: OrcDestroy = (h: int64): void => {
		assert objectCellSlot(objectCellType(types, seqCellOf(h)), seqCellOf(h), 0) == 0;
		calls.push(h);
		rcDecrefHandle(arr, obj, h);
	};
	assert orcCollect(arr, obj, destroy) == 2;
	assert calls.length == 2 && liveCellBlocks(arr.mem).length == 0;
}

test "orcCollect keeps an object cell ring that an outside holder still counts" {
	const types: RaiserClassType[] = [];
	const arr = createArrayHeap(types);
	const obj = createStructHeap(types);
	const ring = placeClassType(types, createClassType("Ring", -1, [], ["next"], [RaiserRegClass.Ref]));
	ring.cyclic[0] = true;
	const a = objectCellNew(arr.mem, ring, 2);
	const b = objectCellNew(arr.mem, ring, 1);
	objectCellSetSlot(objectCellType(types, a), a, 0, objectCellHandle(b));
	objectCellSetSlot(objectCellType(types, b), b, 0, objectCellHandle(a));
	orcRegisterCandidate(arr, obj, objectCellHandle(a));
	assert orcCollect(arr, obj, (h: int64): void => { assert false; }) == 0;
	assert liveCellBlocks(arr.mem).length == 2 && objectCellSlot(objectCellType(types, a), a, 0) == objectCellHandle(b);
}

function futureRing(arr: RaiserArrayHeap, held: int64[], cleared: int64[], count: int32): int64[] {
	const counts = createFutureCounts();
	arr.futures = counts;
	const handles: int64[] = [];
	for (let i = 0; i < count; i += 1) {
		handles.push(futureHandle(i, 0));
		counts.rc.push(1);
		counts.gen.push(0);
		counts.color.push(0);
	}
	for (let i = 0; i < count; i += 1) held.push(handles[(i + 1) % count]);
	counts.edges = {
		count: (h: int64): int32 => 1,
		at: (h: int64, index: int32): int64 => held[futureSlot(h)],
		clear: (h: int64, index: int32): void => { held[futureSlot(h)] = 0; cleared.push(h); },
	};
	return handles;
}

test "orcCollect frees a cycle of futures, clearing each edge before the destroy and resetting the count it releases" {
	const arr = createArrayHeap();
	const obj = createStructHeap();
	const held: int64[] = [];
	const cleared: int64[] = [];
	const f = futureRing(arr, held, cleared, 3);
	assert !orcRegisterCandidate(arr, obj, f[1]);
	assert arr.orcRoots.length == 1;
	const destroyed: int64[] = [];
	const counts = arr.futures as RaiserFutureCounts;
	assert orcCollect(arr, obj, (h: int64): void => {
		assert held[futureSlot(h)] == 0 && counts.rc[futureSlot(h)] == 1;
		destroyed.push(h);
	}) == 3;
	assert destroyed.length == 3 && cleared.length == 3 && arr.orcRoots.length == 0;
}

test "orcCollect keeps a future ring that an outside holder still counts" {
	const arr = createArrayHeap();
	const obj = createStructHeap();
	const held: int64[] = [];
	const cleared: int64[] = [];
	const f = futureRing(arr, held, cleared, 2);
	const counts = arr.futures as RaiserFutureCounts;
	counts.rc[0] = 2;
	orcRegisterCandidate(arr, obj, f[0]);
	assert orcCollect(arr, obj, (h: int64): void => { assert false; }) == 0;
	assert cleared.length == 0 && held[0] == f[1] && counts.rc[0] == 2 && counts.rc[1] == 1;
	assert orcField(arr, obj, f[0]) == 0 && arr.orcRoots.length == 0;
}

test "a future whose last count went is no candidate and leaves the roots before the collection reads it" {
	const arr = createArrayHeap();
	const obj = createStructHeap();
	const held: int64[] = [];
	const cleared: int64[] = [];
	const f = futureRing(arr, held, cleared, 2);
	const counts = arr.futures as RaiserFutureCounts;
	orcRegisterCandidate(arr, obj, f[0]);
	assert arr.orcRoots.length == 1;
	counts.rc[0] = 0;
	assert orcCollect(arr, obj, (h: int64): void => { assert false; }) == 0;
	assert arr.orcRoots.length == 0 && cleared.length == 0;
	assert !orcRegisterCandidate(arr, obj, f[0]);
	counts.gen[1] = 1;
	assert !orcRegisterCandidate(arr, obj, f[1]);
}
