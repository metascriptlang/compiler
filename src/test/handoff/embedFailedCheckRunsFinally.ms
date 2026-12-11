import { Interpreter, RaiserValueKind, createInterpreter, evalModule, selectRoutine, callRoutine, runDueTimers } from "../../embed/index";
import { resolveRuntimeDir } from "../../utils/path";
import { mkdirExclusive, removeAll, writeFile } from "std/fs";
import { tmpDir } from "std/os";

const GUEST = `let owner = "none";\nlet trail = "";\n`
	+ `function mark(what: string): void { trail = trail == "" ? what : trail + "," + what; }\n`
	+ `export function seen(): string { const out = owner + "|" + trail; owner = "none"; trail = ""; return out; }\n`
	+ `export function oob(): void { owner = "set"; try { const xs: int32[] = [1]; const i: int32 = 5; mark(\`\${xs[i]}\`); } finally { owner = "none"; mark("finally"); } }\n`
	+ `function inner(xs: int32[], i: int32): int32 { try { return xs[i]; } finally { mark("inner"); } }\n`
	+ `export function nested(): void { owner = "set"; try { const xs: int32[] = [1]; mark(\`\${inner(xs, 9)}\`); } catch (e) { mark("catch"); } finally { owner = "none"; mark("outer"); } }\n`
	+ `function failsAgain(xs: int32[]): int32 { try { return xs[5]; } finally { mark("first"); const i: int32 = 7; mark(\`\${xs[i]}\`); } }\n`
	+ `export function finallyFails(): void { owner = "set"; try { mark(\`\${failsAgain([1])}\`); } catch (e) { mark("catch"); } finally { owner = "none"; mark("outer"); } }\n`
	+ `function throwsInstead(xs: int32[]): int32 { try { return xs[5]; } finally { mark("first"); throw new Error("from finally"); } }\n`
	+ `export function finallyThrows(): void { owner = "set"; try { mark(\`\${throwsInstead([1])}\`); } finally { owner = "none"; mark("outer"); } }\n`
	+ `export function finallyThrowsCaught(): void { owner = "set"; try { mark(\`\${throwsInstead([1])}\`); } catch (e) { mark(e.message); } finally { owner = "none"; mark("outer"); } }\n`
	+ `async function later(): Promise<void> { await Promise.resolve(0); try { const xs: int32[] = [1]; const i: int32 = 6; mark(\`\${xs[i]}\`); } catch (e) { mark("catch"); } finally { owner = "none"; mark("async"); } }\n`
	+ `export function awaits(): void { owner = "set"; later(); }\n`
	+ `export function arm(): void { setTimeout((): void => { owner = "set"; try { const xs: int32[] = [1]; const i: int32 = 8; mark(\`\${xs[i]}\`); } catch (e) { mark("catch"); } finally { owner = "none"; mark("tick"); } }, 0); }\n`;

function evaluated(): Interpreter {
	const dir = tmpDir() + "/ms-embedFailedCheck-" + String(Math.floor(Math.random() * 1000000000));
	if (!mkdirExclusive(dir).ok) throw new Error(`cannot create ${dir}`);
	if (!writeFile(dir + "/main.ms", GUEST).ok) throw new Error(`cannot write ${dir}/main.ms`);
	const created = createInterpreter(resolveRuntimeDir(), []);
	if (!created.ok) throw new Error(created.error);
	const r = evalModule(created.value, dir + "/main.ms");
	removeAll(dir);
	if (!r.ok) throw new Error(r.error[0].message);
	return created.value;
}

function called(interp: Interpreter, name: string): string {
	const routine = selectRoutine(interp, name);
	if (!routine.ok) throw new Error(routine.error);
	try {
		const r = callRoutine(interp, routine.value, []);
		if (!r.ok) return r.error;
		return r.value.root.kind == RaiserValueKind.Nil ? "ok" : `ok ${r.value.text()}`;
	} catch (e) {
		return `threw: ${e.message}`;
	}
}

function seen(interp: Interpreter): string {
	const r = called(interp, "seen");
	return r.startsWith("ok ") ? r.slice(3, r.length) : `seen failed: ${r}`;
}

test "a failed check in a host call runs the finally of its try, no catch, and the call returns the error" {
	const interp = evaluated();
	const failed = called(interp, "oob");
	assert failed.startsWith("raiser runtime error in 'oob': index 5 out of bounds (length 1)\nTrace:"), failed;
	const state = seen(interp);
	assert state == "none|finally", state;
}

test "a failed check in a callee runs each frame's finally, innermost first, and the caller's catch never runs" {
	const interp = evaluated();
	const failed = called(interp, "nested");
	assert failed.startsWith("raiser runtime error in 'nested': index 9 out of bounds (length 1)\nTrace:"), failed;
	assert failed.includes("inner (current)"), failed;
	const state = seen(interp);
	assert state == "none|inner,outer", state;
}

test "a finally that fails a check replaces the error, and the remaining finally blocks still run" {
	const interp = evaluated();
	const failed = called(interp, "finallyFails");
	assert failed.startsWith("raiser runtime error in 'finallyFails': index 7 out of bounds (length 1)\nTrace:"), failed;
	const state = seen(interp);
	assert state == "none|first,outer", state;
}

test "a finally that throws replaces the failed check with its exception, which a catch outside sees" {
	const interp = evaluated();
	const failed = called(interp, "finallyThrows");
	assert failed.startsWith("raiser runtime error in 'finallyThrows': unhandled exception: from finally"), failed;
	const state = seen(interp);
	assert state == "none|first,outer", state;
	const caught = called(interp, "finallyThrowsCaught");
	assert caught == "ok", caught;
	const after = seen(interp);
	assert after == "none|first,from finally,outer", after;
}

test "a failed check in an async function resumed from an await runs its finally, no catch, and the call returns the error" {
	const interp = evaluated();
	const failed = called(interp, "awaits");
	assert failed.startsWith("raiser runtime error in 'awaits': index 6 out of bounds (length 1)\nTrace:"), failed;
	const state = seen(interp);
	assert state == "none|async", state;
}

test "a failed check in a timer runs its finally, no catch, and the host turn returns the error" {
	const interp = evaluated();
	const armed = called(interp, "arm");
	assert armed == "ok", armed;
	let failed = "";
	try {
		const turn = runDueTimers(interp);
		failed = turn.ok ? `ok ${turn.value}` : turn.error;
	} catch (e) {
		failed = `threw: ${e.message}`;
	}
	assert failed.startsWith("raiser runtime error in a timer: index 8 out of bounds (length 1)\nTrace:"), failed;
	const state = seen(interp);
	assert state == "none|tick", state;
}
