// The group reads, the done-future set, the cancel check and the fused slot's result that only compiled code calls
// are std/core/promise/awaitGroup.cms: each calling module gets its own static inline copy, and
// runtime/promise/awaitGroup.h defines none of them. The running consumers are the await and spawn corpus programs
// (`spawnAwaitResults`, `asyncSpawnGroupLoopCompletes`, `422-spawnTimeoutWait`, `1026-spawnChildErrorReachesTheAwait`).

import { builtModuleC } from "../helpers";
import { cwd } from "std/process";
import { readFile } from "std/fs";

const MOVED = ["msAwaitGroupResult", "msAwaitGroupTimedOut", "msAwaitGroupSetDoneFut", "msSpawnCheckCancel", "msAwaitSlotResult"];
const SUFFIX = "__SstdZcoreZpromiseZawaitU47roupOcms_u0";

const program = `function leaf(i: int32): int32 { return i + 1; }
function groupSync(): int32 {
	const hs = [0, 1, 2, 3].map((x: int32) => spawn(() => leaf(x)));
	const rs = await Promise.all(hs);
	return rs[0] + rs[3];
}
function slotSync(): int32 { return await spawn(() => leaf(1)); }
function timedSlot(): void { await spawn(() => { let s: int32 = 0; for (let i: int32 = 0; i < 100; i++) s += i & 3; if (s < 0) console.log("neg"); }, { timeout: 4000 }); }
async function groupAsync(): Promise<int32> {
	const xs = await Promise.all([spawn((): int32 => 1), spawn((): int32 => 2)]);
	return xs[0] + xs[1];
}
timedSlot();
console.log(groupSync(), slotSync(), await groupAsync());`;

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

function callsCopy(lines: string[], name: string): boolean {
	return lines.some((l: string): boolean => l.contains(`${name}${SUFFIX}(`) && !l.startsWith("static "));
}

function built(flags: string[]): string[] {
	const c = builtModuleC("awaitGroupReadsAreStd", "fan", program, flags);
	return c.startsWith("error:") ? [c] : codeLines(c);
}

function copiesHeld(lines: string[]): string {
	for (const name of MOVED) {
		if (!definesCopy(lines, name)) return `${name} has no std copy in the module`;
		if (!callsCopy(lines, name)) return `${name} is not called through its std copy`;
		if (lines.some((l: string): boolean => l.contains(`${name}(`))) return `the module calls ${name} by the name a header defined`;
	}
	return "";
}

test "C: a spawning module holds an inline copy of every group routine and calls no header name" {
	const lines = built([]);
	assert lines.length > 1, lines.join("\n");
	const failure = copiesHeld(lines);
	assert failure == "", failure;
}

test "C: the same holds in a danger build" {
	const lines = built(["--danger"]);
	assert lines.length > 1, lines.join("\n");
	const failure = copiesHeld(lines);
	assert failure == "", failure;
}

function definesInline(text: string, name: string): boolean {
	for (const raw of text.split("\n")) {
		const line = raw.replace("\r", "");
		if (line.startsWith("static inline ") && line.contains(` ${name}(`) && line.endsWith(") {")) return true;
	}
	return false;
}

test "C: the kept await-group header defines none of the moved routines" {
	const kept = readFile(`${cwd()}/runtime/promise/awaitGroup.h`);
	assert kept.ok;
	const text = kept.ok ? kept.value : "";
	for (const name of MOVED) assert !definesInline(text, name), `${name} is still defined by runtime/promise/awaitGroup.h`;
}
