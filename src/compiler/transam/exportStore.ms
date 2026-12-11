import { ExportedSymInfo } from "../../checker/context";

export class TaExportStore {
	previous: HashMap<string, ExportedSymInfo[]>;
	implTexts: HashMap<int32, string>;
	implSources: HashMap<int32, string>;
	implSeen: HashMap<int32, int32>;
	implChangedAt: HashMap<int32, int32>;
	collectedAt: HashMap<int32, int32>;
	placeholders: HashSet<int32>;
	clock: int32;
	collectedSeq: HashMap<int32, int32>;
	surfaceTexts: HashMap<int32, string>;
	surfaceAt: HashMap<int32, int32>;
	writtenAt: HashMap<int32, int32>;
	closure: HashMap<int32, TaClosureSurface>;
	closureRevision: int32;
	closureReads: int32;
	consumed: HashMap<int32, HashSet<int32>>;
	consumedFloor: HashMap<int32, int32>;
	walked: int32[];
	unsettled: boolean;
	settling: boolean;
}

export interface TaClosureSurface {
	known: int32;
	waitingForCollection: int32;
}

export function createExportStore(): TaExportStore {
	return {
		previous: new HashMap<string, ExportedSymInfo[]>(),
		implTexts: new HashMap<int32, string>(),
		implSources: new HashMap<int32, string>(),
		implSeen: new HashMap<int32, int32>(),
		implChangedAt: new HashMap<int32, int32>(),
		collectedAt: new HashMap<int32, int32>(),
		placeholders: new HashSet<int32>(),
		clock: 0,
		collectedSeq: new HashMap<int32, int32>(),
		surfaceTexts: new HashMap<int32, string>(),
		surfaceAt: new HashMap<int32, int32>(),
		writtenAt: new HashMap<int32, int32>(),
		closure: new HashMap<int32, TaClosureSurface>(),
		closureRevision: -1,
		closureReads: 0,
		consumed: new HashMap<int32, HashSet<int32>>(),
		consumedFloor: new HashMap<int32, int32>(),
		walked: [],
		unsettled: false,
		settling: false,
	};
}

export function keepPreviousExports(
	store: TaExportStore,
	path: string,
	symbols: ExportedSymInfo[],
): void {
	store.previous.set(path, symbols);
}

export function previousExports(
	store: TaExportStore,
	path: string,
): ExportedSymInfo[] | null {
	return store.previous.get(path) ?? null;
}

export function forgetPreviousExports(
	store: TaExportStore,
	path: string,
): void {
	store.previous.delete(path);
}

export function forgetCollected(store: TaExportStore, fileId: int32): void {
	noteEntryChanged(store, fileId);
	store.collectedAt.delete(fileId);
	store.collectedSeq.delete(fileId);
	store.placeholders.delete(fileId);
}

export function forgetAllCollected(store: TaExportStore): void {
	store.previous = new HashMap<string, ExportedSymInfo[]>();
	store.collectedAt = new HashMap<int32, int32>();
	store.collectedSeq = new HashMap<int32, int32>();
	store.placeholders = new HashSet<int32>();
}

export function markCollected(
	store: TaExportStore,
	fileId: int32,
	revision: int32,
	withPlaceholders: boolean,
): void {
	noteEntryChanged(store, fileId);
	store.collectedAt.set(fileId, revision);
	store.clock += 1;
	store.collectedSeq.set(fileId, store.clock);
	if (withPlaceholders) store.placeholders.add(fileId);
	else store.placeholders.delete(fileId);
}

export function holdsPlaceholders(
	store: TaExportStore,
	fileId: int32,
): boolean {
	return store.placeholders.has(fileId);
}

export function forgetPlaceholders(
	store: TaExportStore,
	fileId: int32,
): void {
	store.placeholders.delete(fileId);
}

export function placeholderHolders(store: TaExportStore): int32[] {
	const ids: int32[] = [];
	for (const id of store.placeholders) ids.push(id);
	return ids;
}

export function collectedSeqOf(store: TaExportStore, fileId: int32): int32 | null {
	return store.collectedSeq.get(fileId);
}

export function noteWritten(store: TaExportStore, fileId: int32): void {
	store.clock += 1;
	store.writtenAt.set(fileId, store.clock);
	store.closureRevision = -1;
}

export function recordSurfaceMoved(store: TaExportStore, fileId: int32, text: string): boolean {
	store.clock += 1;
	const before = store.surfaceTexts.get(fileId);
	const was = surfaceStampOf(store, fileId);
	const written = store.writtenAt.get(fileId);
	store.writtenAt.delete(fileId);
	if (before == null || before != text) {
		store.surfaceTexts.set(fileId, text);
		store.surfaceAt.set(fileId, before == null && written != null ? written : store.clock);
	}
	if (written != null || surfaceStampOf(store, fileId) != was) store.closureRevision = -1;
	return before != null && before != text;
}

