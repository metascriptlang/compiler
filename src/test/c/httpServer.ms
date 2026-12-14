// E2E: HTTP server compilation
// Migrated from examples/httpConcurrent.ms — server entry point runs
// forever (event loop), so runtime testing isn't tractable in this suite.
// Instead, we verify the full pipeline parses + checks + lowers + codegens
// through to C for the canonical concurrent-server pattern. Catches:
//   - std/http + std/http/server + std/os imports stay resolvable
//   - createServer + listen + serveConcurrent typecheck against current API
//   - Request/Response handler closure lifts correctly
//   - sendText / sendJson / JSON.stringify code paths reachable

import { compileToCWithStd } from "../helpers";

test "E2E C: minimal HTTP server compiles" {
	const src = `
import { HttpRequest, ServerResponse } from "std/http";
import { createServer, sendText } from "std/http/server";

function main(): void {
	const server = createServer((req: HttpRequest, res: ServerResponse): void => {
		sendText(res, "ok");
	});
	const lr = server.listen("127.0.0.1", 9999);
	if (!lr.ok) { return; }
}
`;
	const c = compileToCWithStd(src);
	assert c.ok;
}

test "E2E C: HTTP server with route + JSON response compiles" {
	const src = `
import { HttpRequest, ServerResponse } from "std/http";
import { createServer, sendText, sendJson } from "std/http/server";

function main(): void {
	const server = createServer((req: HttpRequest, res: ServerResponse): void => {
		if (req.path === "/ping") { sendText(res, "pong"); return; }
		sendJson(res, JSON.stringify({ path: req.path }));
	});
	const lr = server.listen("127.0.0.1", 9999);
	if (!lr.ok) { return; }
}
`;
	const c = compileToCWithStd(src);
	assert c.ok;
}

test "E2E C: concurrent HTTP server compiles" {
	const src = `
import { HttpRequest, ServerResponse } from "std/http";
import { createServer, sendText, serveConcurrent } from "std/http/server";
import { cpuCount } from "std/os";

function onRequest(req: HttpRequest, res: ServerResponse): void {
	sendText(res, "ok");
}

function main(): void {
	const server = createServer(onRequest);
	const lr = server.listen("127.0.0.1", 9999);
	if (!lr.ok) { return; }
	serveConcurrent(server, onRequest, cpuCount());
}
`;
	const c = compileToCWithStd(src);
	assert c.ok;
}

// Blocking path uses handleBlocking — exercises the body framing helpers
// (frameRequest, parseHeadersInline, buildErrorResponse).
test "E2E C: blocking HTTP server with body access compiles" {
	const src = `
import { HttpRequest, ServerResponse } from "std/http";
import { createServer, sendText, sendJson, serve } from "std/http/server";

function main(): void {
	const server = createServer((req: HttpRequest, res: ServerResponse): void => {
		// Reads request body — exercises the body framer.
		sendJson(res, req.bytes.length.toString());
	});
	const lr = server.listen("127.0.0.1", 9999);
	if (!lr.ok) { return; }
	serve(server);
}
`;
	const c = compileToCWithStd(src);
	assert c.ok;
}

test "E2E C: a blocking server handler that decodes the body as text compiles" {
	const src = `
import { HttpRequest, ServerResponse } from "std/http";
import { createServer, sendJson, serve } from "std/http/server";

function main(): void {
	const server = createServer((req: HttpRequest, res: ServerResponse): void => {
		sendJson(res, req.bodyText());
	});
	const lr = server.listen("127.0.0.1", 9999);
	if (!lr.ok) { return; }
	serve(server);
}
`;
	const c = compileToCWithStd(src);
	assert c.ok;
}

test "E2E C: a concurrent server handler that decodes the body as text compiles" {
	const src = `
import { HttpRequest, ServerResponse } from "std/http";
import { createServer, sendJson, serveConcurrent } from "std/http/server";
import { cpuCount } from "std/os";

function onRequest(req: HttpRequest, res: ServerResponse): void {
	sendJson(res, req.bodyText());
}

function main(): void {
	const server = createServer(onRequest);
	const lr = server.listen("127.0.0.1", 9999);
	if (!lr.ok) { return; }
	serveConcurrent(server, onRequest, cpuCount());
}
`;
	const c = compileToCWithStd(src);
	assert c.ok;
}

test "E2E C: a server handler that repairs surrogates in the body reaches the private std chain" {
	const src = `
import { HttpRequest, ServerResponse } from "std/http";
import { createServer, sendJson, serve } from "std/http/server";
import { utf8String } from "std/core/string/bytes";

function main(): void {
	const server = createServer((req: HttpRequest, res: ServerResponse): void => {
		sendJson(res, utf8String(req.bytes, true));
	});
	const lr = server.listen("127.0.0.1", 9999);
	if (!lr.ok) { return; }
	serve(server);
}
`;
	const c = compileToCWithStd(src);
	assert c.ok;
}
