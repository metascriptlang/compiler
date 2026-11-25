import { compileRaiser, runRaiser, setDiagnosticHook } from "../../compiler/compile";
import { setRecoverableBuild, BUILD_STOPPED } from "../../compiler/io";
import { ModuleError } from "../../module/graph";
import { newCliOptions } from "../../compiler/options";
import { ensureHostTableLoaded } from "../../compiler/meta/hostTable";
import { registerNetworkHosts, stdFetchRequest, eachNetworkRoutine } from "../../raiser/hostTable";
import { _resetHostRegistryForTests, RaiserHostFn } from "../../raiser/hostRegistry";
import { Interpreter, createInterpreter, evalModule, implementRoutine, runDueTimers, selectRoutine, callRoutine, hostString } from "../../embed/index";
import { machineSystem } from "../../utils/system";
import { resolveRuntimeDir } from "../../utils/path";
import { FetchOptions, HttpResponse, HttpError, fetch, fetchSync, getHeader, text, parseUrl } from "std/core/fetch";
import { createHeaders, setHeader } from "std/http/headers";
import { createSocket, bind, listen, accept, connect, send, recv, close, setTimeout } from "std/net";
import { mkdirExclusive, removeAll, writeFile } from "std/fs";
import { tmpDir } from "std/os";
import { sleepAsync } from "std/core/promise";

extern function msSleepMs(ms: int32): void;

const DESCRIBE = `import { HttpResponse, HttpError, fetch, getHeader } from "std/core/fetch";
function describe(reply: Result<HttpResponse, HttpError>): string {
	if (!reply.ok) return \`failed \${reply.error.kind} \${reply.error.message}\`;
	return \`\${reply.value.status} \${reply.value.statusText} \${getHeader(reply.value.headers, "x-probe")} \${reply.value.bytes.asString()}\`;
}
`;

function describe(reply: Result<HttpResponse, HttpError>): string {
	if (!reply.ok) return `failed ${reply.error.kind} ${reply.error.message}`;
	return `${reply.value.status} ${reply.value.statusText} ${getHeader(reply.value.headers, "x-probe")} ${reply.value.bytes.asString()}`;
}

const PROBE_OPTIONS = `{ method: "POST", body: "ping", headers: { _names: ["x-sent"], _values: ["yes"] }, timeout: 5000, maxRedirects: 0 }`;

function probeOptions(): FetchOptions {
	return { method: "POST", body: "ping", headers: { _names: ["x-sent"], _values: ["yes"] }, timeout: 5000, maxRedirects: 0 };
}

function withProgram<T>(source: string, use: (file: string) => T): T {
	const dir = tmpDir() + "/ms-raiserFetch-" + String(Math.floor(Math.random() * 1000000000));
	if (!mkdirExclusive(dir).ok) throw new Error(`cannot create ${dir}`);
	try {
		const file = dir + "/main.ms";
		if (!writeFile(file, source).ok) throw new Error(`cannot write ${file}`);
		return use(file);
	} finally {
		removeAll(dir);
	}
}

// Keep the refused compile recoverable: exit joins the pool's workers at atexit, and the
// server worker blocked in accept never joins (hung 8.7 h on rtx, 2026-11-23).
function raiserPrints(source: string): string {
	return withProgram(source, (file: string): string => {
		const refusals: string[] = [];
		setDiagnosticHook((path: string, e: ModuleError): void => { refusals.push(e.message); });
		setRecoverableBuild(true);
		try {
			const printed: string[] = [];
			const ctx = runRaiser(compileRaiser(file, newCliOptions()), [file], (text: string): void => { printed.push(text); }, false);
			return ctx.lastError != "" ? ctx.lastError : printed.join("|");
		} catch (e) {
			if (e.message != BUILD_STOPPED) throw e;
			return `compile refused: ${refusals.join("; ")}`;
		} finally {
			setRecoverableBuild(false);
			setDiagnosticHook(null);
		}
	});
}

function bindFreePort(fd: int32): int32 {
	let port = (20000 + Date.now() % 20000) as int32;
	while (bind(fd, "127.0.0.1", port) < 0) port = port + 1;
	return port;
}

