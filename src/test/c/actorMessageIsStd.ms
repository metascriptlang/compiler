// The actor message path is std/core/actor/message.cms: each calling module gets its own static inline copy of the
// accessors, the reply completers and the send, and a native build of runtime/actor/actor.h defines none of them
// (the C copies stay under MS_ACTOR_MESSAGE_STD for the bare, wasm and emcc builds). The running consumers are the
// actor corpus programs.

import { builtModuleC } from "../helpers";
import { cwd } from "std/process";
import { readFile } from "std/fs";

const MOVED = ["msMsgSetPtrShared", "msMsgKind", "msMsgReplyFuture", "msMsgCompleteFailed", "msMsgCompleteDouble",
	"msMsgCompleteInt32", "msMsgCompleteInt64", "msMsgCompleteBool", "msMsgCompletePtr", "msMsgCompleteString",
	"msMsgCompleteVoid", "msMsgCompleteBigInt", "msActorPush", "msActorSendOrDrop"];

const program = `actor Echo {
	n: int32 = 0;
	echo(x: int32): int32 { return x + 1; }
	bump(by: int32): void { this.n += by; }
}
async function main(): Promise<void> {
	const e = new Echo();
	e.bump(2);
	console.log(await e.echo(1));
}
await main();`;

function nativeLines(text: string): string[] {
	const out: string[] = [];
	let skipping = false;
	let inBlock = false;
	let depth = 0;
	for (const raw of text.split("\n")) {
		const line = raw.replace("\r", "");
		if (!inBlock && line == "#if !MS_ACTOR_MESSAGE_STD") { inBlock = true; skipping = true; depth = 0; continue; }
		if (!inBlock && line == "#if MS_ACTOR_MESSAGE_STD") { inBlock = true; skipping = false; depth = 0; continue; }
		if (inBlock && line.startsWith("#if")) depth += 1;
		else if (inBlock && depth == 0 && line == "#else") { skipping = !skipping; continue; }
		else if (inBlock && line == "#endif") {
			if (depth == 0) { inBlock = false; skipping = false; continue; }
			depth -= 1;
		}
		if (!skipping) out.push(line);
	}
	return out;
}

function definesInline(text: string, name: string): boolean {
	for (const raw of text.split("\n")) {
		const line = raw.replace("\r", "");
		if (line.startsWith("static inline ") && line.contains(` ${name}(`) && line.endsWith(") {")) return true;
	}
	return false;
}

function definesCopy(text: string, name: string): boolean {
	for (const raw of text.split("\n")) {
		const line = raw.replace("\r", "");
		if (line.startsWith("static inline ") && line.contains(` ${name}__SstdZcoreZactorZmessageOcms_u0(`) && line.endsWith(") {")) return true;
	}
	return false;
}

test "C: the calling module holds an inline copy of the send and the completers, std defines them" {
	const c = builtModuleC("actorMessageIsStd", "msg", program, ["--danger"]);
	assert !c.startsWith("error:"), c;
	for (const name of ["msActorSendOrDrop", "msMsgKind", "msMsgCompleteInt32", "msMsgCompleteVoid", "msActorPush"]) {
		assert definesCopy(c, name), `${name}\n${c}`;
	}
	assert !c.contains(" msActorSendOrDrop(") && !c.contains(" msMsgKind("), "the module calls a name the header no longer defines";
	for (const line of c.split("\n")) {
		if (line.contains(" msActorSendOrDrop__SstdZcoreZactorZmessageOcms_u0(") && line.endsWith(");") && !line.startsWith("static")) assert !line.contains("_clit"), `the send is passed a closure object where the C send took the drop function\n${line}`;
	}
}

function definesExport(text: string, name: string): boolean {
	for (const raw of text.split("\n")) {
		const line = raw.replace("\r", "");
		if (!line.startsWith("static") && line.contains(` ${name}(`) && line.endsWith(") {")) return true;
	}
	return false;
}

test "C: the std unit defines, out of line, the send and the push that kept C and the corpus fixtures call by name" {
	const c = builtModuleC("actorMessageIsStd", "unit", program, ["--danger"], "message");
	assert !c.startsWith("error:"), c;
	for (const name of ["msActorSendOrDropOut", "msActorPush"]) assert definesExport(c, name), `${name} is not an exported definition of std/core/actor/message.cms\n${c}`;
}

const valueProgram = `actor B {
	total: bigint = 0n;
	plus(v: bigint): bigint { return this.total + v; }
	boom(): int32 { throw new Error("x"); }
}
async function main(): Promise<void> {
	const b = new B();
	console.log(await b.plus(1n));
	try { await b.boom(); } catch (e) { console.log("caught"); }
}
await main();`;

function callLines(c: string, name: string): string[] {
	const out: string[] = [];
	for (const line of c.split("\n")) {
		if (line.contains(` ${name}__SstdZcoreZactorZmessageOcms_u0(`) && line.endsWith(");") && !line.startsWith("static")) out.push(line);
	}
	return out;
}

