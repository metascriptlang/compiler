import { exists, readFile, ensureDir, mkdirExclusive, removeAll, rename } from "std/fs";
import { IoErrorKind } from "std/io/errors";
import { join } from "std/fs/path";
import { hashContent } from "../../utils/contentHash";
import { globalCacheRoot } from "../../utils/cachePaths";
import { markUsed, nowSeconds, collectStaleFlatEntries, collectStaleTrees, keepFresh } from "../../utils/stampDirs";
import { atomicWriteFile } from "../io";
import { tmpDir } from "../../utils/path";
import { tryLockStep } from "./stepLock";

export function stepStoreRoot(): string {
	const root = globalCacheRoot();
	return root == "" ? "" : join(root, "build");
}

function manifestOf(store: string, key: string): string {
	return `${store}/m/${hashContent(key)}.m`;
}

// The lock a builder holds on a key from its lookup to its publish, or -1 while another builder holds it. It lives
// beside the key's manifest and goes with it when the key is unused for a week; a lock dropped while contended only
// lets two builders run the step at once, which storePublish already settles.
export function claimStepKey(store: string, key: string): int32 {
	ensureDir(`${store}/m`);
	return tryLockStep(`${store}/m/${hashContent(key)}.l`);
}

const MANIFEST_ENTRIES = 16;

function manifestEntries(manifest: string): string[][] {
	const entries: string[][] = [];
	for (const line of (exists(manifest) ? (try readFile(manifest) catch "") : "").split("\n")) {
		if (line == "") continue;
		if (line.includes("\t") && entries.length > 0) entries[entries.length - 1].push(line);
		else entries.push([line]);
	}
	return entries;
}

export function storedOutput(store: string, key: string, hashOf: ((path: string) => string) | null = null): string {
	const manifest = manifestOf(store, key);
	const current = new HashMap<string, string>();
	for (const entry of manifestEntries(manifest)) {
		let same = true;
		for (let i = 1; same && i < entry.length; i += 1) {
			const tab = entry[i].indexOf("\t", 0);
			const path = entry[i].slice(0, tab);
			if (hashOf != null && !current.has(path)) current.set(path, hashOf(path));
			same = hashOf != null && current.get(path) == entry[i].slice(tab + 1, entry[i].length);
		}
		const out = `${store}/o/${entry[0]}`;
		if (!same || !exists(out)) continue;
		const now = nowSeconds();
		markUsed(manifest, now);
		markUsed(`${out}.u`, now);
		return out;
	}
	return "";
}

const SCRATCH_CLAIM_TRIES = 10000;

export function storeScratch(store: string, key: string, stamp: float64 = performance.now()): string {
	ensureDir(`${store}/tmp`);
	let at = stamp;
	for (let i = 0; i < SCRATCH_CLAIM_TRIES; i += 1) {
		const scratch = `${store}/tmp/${hashContent(`${key}${at}`)}`;
		const claimed = mkdirExclusive(scratch);
		if (claimed.ok) return scratch;
		if (claimed.error.kind != IoErrorKind.AlreadyExists) break;
		at = performance.now();
	}
	throw new Error(`cannot create a scratch directory in ${store}/tmp`);
}

export function storeKeepScratch(scratch: string): void {
	keepFresh(scratch, nowSeconds());
}

export function storePublish(store: string, key: string, scratch: string, digest: string, found: string[] = []): string {
	const placed = `${store}/o/${digest}`;
	ensureDir(`${store}/o`);
	if (exists(placed)) removeAll(scratch);
	else if (!rename(scratch, placed).ok) {
		removeAll(scratch);
		if (!exists(placed)) return "";
	}
	atomicWriteFile(`${placed}.u`, "u");
	ensureDir(`${store}/m`);
	const manifest = manifestOf(store, key);
	const inputs = found.join("\n");
	const kept: string[] = [found.length == 0 ? digest : `${digest}\n${inputs}`];
	if (found.length > 0) {
		for (const entry of manifestEntries(manifest)) {
			if (kept.length < MANIFEST_ENTRIES && entry.length > 1 && entry.slice(1, entry.length).join("\n") != inputs) kept.push(entry.join("\n"));
		}
	}
	atomicWriteFile(manifest, `${kept.join("\n")}\n`);
	return placed;
}

export function storeQueries(store: string): string {
	return `${store}/q`;
}

export function collectStepStore(store: string): void {
	const now = nowSeconds();
	collectStaleFlatEntries(`${store}/m`, now, [".m", ".l"]);
	collectStaleFlatEntries(storeQueries(store), now, [".q"]);
	collectStaleFlatEntries(`${storeQueries(store)}/presence`, now, [".qs"]);
	collectStaleTrees(`${store}/o`, `${store}/tmp`, now);
}

test "two builders of one key at one clock reading get their own scratch directory" {
	const store = `${tmpDir()}/msc-store-scratch-${performance.now()}`;
	const a = storeScratch(store, "node", 7);
	const b = storeScratch(store, "node", 7);
	assert a == `${store}/tmp/${hashContent("node7")}`;
	assert b != a && exists(a) && exists(b);
	removeAll(store);
}