// Longer than a cold in-process Raiser compile on a loaded host (13 s on rtx, 2026-11-23).
const SERVER_WAIT_MS = 60000;

// Answers one request; the head waits `headDelayMs` and the body a further `bodyDelayMs`.
function answerOne(listenFd: int32, headDelayMs: int32 = 0, bodyDelayMs: int32 = 0): string {
	setTimeout(listenFd, SERVER_WAIT_MS);
	const fd = accept(listenFd);
	if (fd < 0) return `no client connected within ${SERVER_WAIT_MS} ms`;
	setTimeout(fd, SERVER_WAIT_MS);
	let request = "";
	while (!request.includes("\r\n\r\n")) {
		const chunk = recv(fd, 4096);
		if (chunk.length == 0) break;
		request += chunk.asString();
	}
	const lines = request.split("\r\n");
	const heard = (name: string): string => lines.filter((line: string): boolean => line.toLowerCase().startsWith(name)).join(",");
	const body = `${lines[0]} ${heard("x-sent:")} ${heard("content-length:")}`;
	if (headDelayMs > 0) msSleepMs(headDelayMs);
	send(fd, `HTTP/1.1 200 OK\r\nContent-Length: ${body.length}\r\nX-Probe: heard\r\nConnection: close\r\n\r\n`);
	if (bodyDelayMs > 0) msSleepMs(bodyDelayMs);
	send(fd, body);
	close(fd);
	return request == "" ? "a client connected and sent nothing" : "answered";
}

// Windows ignores SO_RCVTIMEO in accept: wake a server the client never reached with a bare connection.
async function answered(listenFd: int32, port: int32, client: () => string, headDelayMs: int32 = 0, bodyDelayMs: int32 = 0): Promise<string> {
	const server = spawn((): string => answerOne(listenFd, headDelayMs, bodyDelayMs));
	const said = client();
	if (!said.startsWith("200")) {
		const wake = createSocket();
		connect(wake, "127.0.0.1", port);
		close(wake);
	}
	const served = await server;
	return served == "answered" ? said : `${said} (server: ${served})`;
}

test "a Raiser program's fetch sends its options and reads a localhost 200 response as the C fetch does" {
	registerNetworkHosts();
	const listenFd = createSocket();
	const port = bindFreePort(listenFd);
	listen(listenFd, 8);
	const url = `http://127.0.0.1:${port}/probe?q=1`;
	const onC = await answered(listenFd, port, (): string => describe(await fetch(url, probeOptions())));
	const onRaiser = await answered(listenFd, port, (): string => raiserPrints(DESCRIBE + `console.log(describe(await fetch("${url}", ${PROBE_OPTIONS})));\n`));
	close(listenFd);
	assert onC == "200 OK heard POST /probe?q=1 HTTP/1.1 x-sent: yes content-length: 4", onC;
	assert onRaiser == onC, onRaiser;
}

const READ_TEXT = `import { HttpResponse, HttpError, fetch, text, parseUrl } from "std/core/fetch";
function read(reply: Result<HttpResponse, HttpError>): string {
	const at = parseUrl("http://127.0.0.1:1/a?b=c");
	return reply.ok ? \`\${reply.value.status} \${reply.value.text()} \${at.ok ? at.value.path : at.error.message}\` : \`failed \${reply.error.kind}\`;
}
`;

function readText(reply: Result<HttpResponse, HttpError>): string {
	const at = parseUrl("http://127.0.0.1:1/a?b=c");
	return reply.ok ? `${reply.value.status} ${reply.value.text()} ${at.ok ? at.value.path : at.error.message}` : `failed ${reply.error.kind}`;
}

test "a Raiser program reads a response with text() and parses a URL with the fetch module's parser, as C does" {
	registerNetworkHosts();
	const listenFd = createSocket();
	const port = bindFreePort(listenFd);
	listen(listenFd, 8);
	const url = `http://127.0.0.1:${port}/text`;
	const onC = await answered(listenFd, port, (): string => readText(await fetch(url)));
	const onRaiser = await answered(listenFd, port, (): string => raiserPrints(READ_TEXT + `console.log(read(await fetch("${url}")));\n`));
	close(listenFd);
	assert onC.startsWith("200 GET /text HTTP/1.1"), onC;
	assert onRaiser == onC, onRaiser;
}