test "C: a reply value and an error reach the std completers as the value, not the address of a temporary" {
	const c = builtModuleC("actorMessageIsStd", "value", valueProgram, ["--danger"]);
	assert !c.startsWith("error:"), c;
	const ptrs = callLines(c, "msMsgCompleteBigInt");
	const fails = callLines(c, "msMsgCompleteFailed");
	assert ptrs.length > 0 && fails.length > 0, `no completer call found\n${c}`;
	for (const line of ptrs.concat(fails)) assert !line.contains("(&") && !line.contains("_clit"), `a completer is passed the address of a temporary\n${line}`;
}

test "C: a native build of runtime/actor/actor.h defines none of the moved names" {
	const kept = readFile(`${cwd()}/runtime/actor/actor.h`);
	assert kept.ok;
	const text = kept.ok ? kept.value : "";
	const native = nativeLines(text).join("\n");
	for (const name of MOVED) assert !definesInline(native, name), `${name} is still defined by runtime/actor/actor.h in a native build`;
	assert native.contains("msActorSendOrDropOut(msActor* a, msMessage* msg, void* drop);"), "the kept send wrapper no longer calls the exported out-of-line send";
	for (const name of MOVED) assert definesInline(text, name), `${name} is gone from the bare, wasm and emcc copies`;
}

const allProgram = `struct Payload { n: int32; }
actor A {
	k: int32 = 0;
	s(x: string): string { return x; }
	d(x: float64): float64 { return x + 1; }
	i32(x: int32): int32 { return x; }
	i64(x: int64): int64 { return x; }
	b(x: boolean): boolean { return !x; }
	arr(x: int32): int32[] { return [x]; }
	big(x: bigint): bigint { return x; }
	v(x: int32): void { this.k += x; }
	absorb(p: Arc<Payload>): void { this.k += p.n; }
	boom(): int32 { throw new Error("x"); }
}
async function main(): Promise<void> {
	const a = new A();
	console.log(await a.s("a"), await a.d(1), await a.i32(1), await a.i64(1), await a.b(true), (await a.arr(1)).length, await a.big(1n));
	await a.v(1);
	a.absorb(new Arc({ n: 1 }));
	try { await a.boom(); } catch (e) { console.log("caught"); }
}
await main();`;

function bodyOf(text: string, name: string): string {
	const lines = text.split("\n").map((l: string): string => l.replace("\r", ""));
	const start = lines.findIndex((l: string): boolean => l.startsWith("static inline ") && (l.contains(` ${name}(`) || l.contains(` ${name}__SstdZcoreZactorZmessageOcms_u0(`)) && l.endsWith(") {"));
	if (start < 0) return "";
	let end = start + 1;
	while (end < lines.length && lines[end] != "}") end++;
	return lines.slice(start + 1, end).join("\n");
}

// The operations a body performs, in order, with the module suffix and the module's spelling of a store removed.
const TYPE_NAMES = ["msMessage", "msFutureBase", "msFuture", "msString", "msActor"];

function withoutComments(text: string): string {
	let out = "";
	let at = 0;
	while (at < text.length) {
		const open = text.indexOf("/*", at);
		if (open < 0) { out += text.slice(at, text.length); break; }
		out += text.slice(at, open);
		const close = text.indexOf("*/", open + 2);
		if (close < 0) break;
		at = close + 2;
	}
	return out;
}

function operations(raw: string): string[] {
	const body = withoutComments(raw);
	const out: string[] = [];
	let word = "";
	for (const raw of (body + " ").split("")) {
		const ch = raw;
		const isName = (ch >= "a" && ch <= "z") || (ch >= "A" && ch <= "Z") || (ch >= "0" && ch <= "9") || ch == "_";
		if (isName) { word += ch; continue; }
		if (word.startsWith("atomic_") || word.startsWith("memory_order_") || (word.startsWith("ms") && word.length > 2 && word[2] >= "A" && word[2] <= "Z")) {
			const cut = word.indexOf("__S");
			const name = cut >= 0 ? word.slice(0, cut) : word;
			if (!TYPE_NAMES.includes(name) && !name.startsWith("msFuture_")) out.push(name);
		}
		word = "";
	}
	return out;
}

test "C: the bare, wasm and emcc C copies perform the operations the std copies do, in order" {
	const c = builtModuleC("actorMessageIsStd", "all", allProgram, ["--danger"]);
	assert !c.startsWith("error:"), c;
	const kept = readFile(`${cwd()}/runtime/actor/actor.h`);
	assert kept.ok;
	const header = kept.ok ? kept.value : "";
	for (const name of MOVED) {
		const mine = bodyOf(c, name);
		const theirs = bodyOf(header, name);
		assert mine != "", `${name} has no copy in the built module`;
		assert theirs != "", `${name} has no C copy in runtime/actor/actor.h`;
		const a = operations(mine).join(" ");
		const b = operations(theirs).join(" ");
		if (name == "msMsgCompleteBigInt") {
			assert a.contains("msPtrWasMoved"), `${name}: std ${a} does not move the reply into the future`;
			continue;
		}
		assert a == b, `${name}: std ${a} != C ${b}`;
	}
}
