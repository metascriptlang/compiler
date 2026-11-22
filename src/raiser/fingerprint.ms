// The runtime fingerprint a saved Raiser program records: a hash, taken when this module compiles, of the sources a loader links.

import { readFile as readAtCompile, expansionFile, define } from "std/meta";
import { readFile } from "std/fs";
import { hashFarm } from "std/core/struct";

// The roots of the load-only closure: the load entry, the reader, and the VM it hands the program to.
export const LOAD_ONLY_ROOTS: string[] = ["embed/load.ms", "raiser/artifact.ms", "raiser/vm.ms", "raiser/context.ms"];

function normalized(path: string): string {
	const out: string[] = [];
	for (const part of path.split("/")) {
		if (part == ".." && out.length > 0 && out[out.length - 1] != "..") out.pop();
		else if (part != "." && part != "") out.push(part);
	}
	return (path.startsWith("/") ? "/" : "") + out.join("/");
}

function sourceAt(root: string, path: string): string {
	const read = readFile(`${root}/${path}`);
	return read.ok ? read.value : NO_SOURCE;
}

function sourceAtCompile(root: string, path: string): string {
	try {
		return readAtCompile(`${root}/${path}`);
	} catch (e) {
		return NO_SOURCE;
	}
}

const NO_SOURCE = "\u0000";
// A native loader compiles a module's C variant when it has one.
const SUFFIXES: string[] = [".cms", ".ms", "/index.cms", "/index.ms", ""];

function importedBase(dir: string, spec: string): string {
	return spec.startsWith("std/") ? spec : spec.startsWith(".") ? normalized(`${dir}/${spec}`) : "";
}

function importsOf(text: string): string[] {
	const out: string[] = [];
	for (const marker of ["from \"", "import \""]) {
		let at = text.indexOf(marker);
		while (at >= 0) {
			const start = at + marker.length;
			const end = text.indexOf("\"", start);
			if (end > start) out.push(text.substring(start, end));
			at = text.indexOf(marker, start);
		}
	}
	return out;
}

// Every source file the roots reach through their imports, as paths relative to `root`, sorted.
export function loadOnlyClosure(root: string): string[] {
	const seen: string[] = [];
	const pending: string[] = [];
	for (const r of LOAD_ONLY_ROOTS) pending.push(`src/${r}`);
	while (pending.length > 0) {
		const path = pending.pop()!;
		if (!seen.includes(path)) {
			seen.push(path);
			for (const spec of importsOf(sourceAt(root, path))) {
				const base = importedBase(path.substring(0, path.lastIndexOf("/")), spec);
				let found = "";
				for (const suffix of base != "" ? SUFFIXES : []) {
					if (found == "" && sourceAt(root, base + suffix) != NO_SOURCE) found = base + suffix;
				}
				if (found != "" && !seen.includes(found)) pending.push(found);
			}
		}
	}
	seen.sort();
	return seen;
}

// The same walk through the compile-time VM, which alone reads files while this module compiles.
function loadOnlyClosureAtCompile(root: string): string[] {
	const seen: string[] = [];
	const pending: string[] = [];
	for (const r of LOAD_ONLY_ROOTS) pending.push(`src/${r}`);
	while (pending.length > 0) {
		const path = pending.pop()!;
		if (!seen.includes(path)) {
			seen.push(path);
			for (const spec of importsOf(sourceAtCompile(root, path))) {
				const base = importedBase(path.substring(0, path.lastIndexOf("/")), spec);
				let found = "";
				for (const suffix of base != "" ? SUFFIXES : []) {
					if (found == "" && sourceAtCompile(root, base + suffix) != NO_SOURCE) found = base + suffix;
				}
				if (found != "" && !seen.includes(found)) pending.push(found);
			}
		}
	}
	seen.sort();
	return seen;
}

function hex(v: int64): string {
	const digits = "0123456789abcdef";
	let out = "";
	for (let shift: int64 = 60; shift >= 0; shift -= 4) out += digits.charAt(((v >> shift) & 15) as int32);
	return out;
}

export function closureFingerprint(root: string): string {
	let joined = "";
	for (const path of loadOnlyClosure(root)) joined += `${path}:${hex(hashFarm(sourceAt(root, path)))}\n`;
	return hex(hashFarm(joined));
}

function fingerprintAtCompile(): string {
	const self = expansionFile();
	const root = self.substring(0, self.lastIndexOf("/src/raiser/"));
	let joined = "";
	for (const path of loadOnlyClosureAtCompile(root)) joined += `${path}:${hex(hashFarm(sourceAtCompile(root, path)))}\n`;
	return hex(hashFarm(joined));
}

export const RAISER_RUNTIME_FINGERPRINT: string = @comptime { return fingerprintAtCompile(); };

// The OS this runtime was compiled for, which a saved program must have been compiled for.
export const RAISER_RUNTIME_OS: string = @comptime { return define("os"); };