const HTTP_CLIENT = `import { text } from "std/http/client";
import { createHeaders, setHeader } from "std/http/headers";
function sent(url: string): string {
	const headers = createHeaders();
	setHeader(headers, "x-sent", "http");
	const reply = fetchSync(url, { method: "GET", body: "", headers: headers, timeout: 5000, maxRedirects: 0 });
	return reply.ok ? \`\${reply.value.status} \${reply.value.text()}\` : \`failed \${reply.error.kind}\`;
}
`;

function sent(url: string): string {
	const headers = createHeaders();
	setHeader(headers, "x-sent", "http");
	const reply = fetchSync(url, { method: "GET", body: "", headers: headers, timeout: 5000, maxRedirects: 0 });
	return reply.ok ? `${reply.value.status} ${reply.value.text()}` : `failed ${reply.error.kind}`;
}

test "a Raiser program's fetchSync reads a response with text() from std/http/client and sends std/http/headers, as C does" {
	registerNetworkHosts();
	const listenFd = createSocket();
	const port = bindFreePort(listenFd);
	listen(listenFd, 8);
	const url = `http://127.0.0.1:${port}/http`;
	const onC = await answered(listenFd, port, (): string => sent(url));
	const onRaiser = await answered(listenFd, port, (): string => raiserPrints(HTTP_CLIENT + `console.log(sent("${url}"));\n`));
	close(listenFd);
	assert onC == "200 GET /http HTTP/1.1 x-sent: http ", onC;
	assert onRaiser == onC, onRaiser;
}

test "a Raiser program importing std/http/client's socket client is refused by the name it imports" {
	const refused = raiserPrints(`import { request } from "std/http/client";\nconsole.log(typeof request);\n`);
	assert refused == "compile refused: 'request' from 'std/http/client' cannot run on the Raiser: its Raiser tier does not declare it; it runs on C", refused;
}

test "a Raiser program's fetch to a port nobody listens on returns the C fetch's ConnectionFailed error" {
	registerNetworkHosts();
	const boundFd = createSocket();
	const port = bindFreePort(boundFd);
	const url = `http://127.0.0.1:${port}/`;
	const onC = describe(await fetch(url));
	const onRaiser = raiserPrints(DESCRIBE + `console.log(describe(await fetch("${url}")));\n`);
	close(boundFd);
	assert onC == `failed ConnectionFailed connect to 127.0.0.1:${port} failed`, onC;
	assert onRaiser == onC, onRaiser;
}

const GUEST_FETCH = `import { fetch } from "std/core/fetch";\nconsole.log((await fetch("http://127.0.0.1:9/")).ok);\n`;

function guestError(system: boolean): string {
	return withProgram(GUEST_FETCH, (file: string): string => {
		const created = createInterpreter(resolveRuntimeDir(), [], system ? machineSystem() : null);
		if (!created.ok) throw new Error(created.error);
		const r = evalModule(created.value, file);
		return r.ok ? `ran: ${r.value.output}` : r.error[0].message;
	});
}

test "a sandboxed interpreter refuses fetch by the name of its host routine" {
	registerNetworkHosts();
	const refused = guestError(true);
	assert refused.includes("a sandboxed interpreter cannot call host function 'std/core/fetch.request'"), refused;
}

test "an interpreter whose host registers no network refuses fetch by the routine it lacks" {
	_resetHostRegistryForTests();
	ensureHostTableLoaded();
	const refused = guestError(false);
	registerNetworkHosts();
	assert refused.includes("no host bridge for 'std/core/fetch.request'"), refused;
}

function sandboxedGuest(source: string, interp: Interpreter): string {
	return withProgram(source, (file: string): string => {
		const r = evalModule(interp, file);
		return r.ok ? r.value.output.trim() : r.error[0].message;
	});
}

function sandboxed(): Interpreter {
	const created = createInterpreter(resolveRuntimeDir(), [], machineSystem());
	if (!created.ok) throw new Error(created.error);
	return created.value;
}

