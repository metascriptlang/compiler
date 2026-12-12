// Lookup is O(1): fileIndex gives the entries of one file, at most one per query kind.
//
// Arrays passed by pointer — bare T[] types.

import {
	TaQueryKey,
	TaQueryKind,
	TaQueryState,
	createQueryKey,
	queryKeysEqual,
} from "./revision";
import { TaCacheEntry, createCacheEntry } from "./query";

// ===== Cache Store =====

export class TaCacheStore {
	entries: TaCacheEntry[];
	fileIndex: HashMap<int32, TaCacheEntry[]>; // fileId → entries, for lookup
	hits: int32;
	misses: int32;
	recomputed: int32[];
	bound: int32;
	collected: int32;
	cloned: int32;
	reparsed: int32;
}

export function createCacheStore(): TaCacheStore {
	return {
		entries: [],
		fileIndex: new HashMap<int32, TaCacheEntry[]>(),
		hits: 0,
		misses: 0,
		recomputed: [],
		bound: 0,
		collected: 0,
		cloned: 0,
		reparsed: 0,
	};
}

// ===== Lookup =====

function findEntry(cache: TaCacheStore, key: TaQueryKey): TaCacheEntry | null {
	const indexed = cache.fileIndex.get(key.fileId);
	if (indexed != null) {
		for (const entry of indexed) {
			if (entry.key.queryKind == key.queryKind) {
				return entry;
			}
		}
	}
	return null;
}

export function cacheContains(cache: TaCacheStore, key: TaQueryKey): boolean {
	return findEntry(cache, key) != null;
}

function positionOf(list: TaCacheEntry[], entry: TaCacheEntry): int32 {
	for (let i = 0; i < list.length; i++) {
		if (list[i] == entry) {
			return i;
		}
	}
	throw new Error("internal: cache entry is not in its list");
}

export function cacheGet(
	cache: TaCacheStore,
	key: TaQueryKey,
): TaCacheEntry | null {
	return findEntry(cache, key);
}

// ===== Insert / Update =====

function removeFromFileIndex(cache: TaCacheStore, entry: TaCacheEntry): void {
	const fid = entry.key.fileId;
	const indexed = cache.fileIndex.get(fid);
	if (indexed == null) {
		return;
	}
	const at = positionOf(indexed, entry);
	for (let i = at; i < indexed.length - 1; i++) {
		indexed[i] = indexed[i + 1];
	}
	indexed.pop();
	if (indexed.length == 0) {
		cache.fileIndex.delete(fid);
	}
}

function removeAt(cache: TaCacheStore, idx: int32): void {
	removeFromFileIndex(cache, cache.entries[idx]);
	for (let i = idx; i < cache.entries.length - 1; i++) {
		cache.entries[i] = cache.entries[i + 1];
	}
	cache.entries.pop();
}

export function cachePut(cache: TaCacheStore, entry: TaCacheEntry): void {
	const old = findEntry(cache, entry.key);
	if (old != null) {
		cache.entries[positionOf(cache.entries, old)] = entry;
		const sameFile = cache.fileIndex.get(entry.key.fileId);
		if (sameFile != null) {
			sameFile[positionOf(sameFile, old)] = entry;
		}
		return;
	}
	cache.entries.push(entry);
	const indexed = cache.fileIndex.get(entry.key.fileId);
	if (indexed != null) {
		indexed.push(entry);
	} else {
		cache.fileIndex.set(entry.key.fileId, [entry]);
	}
}

// ===== Remove =====

export function cacheRemove(cache: TaCacheStore, key: TaQueryKey): boolean {
	const entry = findEntry(cache, key);
	if (entry == null) {
		return false;
	}
	removeAt(cache, positionOf(cache.entries, entry));
	return true;
}

export function cacheInvalidateReaders(cache: TaCacheStore, key: TaQueryKey): void {
	const pending: TaQueryKey[] = [key];
	while (pending.length > 0) {
		const changed = pending.pop()!;
		for (let i = cache.entries.length - 1; i >= 0; i -= 1) {
			const entry = cache.entries[i];
			let reads = false;
			for (const dep of entry.dependencies) {
				if (queryKeysEqual(dep, changed)) {
					reads = true;
					break;
				}
			}
			if (!reads) continue;
			pending.push(entry.key);
			cacheRemove(cache, entry.key);
		}
	}
}

