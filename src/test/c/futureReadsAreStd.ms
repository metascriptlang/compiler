// The routines only compiled code calls on a future (the typed reads, the takes, the copy-read addresses, the owner test,
// the trace marks and the unread drop) are std/core/promise/future.cms: each calling module gets its own static inline
// copy, and runtime/promise/future.h and runtime/core/system.h define none of them. The running consumers are corpus
// `awaitPromiseTwice`, `awaitedHeapValueBindsOnce`, `745-spawnStringStoredAwait` and `410-awaitStructSpawnStored`.

import { builtModuleC } from "../helpers";
import { cwd } from "std/process";
import { readFile } from "std/fs";

const RAISING = ["msFutureRead", "msFutureReadDouble", "msFutureReadInt32", "msFutureReadInt64", "msFutureReadBool", "msFutureReadString"];
const ASSERTING_UNTESTED = ["msFutureValueAt", "msFutureBoxAt"];
const PLAIN = ["msFutureOwnsValue", "msFutureValueTracedAsRef", "msFutureValueTracedAsClosure", "msFutureDropUnread", "msFutureTakeRaw"];
const MOVED = RAISING.concat(ASSERTING_UNTESTED).concat(PLAIN);
const KEPT = ["msFutureSetValueDrop", "msFutureTraceRefValue", "msFutureTraceClosureValue"];
const SUFFIX = "__SstdZcoreZpromiseZfutureOcms_u0";

const program = `struct P { x: int32; y: int32; }
class Node { next: Node | null = null; v: int32 = 3; }
async function num(n: int32): Promise<int32> { return n + 1; }
async function dbl(n: number): Promise<number> { return n * 2; }
async function str(s: string): Promise<string> { return s + "!"; }
async function flag(b: boolean): Promise<boolean> { return !b; }
async function big(n: int64): Promise<int64> { return n; }
async function st(n: int32): Promise<P> { return { x: n, y: n }; }
async function node(): Promise<Node> { return new Node(); }
async function fn(n: int32): Promise<() => int32> { return () => n; }
async function main(): Promise<void> {
	const p = str("a");
	const a = await p;
	const b = await p;
	const h = spawn(() => "x" + "y");
	const q = st(1);
	const s1 = await q;
	const s2 = await q;
	const f = await fn(2);
	console.log(await num(1), await dbl(2), a, b, await flag(true), await big(5), s1.x + s2.y, (await node()).v, await h, f());
}
await main();`;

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

function isCallOf(line: string, name: string): boolean {
	return line.contains(`${name}${SUFFIX}(`) && !line.startsWith("static ");
}

function built(flags: string[]): string[] {
	const c = builtModuleC("futureReadsAreStd", "reads", program, flags);
	return c.startsWith("error:") ? [c] : codeLines(c);
}

function copiesHeld(lines: string[]): string {
	for (const name of MOVED) {
		if (!definesCopy(lines, name)) return `${name} has no std copy in the module`;
		if (lines.some((l: string): boolean => l.contains(`${name}(`))) return `the module calls ${name} by the name a header defined`;
	}
	return "";
}

function futuresPassedAsPointers(lines: string[]): string {
	for (const line of lines) {
		for (const name of MOVED) {
			if (isCallOf(line, name) && line.contains(`${name}${SUFFIX}((&`)) return `${name} is passed an address\n${line}`;
		}
	}
	return "";
}

function flagTestedAfterRaisingReadsOnly(lines: string[]): string {
	let raising = 0;
	let silent = 0;
	for (let i = 0; i + 1 < lines.length; i++) {
		const tested = lines[i + 1].startsWith("if (MS_UNLIKELY(msErr))");
		for (const name of RAISING) {
			if (!isCallOf(lines[i], name)) continue;
			raising += 1;
			if (!tested) return `no error-flag test follows ${name}\n${lines[i]}\n${lines[i + 1]}`;
		}
		for (const name of ASSERTING_UNTESTED.concat(PLAIN)) {
			if (!isCallOf(lines[i], name)) continue;
			silent += 1;
			if (tested) return `an error-flag test follows ${name}, which its C declaration never had\n${lines[i]}\n${lines[i + 1]}`;
		}
	}
	return raising >= RAISING.length && silent >= PLAIN.length ? "" : `calls found: ${raising} raising, ${silent} silent`;
}

function copiesKeepAssertAndRaise(lines: string[]): string {
	for (const name of RAISING.concat(ASSERTING_UNTESTED)) {
		const body = bodyOf(lines, name);
		if (!body.contains("assert(atomic_load_explicit(") || !body.contains("finished)), memory_order_acquire));")) return `${name} lost the C assert\n${body}`;
		if (!body.contains("msFutureRaiseFrom(")) return `${name} no longer raises the future's failure\n${body}`;
		if (body.contains("MS_UNLIKELY(msErr)") != RAISING.includes(name)) return `${name} tests the error flag after its raise differently\n${body}`;
	}
	for (const name of PLAIN) {
		const body = bodyOf(lines, name);
		if (body == "" || body.contains("assert(") || body.contains("msFutureRaiseFrom(") || body.contains("msErr")) return `${name}\n${body}`;
	}
	return "";
}

test "C: an awaiting module holds an inline copy of every future routine and calls no header name" {
	const lines = built([]);
	assert lines.length > 1, lines.join("\n");
	const failure = copiesHeld(lines);
	assert failure == "", failure;
}

test "C: a future reaches a std routine as its pointer, not as the address of the variable holding it" {
	const lines = built([]);
	assert lines.length > 1, lines.join("\n");
	const failure = futuresPassedAsPointers(lines);
	assert failure == "", failure;
}

test "C: the caller tests the error flag after a read that raises and after no other future routine" {
	const lines = built([]);
	assert lines.length > 1, lines.join("\n");
	const failure = flagTestedAfterRaisingReadsOnly(lines);
	assert failure == "", failure;
}

test "C: a reading copy keeps the C assert on finished and the raise, a take or a mark has neither" {
	const lines = built([]);
	assert lines.length > 1, lines.join("\n");
	const failure = copiesKeepAssertAndRaise(lines);
	assert failure == "", failure;
}

test "C: the same four hold in a danger build and for a wasm target" {
	for (const flags of [["--danger"], ["--os=wasm"]]) {
		const lines = built(flags);
		assert lines.length > 1, lines.join("\n");
		for (const failure of [copiesHeld(lines), futuresPassedAsPointers(lines), flagTestedAfterRaisingReadsOnly(lines), copiesKeepAssertAndRaise(lines)]) {
			assert failure == "", `${flags[0]}: ${failure}`;
		}
	}
}

function definesInline(text: string, name: string): boolean {
	for (const raw of text.split("\n")) {
		const line = raw.replace("\r", "");
		if (line.startsWith("static inline ") && line.contains(` ${name}(`) && line.endsWith(") {")) return true;
	}
	return false;
}

test "C: the kept headers define none of the moved routines and keep the three the kept C names" {
	let text = "";
	for (const header of ["runtime/promise/future.h", "runtime/core/system.h", "runtime/promise/combinator.h"]) {
		const kept = readFile(`${cwd()}/${header}`);
		assert kept.ok, header;
		text += kept.ok ? kept.value : "";
	}
	for (const name of MOVED) assert !definesInline(text, name), `${name} is still defined by a runtime header`;
	for (const name of KEPT) assert definesInline(text, name), `${name} is gone from runtime/promise/future.h`;
	assert text.contains("msFutureSetValueDrop((msFuture*)out, drop);"), "the kept combinator C no longer sets the value drop through the kept C routine";
}