test "an embedder's fetch routine serves its own interpreter's guest, and an interpreter it was not given is refused by its name" {
	_resetHostRegistryForTests();
	ensureHostTableLoaded();
	const listenFd = createSocket();
	const port = bindFreePort(listenFd);
	listen(listenFd, 8);
	const url = `http://127.0.0.1:${port}/probe?q=1`;
	const source = DESCRIBE + `console.log(describe(await fetch("${url}", ${PROBE_OPTIONS})));\n`;
	const before = sandboxedGuest(source, sandboxed());
	const networked = sandboxed();
	implementRoutine(networked, "std/core/fetch.request", stdFetchRequest);
	const fetched = await answered(listenFd, port, (): string => sandboxedGuest(source, networked));
	const after = sandboxedGuest(source, sandboxed());
	close(listenFd);
	registerNetworkHosts();
	assert fetched == "200 OK heard POST /probe?q=1 HTTP/1.1 x-sent: yes content-length: 4", fetched;
	assert before.includes("'std/core/fetch.request'"), before;
	assert after.includes("'std/core/fetch.request'"), after;
}

// The thread awaiting a fetch keeps running its loop: its interval ticks while the server holds the reply.
function tickedDuring(url: string): string {
	let ticks = 0;
	const timer = setInterval((): void => { ticks += 1; }, 10);
	const reply = await fetch(url);
	clearInterval(timer);
	return `${describe(reply)} ticked=${ticks > 0}`;
}

const SERVER_HOLDS_MS = 300;

test "a C fetch leaves its thread's loop running while the server holds the head or the body" {
	const listenFd = createSocket();
	const port = bindFreePort(listenFd);
	listen(listenFd, 8);
	const url = `http://127.0.0.1:${port}/late`;
	const lateHead = await answered(listenFd, port, (): string => tickedDuring(url), SERVER_HOLDS_MS, 0);
	const lateBody = await answered(listenFd, port, (): string => tickedDuring(url), 0, SERVER_HOLDS_MS);
	close(listenFd);
	assert lateHead.startsWith("200 OK heard GET /late HTTP/1.1") && lateHead.endsWith("ticked=true"), lateHead;
	assert lateBody == lateHead, lateBody;
}

const GO = DESCRIBE + `export function go(url: string): void {
	fetch(url).then((reply: Result<HttpResponse, HttpError>): void => { console.log(describe(reply)); });
}
`;

// An embedder's UI loop: the guest's call returns at once, and the loop's own turns run until the reply arrives.
function embeddedFetch(url: string): string {
	const interp = sandboxed();
	eachNetworkRoutine((name: string, routine: RaiserHostFn): void => { implementRoutine(interp, name, routine); });
	return withProgram(GO, (file: string): string => {
		const evaluated = evalModule(interp, file);
		if (!evaluated.ok) return evaluated.error[0].message;
		const go = selectRoutine(interp, "go");
		if (!go.ok) return go.error;
		const called = callRoutine(interp, go.value, [hostString(url)]);
		if (!called.ok) return called.error;
		if (interp.output.length > 0) return `the call waited for the reply: ${interp.output.join("|")}`;
		let turns = 0;
		const deadline = Date.now() + SERVER_WAIT_MS;
		while (interp.output.length == 0 && Date.now() < deadline) {
			await sleepAsync(2);
			const turn = runDueTimers(interp);
			if (!turn.ok) return turn.error;
			turns += 1;
		}
		return `${interp.output.join("|")} ticked=${turns > 1}`;
	});
}

test "an embedded guest's fetch returns to the embedder at once and settles on the embedder's loop, as the C fetch does" {
	const listenFd = createSocket();
	const port = bindFreePort(listenFd);
	listen(listenFd, 8);
	const url = `http://127.0.0.1:${port}/late`;
	const onC = await answered(listenFd, port, (): string => tickedDuring(url), SERVER_HOLDS_MS, 0);
	const embedded = await answered(listenFd, port, (): string => embeddedFetch(url), SERVER_HOLDS_MS, 0);
	close(listenFd);
	const boundFd = createSocket();
	const refused = embeddedFetch(`http://127.0.0.1:${bindFreePort(boundFd)}/`);
	close(boundFd);
	assert embedded == onC, embedded;
	assert refused.includes("failed ConnectionFailed connect to 127.0.0.1:"), refused;
}
