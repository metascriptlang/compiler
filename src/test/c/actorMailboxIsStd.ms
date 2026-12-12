// The actor mailbox and the message slots are std/core/actor/mailbox.cms: runtime/actor/mailbox.h keeps the two struct
// layouts and the prototypes the kept C names, and no body. Each calling module holds its own static inline copy of the
// slot accessors and the allocation, and the kept C reaches the queue operations through the module's exported names.
// The memory orders are the contract the module is read against, so the test fixes each one. Runtime behaviour: the actor
// corpus programs, under TSan for the threaded ones.

import { builtModuleC } from "../helpers";
import { cwd } from "std/process";
import { readFile } from "std/fs";

const program = `class Box { n: int32 = 0; }
actor Echo {
	n: int32 = 0;
	echo(x: int32, s: string, d: float64, b: boolean, l: int64, c: Box): int32 { this.n += x + c.n; return x + 1; }
}
async function main(): Promise<void> {
	const e = new Echo();
	console.log(await e.echo(1, "a", 2.5, true, 7, new Box()));
}
await main();`;

function definesCopy(text: string, name: string): boolean {
	for (const raw of text.split("\n")) {
		const line = raw.replace("\r", "");
		if (line.startsWith("static inline ") && line.contains(` ${name}__SstdZcoreZactorZmailboxOcms_u0(`) && line.endsWith(") {")) return true;
	}
	return false;
}

const COPIES = ["msMsgAllocSized", "msMsgSetInt32", "msMsgSetInt64", "msMsgSetBool", "msMsgSetDouble", "msMsgSetString", "msMsgSetPtr", "msMsgGetInt32", "msMsgGetString", "msMsgGetPtr"];

function missingCopy(name: string, flags: string[]): string {
	const c = builtModuleC("actorMailboxIsStd", name, program, flags);
	if (c.startsWith("error:")) return c;
	for (const copy of COPIES) if (!definesCopy(c, copy)) return `${copy} has no inline copy in the module\n${c}`;
	if (c.contains(" msMsgAllocSized(") || c.contains(" msMsgSetInt32(")) return "the module calls a name the header no longer defines";
	return "";
}

test "C: the calling module holds an inline copy of the message allocation and slot accessors, std defines them" {
	const missing = missingCopy("slots", ["--danger"]);
	assert missing == "", missing;
}

test "C: the copies are the same in a release build" {
	const missing = missingCopy("slotsrel", ["--release"]);
	assert missing == "", missing;
}

function definesExport(text: string, name: string): boolean {
	for (const raw of text.split("\n")) {
		const line = raw.replace("\r", "");
		if (!line.startsWith("static") && line.contains(` ${name}(`) && line.endsWith(") {")) return true;
	}
	return false;
}

const EXPORTED = ["msMsgAllocSized", "msMsgAlloc", "msMsgFree", "msMsgSetPtr", "msMsgGetPtr", "msMsgSetDouble", "msMpscInit", "msMpscDestroy", "msMpscPush", "msMpscPushChain", "msMpscPop", "msMpscIsEmpty", "msMpscMarkEmpty"];

test "C: the std unit defines, out of line, each name the kept C calls" {
	const c = builtModuleC("actorMailboxIsStd", "unit", program, ["--danger"], "mailbox");
	assert !c.startsWith("error:"), c;
	for (const name of EXPORTED) assert definesExport(c, name), `${name} is not an exported definition of std/core/actor/mailbox.cms\n${c}`;
}

test "C: runtime/actor/mailbox.h defines no function and no macro" {
	const kept = readFile(`${cwd()}/runtime/actor/mailbox.h`);
	assert kept.ok;
	const text = kept.ok ? kept.value : "";
	assert !text.contains("static inline"), "a mailbox body is back in the header";
	assert !text.contains("#define msMsg"), "a mailbox macro is back in the header";
	for (const name of ["msMpscInit", "msMpscDestroy", "msMpscPush", "msMpscPushChain", "msMpscPop", "msMpscIsEmpty", "msMpscMarkEmpty", "msMsgAlloc", "msMsgFree"]) {
		assert text.contains(` ${name}(`), `${name} has no prototype for the kept C`;
	}
}

function bodyOf(text: string, name: string): string {
	const lines = text.split("\n").map((l: string): string => l.replace("\r", ""));
	const start = lines.findIndex((l: string): boolean => l.contains(`function ${name}(`));
	if (start < 0) return "";
	let end = start + 1;
	while (end < lines.length && lines[end] != "\t}") end++;
	return lines.slice(start + 1, end).join("\n");
}

function ordersOf(body: string): string[] {
	const out: string[] = [];
	for (const raw of body.split("\n")) {
		const at = raw.indexOf("(");
		const call = raw.slice(0, at < 0 ? 0 : at).trim();
		const name = call.split(" ").pop()!;
		if (!name.startsWith("atomic_")) continue;
		const orders: string[] = [];
		for (const part of raw.split(",")) {
			const m = part.indexOf("memory_order_");
			if (m >= 0) orders.push(part.slice(m + 13, part.length).replace(");", "").replace(")", "").trim());
		}
		out.push(name + ":" + orders.join("+"));
	}
	return out;
}

const ORDERS: string[][] = [
	["msMpscInit", "atomic_store_ptr:relaxed atomic_store_ptr:relaxed"],
	["msMpscDestroy", "atomic_store_ptr:relaxed"],
	["msMpscPush", "atomic_store_ptr:relaxed atomic_thread_fence:release atomic_exchange_ptr:seq_cst atomic_store_ptr:release"],
	["msMpscPushChain", "atomic_store_ptr:relaxed atomic_thread_fence:release atomic_exchange_ptr:acq_rel atomic_store_ptr:release"],
	["msMpscPop", "atomic_load_ptr:acquire atomic_thread_fence:acquire"],
	["msMpscIsEmpty", "atomic_load_ptr:acquire"],
	["msMpscMarkEmpty", "atomic_load_ptr:seq_cst atomic_compare_exchange_strong_ptr:seq_cst+seq_cst"],
];

test "std: each mailbox operation keeps the memory orders of the C it replaced" {
	const src = readFile(`${cwd()}/std/core/actor/mailbox.cms`);
	assert src.ok;
	const text = src.ok ? src.value : "";
	for (const row of ORDERS) {
		const body = bodyOf(text, row[0]);
		assert body != "", `${row[0]} is not in std/core/actor/mailbox.cms`;
		assert ordersOf(body).join(" ") == row[1], `${row[0]}: ${ordersOf(body).join(" ")} != ${row[1]}`;
	}
}