export function noteEntryChanged(store: TaExportStore, fileId: int32): void {
	if (store.writtenAt.has(fileId)) store.closureRevision = -1;
}

export function surfaceStampOf(store: TaExportStore, fileId: int32): int32 {
	return store.writtenAt.get(fileId) ?? store.surfaceAt.get(fileId) ?? -1;
}

export function writtenSinceCollected(store: TaExportStore, fileId: int32): boolean {
	return store.writtenAt.has(fileId);
}

export function addConsumed(store: TaExportStore, owner: int32, read: int32): void {
	const held = store.consumed.get(owner);
	if (held != null) {
		held.add(read);
		return;
	}
	const reads = new HashSet<int32>();
	reads.add(read);
	store.consumed.set(owner, reads);
}

export function consumedOf(store: TaExportStore, fileId: int32): HashSet<int32> | null {
	return store.consumed.get(fileId);
}

export function consumedFloorOf(store: TaExportStore, fileId: int32): int32 {
	return store.consumedFloor.get(fileId) ?? -1;
}

export function clearConsumed(store: TaExportStore, fileId: int32, readsChangedAt: int32): void {
	if (readsChangedAt > consumedFloorOf(store, fileId)) store.consumedFloor.set(fileId, readsChangedAt);
	store.consumed.delete(fileId);
}

export function collectedAtOf(
	store: TaExportStore,
	fileId: int32,
): int32 | null {
	return store.collectedAt.get(fileId);
}

// The revision a module's implementation (its tree without comments and positions) changed at, while the file
// still has the text it had when this was last asked.
export function knownImplChangedAt(
	store: TaExportStore,
	fileId: int32,
	fileChangedAt: int32,
): int32 | null {
	const seen = store.implSeen.get(fileId);
	return seen != null && seen == fileChangedAt
		? store.implChangedAt.get(fileId)
		: null;
}

export function recordImpl(
	store: TaExportStore,
	fileId: int32,
	fileChangedAt: int32,
	text: string | null,
	revision: int32,
): int32 {
	const before = store.implTexts.get(fileId);
	const was = store.implChangedAt.get(fileId);
	store.implSeen.set(fileId, fileChangedAt);
	store.implSources.delete(fileId);
	if (text == null) {
		store.implTexts.delete(fileId);
		store.implChangedAt.set(fileId, revision);
		return revision;
	}
	store.implTexts.set(fileId, text);
	const at =
		before != null && was != null && before == text ? was : fileChangedAt;
	store.implChangedAt.set(fileId, at);
	return at;
}

// A module's first stamp is its file's revision whatever its tree, so it keeps the source it stands for and leaves the
// digest to the first ask that finds the file changed.
export function recordImplSource(
	store: TaExportStore,
	fileId: int32,
	fileChangedAt: int32,
	source: string,
): int32 {
	store.implSeen.set(fileId, fileChangedAt);
	store.implChangedAt.set(fileId, fileChangedAt);
	store.implSources.set(fileId, source);
	return fileChangedAt;
}

export function hasImplStamp(store: TaExportStore, fileId: int32): boolean {
	return store.implSeen.has(fileId);
}

export function undigestedImplSource(
	store: TaExportStore,
	fileId: int32,
): string | null {
	return store.implSources.get(fileId) ?? null;
}

export function settleImplText(
	store: TaExportStore,
	fileId: int32,
	text: string | null,
): void {
	store.implSources.delete(fileId);
	if (text != null) store.implTexts.set(fileId, text);
	else store.implTexts.delete(fileId);
}

export function closureSurfaceOf(
	store: TaExportStore,
	fileId: int32,
	revision: int32,
): TaClosureSurface | null {
	return store.closureRevision == revision ? store.closure.get(fileId) : null;
}

export function setClosureSurface(
	store: TaExportStore,
	fileId: int32,
	revision: int32,
	at: TaClosureSurface,
): void {
	if (store.closureRevision != revision) {
		store.closure = new HashMap<int32, TaClosureSurface>();
		store.closureRevision = revision;
	}
	store.closure.set(fileId, at);
}

test "an equal implementation text keeps its revision while the file is unchanged, a different one takes the revision its file was written at, none takes the current" {
	const store = createExportStore();
	assert knownImplChangedAt(store, 1, 3) == null;
	assert recordImpl(store, 1, 3, "a", 3) == 3;
	assert knownImplChangedAt(store, 1, 3) == 3;
	assert knownImplChangedAt(store, 1, 5) == null;
	assert recordImpl(store, 1, 5, "a", 5) == 3;
	assert recordImpl(store, 1, 6, "b", 6) == 6;
	assert recordImpl(store, 1, 7, null, 7) == 7;
	assert recordImpl(store, 1, 8, "b", 8) == 8;
	assert recordImpl(store, 2, 3, "a", 9) == 3;
}

