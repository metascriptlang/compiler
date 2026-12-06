// @skip-raiser: std/http/server has no Raiser module; the server runs on C
// @skip-js: std/http/server is a .cms module, C backend only
// @stdout: plain 1
// @stdout: with signal 1
// @exit: 0
// note: a spawned thunk that creates, starts and stops its own HTTP server checks and runs: the server, its AbortSignal and the listener closure are all built inside the thunk, and std/http hands that listener to removeEventListener through a non-null assertion over the server's field, which the effect walk judges where the thunk builds it; stop() removes that listener again

import { createServer, listen, stop } from "std/http";

function servePlain(): int32 {
	const server = createServer((req, res): void => { res.end("ok"); });
	const r = server.listen("127.0.0.1", 0);
	stop(server);
	return r.ok ? 1 : 0;
}

function serveWithSignal(): string {
	const ac = new AbortController();
	const server = createServer((req, res): void => { res.end("ok"); });
	const r = server.listen("127.0.0.1", 0, { signal: ac.signal });
	stop(server);
	return `${r.ok ? 1 : 0}`;
}

console.log(`plain ${await spawn(() => servePlain())}`);
console.log(`with signal ${await spawn(() => serveWithSignal())}`);