// ===== Tests =====
test "create empty" {
	const cache = createCacheStore();
	assert cache.entries.length == 0;
}

test "put and get" {
	const cache = createCacheStore();
	const key = createQueryKey(TaQueryKind.Parse, 0);
	const entry = createCacheEntry(key);
	entry.state = TaQueryState.Green;
	cachePut(cache, entry);
	const got = cacheGet(cache, key);
	assert got != null;
	assert got.state == TaQueryState.Green;
}

test "get miss returns null" {
	const cache = createCacheStore();
	const key = createQueryKey(TaQueryKind.Parse, 99);
	const got = cacheGet(cache, key);
	assert got == null;
}

test "contains true/false" {
	const cache = createCacheStore();
	const key = createQueryKey(TaQueryKind.Parse, 0);
	assert !cacheContains(cache, key);
	const entry = createCacheEntry(key);
	cachePut(cache, entry);
	assert cacheContains(cache, key);
}

test "a put keeps every record put before it" {
	const cache = createCacheStore();
	for (let fileId = 0; fileId < 2000; fileId++) {
		cachePut(cache, createCacheEntry(createQueryKey(TaQueryKind.Parse, fileId)));
	}
	assert cache.entries.length == 2000;
	assert cacheContains(cache, createQueryKey(TaQueryKind.Parse, 0));
	assert cacheContains(cache, createQueryKey(TaQueryKind.Parse, 1999));
}

test "put existing key updates in place" {
	const cache = createCacheStore();
	const key = createQueryKey(TaQueryKind.Parse, 1);
	const e1 = createCacheEntry(key);
	e1.changedAt = 100;
	cachePut(cache, e1);
	const e2 = createCacheEntry(key);
	e2.changedAt = 200;
	cachePut(cache, e2);
	assert cache.entries.length == 1;
	const got = cacheGet(cache, key);
	assert got.changedAt == 200;
}

test "remove existing" {
	const cache = createCacheStore();
	const key = createQueryKey(TaQueryKind.Parse, 1);
	const entry = createCacheEntry(key);
	cachePut(cache, entry);
	assert cacheRemove(cache, key);
	assert !cacheContains(cache, key);
}

test "remove nonexistent returns false" {
	const cache = createCacheStore();
	const key = createQueryKey(TaQueryKind.Parse, 99);
	assert !cacheRemove(cache, key);
}

test "get put remove address one entry per kind and file id" {
	const cache = createCacheStore();
	for (let fileId = 0; fileId < 5; fileId++) {
		cachePut(
			cache,
			createCacheEntry(createQueryKey(TaQueryKind.Parse, fileId)),
		);
		cachePut(
			cache,
			createCacheEntry(createQueryKey(TaQueryKind.TypeCheck, fileId)),
		);
	}
	assert cache.entries.length == 10;
	const parse3 = cacheGet(cache, createQueryKey(TaQueryKind.Parse, 3));
	assert parse3.key.queryKind == TaQueryKind.Parse && parse3.key.fileId == 3;
	assert cacheGet(cache, createQueryKey(TaQueryKind.Lower, 3)) == null;
	assert cacheGet(cache, createQueryKey(TaQueryKind.Parse, 50)) == null;
	assert cacheRemove(cache, createQueryKey(TaQueryKind.Parse, 3));
	assert cacheGet(cache, createQueryKey(TaQueryKind.Parse, 3)) == null;
	assert cacheGet(cache, createQueryKey(TaQueryKind.TypeCheck, 3)) != null;
	assert cache.entries.length == 9;
	assert !cacheRemove(cache, createQueryKey(TaQueryKind.Parse, 3));
	const replacement = createCacheEntry(
		createQueryKey(TaQueryKind.TypeCheck, 3),
	);
	cachePut(cache, replacement);
	assert cacheGet(cache, createQueryKey(TaQueryKind.TypeCheck, 3)) ==
		replacement;
	assert cache.entries.length == 9;
}
