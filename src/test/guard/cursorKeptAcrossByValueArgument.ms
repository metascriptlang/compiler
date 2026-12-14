// A borrowed local passed to a by-value parameter stays a cursor when its type holds no ref or
// pointer: a for-of item or `const x = arr[i]` of a struct holding a Vec, handed to `alive(s)` or
// `s.aliveThis()`, is read in place with no Copy. A struct holding a class ref, a `ref` formal and
// a `sink` formal still take their copy or count. NIM-REF AN-1 (cursor inference: a non-var argument
// mutates its roots only when its type holds a ref or pointer).
//
// WHY A SUBPROCESS: the observable is the emitted C of each routine. The compiler under test is
// $MSC, else `./msc`; the C is read from `--emit=c`.
//
// RED PRE-FIX: viaPlainCall, viaMethod and constThenCall each called Sys's Copy once.
// RED PRE-FIX (type depth cap): viaDeep copied a struct nested ten levels deep, and treeSize and
// viaRecursive copied a struct holding a Vec of itself, because the walk answered "holds a ref" past
// eight levels instead of marking the types it had visited.
// GREEN POST-FIX: GUARD-OK.

import { execFileResult, cwd, exit, env } from "std/process";
import { writeFile, ensureDir, removeAll, exists, readDir, readFile } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : `${root}/msc`;
const dir = `${root}/out/guardCursorByValueArg`;
const program = `${root}/src/test/corpus/programs/cursorKeptAcrossByValueArgument.ms`;

let failed = 0;

function report(msg: string): void {
	console.log(`GUARD-FAIL ${msg}`);
	failed = failed + 1;
}

function emittedFile(cell: string): string {
	const where = `${cell}/out/debug`;
	if (!exists(where)) return "";
	for (const entry of readDir(where)) {
		if (entry == "mainOms.c" || entry.endsWith("ZmainOms.c")) return `${where}/${entry}`;
	}
	return "";
}

function body(lines: string[], name: string): string[] {
	const found: string[] = [];
	let inside = false;
	for (const line of lines) {
		if (!inside && line.startsWith("MS_LIB_PRIVATE ") && line.includes(` ${name}__`) && line.endsWith(") {")) inside = true;
		if (inside) found.push(line);
		if (inside && line == "}") break;
	}
	return found;
}

function count(lines: string[], needle: string): int32 {
	let n = 0;
	for (const line of lines) {
		if (line.includes(needle)) n += 1;
	}
	return n;
}

removeAll(dir);
ensureDir(dir);
const source = readFile(program);
if (!source.ok) {
	report(`cannot read ${program}`);
	exit(1);
}
writeFile(`${dir}/main.ms`, source.value);
const built = execFileResult(msc, ["build", "main.ms", "--emit=c", "--output=main.c"], dir);
if (built.exitCode != 0) {
	report(`--emit=c failed: ${built.output}${built.errorOutput}`);
	exit(1);
}
const file = emittedFile(dir);
const text = readFile(file);
if (!text.ok) {
	report("no emitted C module for the program");
	exit(1);
}
const lines = text.value.split("\n");

for (const name of ["viaPlainCall", "viaMethod", "constThenCall", "paramCall", "viaDeep", "treeSize", "viaRecursive"]) {
	const b = body(lines, name);
	if (b.length == 0) report(`no C body for ${name}`);
	else if (count(b, "Copy(") != 0) report(`${name} copies a by-value argument whose type holds no ref`);
}

for (const name of ["viaRef", "viaVar", "viaSink"]) {
	const b = body(lines, name);
	if (b.length == 0) report(`no C body for ${name}`);
	else if (count(b, "Copy(") + count(b, "msIncref") == 0) report(`${name} lost the copy or count its callee needs`);
}

if (failed != 0) exit(1);
console.log("GUARD-OK");
