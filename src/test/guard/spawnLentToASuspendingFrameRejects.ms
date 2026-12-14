// A value a spawn only lends is not held by a suspending frame on the task's thread
//
// INVARIANT (ULTRALOCK V5): a view takes no rc op in the thunk and in every callee it reaches. An
//   async routine's frame owns its parameters with plain counts (NIM-REF TR-35), so a BORROW capture
//   that reaches such a parameter is counted on the task's thread while the lender's thread counts
//   it too. The spawn is refused, as an actor CALL that lends into such a frame is
//   (actorKeptBorrowRejects.ms); a routine that hands its own parameter to such a spawn is judged at
//   its callers, which must pass a module const or a module-level function.
//
// WHAT IT CATCHES: a local closure and a local object lent to tasks that hand them to an async
//   function through a plain one; a local closure handler passed to a routine that lends it so,
//   directly, through a wrapper that forwards its parameter, and to std/http serveConcurrentAsync
//   and serveConcurrent.
//
// RED MEANS: one of these shapes compiles, and its count races across threads: a lost update frees
//   the closure env or the object while another thread still counts it (inbox
//   2026-11-02-serve-concurrent-async-closure-handler-env-destroyed-after-free, TSan race in
//   msOrcIncRef, an abort on a freed msTypeInfo).
//
// The module-const neighbour is pinned by spawnLentToASuspendingFrameAccepts.ms, which must build and run.
//
// GUARD-CHECK-FAIL 'f' cannot be lent to this spawn: its task passes it to 'work', which passes it to 'hold', whose parameter 'f' is held in the frame it suspends in
// GUARD-CHECK-FAIL 'box' cannot be lent to this spawn: its task passes it to 'workBox', which passes it to 'holdBox', whose parameter 'b' is held in the frame it suspends in
// GUARD-CHECK-FAIL 'handler' cannot be lent to 'serveAll': its parameter 'h' lends it to the spawn
// GUARD-CHECK-FAIL 'handler' cannot be lent to 'forward'
// GUARD-CHECK-FAIL 'handler' cannot be lent to 'serveConcurrentAsync'
// GUARD-CHECK-FAIL 'handler' cannot be lent to 'serveConcurrent':
// GUARD-CHECK-FAIL declare the value once as a module const (a Sendable<F> for a function) and pass that

import { HttpRequest, ServerResponse, createServer, createServerAsync, sendText, serveConcurrent, serveConcurrentAsync } from "std/http";

type Fn = Sendable<(x: int32) => int32>;

function makeFn(tag: string): Fn {
	return (x: int32): int32 => x + (tag.length as int32);
}

async function hold(f: Fn, i: int32): Promise<int32> {
	await Promise.resolve(0);
	return f(i) - i;
}

function work(f: Fn): int32 {
	let s: int32 = 0;
	for (let i: int32 = 0; i < 100; i += 1) s += await hold(f, i);
	return s;
}

function lentClosure(): int32 {
	const f = makeFn("abc");
	const t = spawn(() => work(f)); // GUARD-REFUSED
	return work(f) + await t;
}

class Box {
	n: int32;
	constructor(n: int32) { this.n = n; }
}

async function holdBox(b: Readonly<Box>, i: int32): Promise<int32> {
	await Promise.resolve(0);
	return b.n + i;
}

function workBox(b: Readonly<Box>): int32 {
	let s: int32 = 0;
	for (let i: int32 = 0; i < 100; i += 1) s += await holdBox(b, i);
	return s;
}

function lentObject(): int32 {
	const box: Readonly<Box> = new Box(3);
	const t = spawn(() => workBox(box)); // GUARD-REFUSED
	return workBox(box) + await t;
}

function serveAll(h: Fn): int32 {
	const tasks: Promise<int32>[] = [];
	for (let n: int32 = 0; n < 4; n += 1) tasks.push(spawn(() => work(h)));
	let total = work(h);
	for (const t of tasks) total += await t;
	return total;
}

function forward(h: Fn): int32 {
	return serveAll(h);
}

function lentHandler(): int32 {
	const handler = makeFn("abc");
	return serveAll(handler); // GUARD-REFUSED
}

function lentThroughWrapper(): int32 {
	const handler = makeFn("abcd");
	return forward(handler); // GUARD-REFUSED
}

function lentHttpHandler(): void {
	const tag = "ok";
	const handler: AsyncRequestHandler = async (req: HttpRequest, res: ServerResponse): Promise<void> => { sendText(res, tag); };
	const server = createServerAsync(handler);
	serveConcurrentAsync(server, handler, 4); // GUARD-REFUSED
}

function lentSyncHttpHandler(): void {
	const tag = "ok";
	const handler: RequestHandler = (req: HttpRequest, res: ServerResponse): void => { sendText(res, tag); };
	const server = createServer(handler);
	serveConcurrent(server, handler, 4); // GUARD-REFUSED
}

console.log(lentClosure() + lentObject() + lentHandler() + lentThroughWrapper());
lentHttpHandler();
lentSyncHttpHandler();
console.log("GUARD-OK");