test "a first stamp is its file's revision without a digest, and a digest settled later compares as one taken then" {
	const store = createExportStore();
	assert recordImplSource(store, 1, 3, "source") == 3;
	assert knownImplChangedAt(store, 1, 3) == 3;
	assert undigestedImplSource(store, 1) == "source";
	assert knownImplChangedAt(store, 1, 5) == null;
	settleImplText(store, 1, "a");
	assert recordImpl(store, 1, 5, "a", 5) == 3;
	assert undigestedImplSource(store, 1) == null;
	assert recordImpl(store, 1, 6, "b", 6) == 6;
}

test "a closure surface is valid for the revision it was set at, until a surface stamp moves or a written module gains an entry or a surface" {
	const store = createExportStore();
	assert closureSurfaceOf(store, 1, 4) == null;
	setClosureSurface(store, 1, 4, { known: 2, waitingForCollection: -1 });
	assert closureSurfaceOf(store, 1, 4)!.known == 2;
	assert closureSurfaceOf(store, 1, 5) == null;
	setClosureSurface(store, 2, 5, { known: 3, waitingForCollection: -1 });
	assert closureSurfaceOf(store, 1, 5) == null;
	recordSurfaceMoved(store, 7, "a");
	assert closureSurfaceOf(store, 2, 5) == null;
	noteWritten(store, 8);
	setClosureSurface(store, 2, 5, { known: 3, waitingForCollection: -1 });
	markCollected(store, 8, 5, true);
	assert closureSurfaceOf(store, 2, 5) == null, "a written module's entry appeared and the memo still classed it as waiting";
	setClosureSurface(store, 2, 5, { known: 3, waitingForCollection: -1 });
	recordSurfaceMoved(store, 8, "b");
	assert closureSurfaceOf(store, 2, 5) == null, "a written module's first surface kept its stamp and the memo still classed it as written";
	setClosureSurface(store, 2, 5, { known: 3, waitingForCollection: -1 });
	markCollected(store, 8, 5, false);
	assert closureSurfaceOf(store, 2, 5)!.known == 3;
}

test "a first surface takes the revision of its write, a later one moves only when the text differs, and a written module stands at its write until collected" {
	const store = createExportStore();
	assert surfaceStampOf(store, 1) == -1;
	noteWritten(store, 1);
	const written = surfaceStampOf(store, 1);
	assert written > 0 && writtenSinceCollected(store, 1);
	assert !recordSurfaceMoved(store, 1, "a");
	const first = surfaceStampOf(store, 1);
	assert first == written && !writtenSinceCollected(store, 1);
	noteWritten(store, 1);
	assert surfaceStampOf(store, 1) > first;
	assert !recordSurfaceMoved(store, 1, "a") && surfaceStampOf(store, 1) == first;
	assert recordSurfaceMoved(store, 1, "b") && surfaceStampOf(store, 1) > first;
	markCollected(store, 2, 3, false);
	assert collectedSeqOf(store, 2)! > surfaceStampOf(store, 1);
}

test "a module's consumed reads are kept until cleared, and the clear keeps the latest change they reached" {
	const store = createExportStore();
	assert consumedOf(store, 1) == null && consumedFloorOf(store, 1) == -1;
	addConsumed(store, 1, 2);
	addConsumed(store, 1, 3);
	addConsumed(store, 1, 2);
	assert consumedOf(store, 1)!.size == 2;
	clearConsumed(store, 1, 5);
	assert consumedOf(store, 1) == null && consumedFloorOf(store, 1) == 5;
	clearConsumed(store, 1, 4);
	assert consumedFloorOf(store, 1) == 5;
}

test "a collection that held placeholders is known until the module is collected without them or forgotten" {
	const store = createExportStore();
	markCollected(store, 1, 3, true);
	markCollected(store, 2, 3, true);
	assert holdsPlaceholders(store, 1) && placeholderHolders(store).length == 2;
	markCollected(store, 1, 3, false);
	assert !holdsPlaceholders(store, 1) && collectedAtOf(store, 1) == 3;
	forgetCollected(store, 2);
	assert placeholderHolders(store).length == 0;
	markCollected(store, 3, 4, true);
	forgetAllCollected(store);
	assert !holdsPlaceholders(store, 3);
}

test "previous exports are kept by path until forgotten" {
	const store = createExportStore();
	assert previousExports(store, "/a.ms") == null;
	keepPreviousExports(store, "/a.ms", []);
	assert previousExports(store, "/a.ms") != null;
	forgetPreviousExports(store, "/a.ms");
	assert previousExports(store, "/a.ms") == null;
}
