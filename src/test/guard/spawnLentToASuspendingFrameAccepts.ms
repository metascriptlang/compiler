// The legal neighbour of spawnLentToASuspendingFrameRejects.ms: a handler shared with every task is
// declared once as a module const (LANG-PREFERENCE §9), whose graph is immortal, so the frames that
// hold it on every thread take no count on it. A module const Sendable closure lent to four tasks
// that hand it to an async function, a module-level function handed the same way, and a module
// const handler served by std/http serveConcurrentAsync on four threads all build and run, TSan clean.
//
// GUARD-TSAN

import { HttpRequest, ServerResponse, createServerAsync, sendText, serveConcurrentAsync, stop } from "std/http";
import { bind, close, createSocket } from "std/net";
import { lockedRead, lockedUpdate } from "std/core/promise";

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
	for (let i: int32 = 0; i < 2000; i += 1) s += await hold(f, i);
	return s;
}

function serveAll(h: Fn): int32 {
	const tasks: Promise<int32>[] = [];
	for (let n: int32 = 0; n < 4; n += 1) tasks.push(spawn(() => work(h)));
	let total = work(h);
	for (const t of tasks) total += await t;
	return total;
}

const shared = makeFn("abc");

function plus2(x: int32): int32 { return x + 2; }

struct Served {
	n: int32;
}

const served: Locked<Served> = new Locked({ n: 0 });

function makeHandler(tag: string): AsyncRequestHandler {
	return async (req: HttpRequest, res: ServerResponse): Promise<void> => {
		sendText(res, tag);
		lockedUpdate(served, (s: Served): Served => { return { n: s.n + 1 }; });
	};
}

const handler = makeHandler("ok");

function freePort(): int32 {
	let port = (20000 + Date.now() % 20000) as int32;
	while (true) {
		const fd = createSocket();
		const ok = bind(fd, "127.0.0.1", port) >= 0;
		close(fd);
		if (ok) return port;
		port = port + 1;
	}
}

function client(port: int32): int32 {
	let ok: int32 = 0;
	for (let i: int32 = 0; i < 5; i += 1) {
		if (fetchSync(`http://127.0.0.1:${port}/`).ok) ok += 1;
	}
	return ok;
}

function drive(port: int32): int32 {
	const clients: Promise<int32>[] = [];
	for (let n: int32 = 0; n < 4; n += 1) clients.push(spawn(() => client(port)));
	let ok: int32 = 0;
	for (const done of clients) ok += await done;
	return ok;
}

function serveHttp(): int32 {
	const port = freePort();
	const server = createServerAsync(handler);
	if (!server.listen("127.0.0.1", port).ok) return -1;
	const driver = spawn(() => drive(port));
	const timer = setInterval(() => {
		if (lockedRead(served, (s: Served): int32 => { return s.n; }) >= 20) stop(server);
	}, 5);
	serveConcurrentAsync(server, handler, 4);
	clearInterval(timer);
	return await driver;
}

const sharedSum = serveAll(shared);
const functionSum = serveAll(plus2);
const servedOk = serveHttp();
if (sharedSum != 30000 || functionSum != 20000 || servedOk != 20) {
	console.log(`wrong: ${sharedSum} ${functionSum} ${servedOk}`);
	process.exit(1);
}
console.log("GUARD-OK");
