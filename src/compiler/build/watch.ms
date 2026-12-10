import { watch, nextChanges, msIoRunOnce, FsWatch, FsChanges } from "std/fs/watch";
import { dirname, join } from "std/fs/path";

export interface InputWatch {
	watchers: FsWatch[];
	dirs: string[];
	armed: boolean[];
	files: HashSet<string>;
	whole: HashSet<string>;
	dirty: boolean;
	lastEvent: number;
}

const POLL_MS = 50;
const DEBOUNCE_SLICE_MS = 2;

export function newInputWatch(): InputWatch {
	return { watchers: [], dirs: [], armed: [], files: new HashSet<string>(), whole: new HashSet<string>(), dirty: false, lastEvent: 0 };
}

export function setInputs(w: InputWatch, files: string[], treeDirs: string[]): int32 {
	w.files = new HashSet<string>();
	w.whole = new HashSet<string>();
	const wanted: string[] = [];
	for (const file of files) {
		w.files.add(file);
		const dir = dirname(file);
		if (!wanted.includes(dir)) wanted.push(dir);
	}
	for (const dir of treeDirs) {
		w.whole.add(dir);
		if (!wanted.includes(dir)) wanted.push(dir);
	}
	for (const dir of wanted) {
		if (w.dirs.includes(dir)) continue;
		const opened = watch(dir, false);
		if (!opened.ok) throw new Error(`--watch cannot watch ${dir}: ${opened.error.message}`);
		w.watchers.push(opened.value);
		w.dirs.push(dir);
		w.armed.push(false);
	}
	return wanted.length;
}

function arm(w: InputWatch): void {
	for (let i = 0; i < w.watchers.length; i += 1) {
		if (w.armed[i]) continue;
		w.armed[i] = true;
		const watcher = w.watchers[i];
		nextChanges(watcher).then((changes: FsChanges): void => {
			const at = w.watchers.indexOf(watcher);
			if (at < 0) return;
			w.lastEvent = performance.now();
			w.armed[at] = false;
			if (changes.ended) {
				w.watchers.splice(at, 1);
				w.dirs.splice(at, 1);
				w.armed.splice(at, 1);
				w.dirty = true;
				return;
			}
			if (changes.rescan) w.dirty = true;
			if (changes.paths.length > 0 && w.whole.has(watcher.root)) w.dirty = true;
			for (const path of changes.paths) {
				if (w.files.has(join(watcher.root, path))) w.dirty = true;
			}
		});
	}
}

function pump(w: InputWatch, timeoutMs: int32): void {
	arm(w);
	msIoRunOnce(timeoutMs);
}

export function awaitChange(w: InputWatch, debounceMs: int32): void {
	while (!w.dirty) pump(w, POLL_MS);
	w.lastEvent = performance.now();
	while (performance.now() - w.lastEvent < debounceMs) pump(w, DEBOUNCE_SLICE_MS);
	w.dirty = false;
}

export function settle(w: InputWatch): void {
	pump(w, 0);
}
