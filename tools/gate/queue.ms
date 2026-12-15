import { ensureDir, readDirNames, readFile, remove, removeAll, rename, rmdir, writeFile } from "std/fs";

export const UNQUEUED = "a gate whose registry row is empty";

export type Alive = (pid: string) => boolean;

export interface Scan {
	refused: string;
	dead: string[];
	max: number;
	holders: number;
	first: string;
	ahead: number;
	behind: string;
	behindPid: string;
}

export interface Waiting {
	alive: Alive;
	pause: () => void;
	seconds: () => number;
	say: (line: string) => void;
}

interface Row {
	ticket: number;
	pid: string;
	name: string;
}

export function isPid(text: string): boolean {
	if (text == "") return false;
	for (let i = 0; i < text.length; i++) {
		const c = text.charCodeAt(i);
		if (c < 48 || c > 57) return false;
	}
	return true;
}

function unspaced(text: string): string {
	let from = 0;
	let to = text.length;
	while (from < to && text.charAt(from) == " ") from += 1;
	while (to > from && text.charAt(to - 1) == " ") to -= 1;
	return text.substring(from, to);
}

function rowCells(text: string): string[] {
	const end = text.indexOf("\n");
	if (end < 0) return [];
	let rest = unspaced(text.substring(0, end));
	const cells: string[] = [];
	while (cells.length < 2) {
		const cut = rest.indexOf(" ");
		if (cut < 0) return [];
		cells.push(rest.substring(0, cut));
		rest = unspaced(rest.substring(cut));
	}
	cells.push(rest);
	return cells;
}

function refuse(scan: Scan, why: string): Scan {
	scan.refused = why;
	return scan;
}

export function scanQueue(dir: string, names: string[], self: string, alive: Alive, read: (name: string) => string | null): Scan {
	const scan: Scan = { refused: "", dead: [], max: 0, holders: 0, first: "", ahead: 0, behind: "", behindPid: "" };
	const sorted = names.slice().sort();
	for (const name of sorted) {
		if (!name.startsWith(".w.") && !name.startsWith(".m.")) continue;
		const owner = name.substring(name.lastIndexOf(".") + 1);
		if (!isPid(owner) || !alive(owner)) scan.dead.push(name);
	}
	const rows: Row[] = [];
	for (const pid of sorted) {
		if (pid.startsWith(".")) continue;
		const path = `${dir}/${pid}`;
		if (!isPid(pid)) return refuse(scan, `gate queue: unexpected file ${path}`);
		if (!alive(pid)) {
			scan.dead.push(pid);
			continue;
		}
		const text = read(pid);
		if (text == null) continue;
		if (text == "") {
			scan.holders += 1;
			scan.behindPid = pid;
			scan.behind = UNQUEUED;
			continue;
		}
		const cells = rowCells(text);
		if (cells.length < 3 || !isPid(cells[0]) || (cells[1] != "wait" && cells[1] != "hold") || cells[2] == "") return refuse(scan, `gate queue: unparseable registry file ${path}`);
		const ticket = cells[0].parseFloat();
		const name = cells[2];
		if (ticket > scan.max) scan.max = ticket;
		if (cells[1] == "hold") {
			scan.holders += 1;
			scan.behindPid = pid;
			scan.behind = name;
		} else {
			rows.push({ ticket, pid, name });
		}
	}
	if (rows.length == 0) return scan;
	rows.sort((a: Row, b: Row): number => a.ticket != b.ticket ? a.ticket - b.ticket : a.pid.parseFloat() - b.pid.parseFloat());
	scan.first = rows[0].pid;
	const mine = rows.findIndex((row: Row): boolean => row.pid == self);
	scan.ahead = mine < 0 ? rows.length : mine;
	if (scan.holders == 0 && scan.ahead > 0) {
		scan.behindPid = rows[scan.ahead - 1].pid;
		scan.behind = rows[scan.ahead - 1].name;
	}
	return scan;
}

export function scanRegistry(dir: string, self: string, alive: Alive): Scan {
	const names = readDirNames(dir);
	const scan = scanQueue(dir, names.ok ? names.value : [], self, alive, (name: string): string | null => {
		const text = readFile(`${dir}/${name}`);
		return text.ok ? text.value : null;
	});
	for (const name of scan.dead) removeAll(`${dir}/${name}`);
	return scan;
}

export function liveGates(dir: string, self: string, alive: Alive): Result<number, string> {
	const scan = scanRegistry(dir, self, alive);
	if (scan.refused != "") return Result.err(scan.refused);
	return Result.ok(Math.max(1, scan.holders));
}

export function writeRow(dir: string, self: string, ticket: number, state: string, tree: string): boolean {
	const fresh = `${dir}/.w.${self}`;
	return writeFile(fresh, `${ticket} ${state} ${tree}\n`).ok && rename(fresh, `${dir}/${self}`).ok;
}

export function lockQueue(dir: string, self: string, alive: Alive): Result<boolean, string> {
	const mine = `${dir}/.m.${self}`;
	const lock = `${dir}/.lock`;
	for (let attempt = 0; attempt < 2; attempt++) {
		removeAll(mine);
		if (!ensureDir(`${mine}/${self}`).ok) return Result.err(`gate queue: cannot create ${mine}`);
		if (rename(mine, lock).ok) return Result.ok(true);
		removeAll(mine);
		const held = readDirNames(lock);
		for (const owner of held.ok ? held.value.sort() : []) {
			if (!isPid(owner)) return Result.err(`gate queue: unexpected entry ${lock}/${owner}`);
			if (alive(owner)) return Result.ok(false);
			rmdir(`${lock}/${owner}`);
		}
		rmdir(lock);
	}
	return Result.ok(false);
}

export function acquire(dir: string, self: string, tree: string, w: Waiting): Result<number, string> {
	const began = w.seconds();
	let shown: number = -60;
	if (!ensureDir(dir).ok) return Result.err(`cannot create ${dir}`);
	const before = scanRegistry(dir, self, w.alive);
	if (before.refused != "") return Result.err(before.refused);
	const ticket = before.max + 1;
	const unwritten = `gate queue: cannot write ${dir}/${self}`;
	if (!writeRow(dir, self, ticket, "wait", tree)) return Result.err(unwritten);
	while (true) {
		const scan = scanRegistry(dir, self, w.alive);
		if (scan.refused != "") return Result.err(scan.refused);
		if (scan.holders == 0 && scan.first == self) {
			const locked = lockQueue(dir, self, w.alive);
			if (!locked.ok) return Result.err(locked.error);
			if (locked.value) {
				if (!writeRow(dir, self, ticket, "hold", tree)) return Result.err(unwritten);
				break;
			}
		}
		if (w.seconds() - began - shown >= 60) {
			shown = w.seconds() - began;
			w.say(`gate: queued behind ${scan.behind != "" ? scan.behind : "another gate"} (pid ${scan.behindPid != "" ? scan.behindPid : "?"}), ${scan.ahead} waiting ahead, ${shown}s`);
		}
		w.pause();
	}
	const waited = w.seconds() - began;
	if (shown >= 0) w.say(`gate: left the queue after ${waited}s`);
	return Result.ok(waited);
}

export function release(dir: string, self: string): void {
	remove(`${dir}/${self}`);
	if (rmdir(`${dir}/.lock/${self}`).ok) rmdir(`${dir}/.lock`);
}
