// The routines only compiled code calls to check a future's error, test its state and box or unbox a value that
// crosses a spawn are std/core/promise/future.cms: each calling module gets its own static inline copy, and
// runtime/promise/future.h defines none of them. It also defines none of the macro and the four single-definition
// names that no code called. The running consumers are corpus `423-awaitInExpression`, `922-asyncAwaitJoins`,
// `745-spawnStringStoredAwait` and `410-awaitStructSpawnStored`.

import { builtModuleC } from "../helpers";
import { cwd } from "std/process";
import { readFile } from "std/fs";

const MOVED = [
	"msFutureCheckErr", "msFutureFinished", "msBoxDouble", "msBoxInt32", "msBoxInt64", "msBoxBool",
	"msUnboxDouble", "msUnboxInt32", "msUnboxInt64", "msUnboxBool",
];
const GONE = ["msFutureReadT", "msFutureCreateUntyped", "msFutureFailed", "msFutureCancelled", "msFutureDestroy"];
const SUFFIX = "__SstdZcoreZpromiseZfutureOcms_u0";

const program = `async function dbl(n: number): Promise<number> { return n * 2; }
async function nothing(): Promise<void> { }
async function main(): Promise<void> {
	await nothing();
	console.log(await dbl(2));
}
function both(): void {
	const h = spawn(() => 2.5);
	const i = spawn((): int32 => 7);
	const b = spawn(() => true);
	const l = spawn((): int64 => 9);
	console.log(await h, await i, await b, await l);
}
const p = new Promise<number>((resolve) => { resolve(4); });
async function settle(): Promise<void> { console.log(await p); }
await main();
both();
await settle();`;

function codeLines(c: string): string[] {
	const out: string[] = [];
	for (const raw of c.split("\n")) {
		const line = raw.replace("\r", "").trim();
		if (line != "" && !line.startsWith("#line")) out.push(line);
	}
	return out;
}

function definesCopy(lines: string[], name: string): boolean {
	return lines.some((l: string): boolean => l.startsWith("static inline ") && l.contains(` ${name}${SUFFIX}(`) && l.endsWith(") {"));
}

function bodyOf(lines: string[], name: string): string {
	const start = lines.findIndex((l: string): boolean => l.startsWith("static inline ") && l.contains(` ${name}${SUFFIX}(`) && l.endsWith(") {"));
	if (start < 0) return "";
	let end = start + 1;
	while (end < lines.length && !lines[end].startsWith("static ") && !lines[end].startsWith("MS_LIB_")) end++;
	return lines.slice(start + 1, end).join("\n");
}

function built(flags: string[]): string[] {
	const c = builtModuleC("futureCallsAreStd", "calls", program, flags);
	return c.startsWith("error:") ? [c] : codeLines(c);
}

function copiesHeld(lines: string[]): string {
	for (const name of MOVED) {
		if (!definesCopy(lines, name)) return `${name} has no std copy in the module`;
		if (lines.some((l: string): boolean => l.contains(`${name}(`))) return `the module calls ${name} by the name a header defined`;
	}
	return "";
}

test "C: a module that awaits and spawns holds an inline copy of each future check, state test and box routine" {
	const lines = built([]);
	assert lines.length > 1, lines.join("\n");
	const failure = copiesHeld(lines);
	assert failure == "", failure;
}

test "C: a box carries the value itself, and only the bool box turns its value into 0 or 1" {
	const lines = built([]);
	assert lines.length > 1, lines.join("\n");
	const int32Box = bodyOf(lines, "msBoxInt32");
	assert int32Box.contains("return ((void*)((int64_t)v_p0));"), int32Box;
	const int64Box = bodyOf(lines, "msBoxInt64");
	assert int64Box.contains("return ((void*)v_p0);"), int64Box;
	const doubleBox = bodyOf(lines, "msBoxDouble");
	assert doubleBox.contains("msFloat64Bits(v_p0)"), doubleBox;
	const boolBox = bodyOf(lines, "msBoxBool");
	assert boolBox.contains("= 1LL") && boolBox.contains("= 0LL"), boolBox;
}

test "C: the same holds in a danger build and for a wasm target" {
	for (const flags of [["--danger"], ["--os=wasm"]]) {
		const lines = built(flags);
		assert lines.length > 1, lines.join("\n");
		const failure = copiesHeld(lines);
		assert failure == "", `${flags[0]}: ${failure}`;
	}
}

test "C: the future header defines none of the moved routines and none of the names nothing called" {
	const kept = readFile(`${cwd()}/runtime/promise/future.h`);
	assert kept.ok, "runtime/promise/future.h";
	const text = kept.ok ? kept.value : "";
	for (const name of MOVED.concat(GONE)) assert !text.contains(`${name}(`), `${name} is still defined by runtime/promise/future.h`;
}
