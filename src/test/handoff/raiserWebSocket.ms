import { compileRaiser, runRaiser } from "../../compiler/compile";
import { BUILD_STOPPED } from "../../compiler/io";
import { ModuleError } from "../../module/graph";
import { newCliOptions } from "../../compiler/options";
import { compileHostRoutines } from "../../compiler/meta/hostTable";
import { registerNetworkHosts, eachNetworkRoutine } from "../../raiser/hostTable";
import { RaiserHostFn, registerHostFn, _resetHostRegistryForTests } from "../../raiser/hostRegistry";
import { Interpreter, createInterpreter, evalModule, implementRoutine, runDueTimers, selectRoutine, callRoutine, hostString } from "../../embed/index";
import { machineSystem } from "../../utils/system";
import { resolveRuntimeDir } from "../../utils/path";
import {
	WsState, WsMessageKind, OPCODE_CLOSE, parseFrame, buildFrameUnmasked, decodeClosePayload, appendBytes, sliceBytes,
	parseUpgradeRequest, buildUpgradeResponse, deriveAcceptKey, bytesToString,
	connect as wsConnect, sendText, sendBinary, recv as wsRecv, close as wsClose,
} from "std/core/websocket";
import { createSocket, bind, listen, accept, connect, send, recv, close, setTimeout, recvTimedOut } from "std/net";
import { sleepAsync } from "std/core/promise";
import { mkdirExclusive, removeAll, writeFile } from "std/fs";
import { tmpDir } from "std/os";
import { env } from "std/process";
import { spawn as spawnProcess, ChildProcess, ChildStream } from "std/process/child";

const ROUND_TRIP = `import { connect, bytesToString } from "std/core/websocket";
async function roundTrip(url: string): Promise<string> {
	const opened = await connect(url, { subprotocols: ["echo.v1"], extraHeaders: ["X-Probe: yes"], recvSendTimeoutMs: 0 });
	if (!opened.ok) return "connect failed " + String(opened.error.kind as int32) + " " + opened.error.message;
	const ws = opened.value;
	const out: string[] = ["open " + ws.subprotocol + " " + String(ws.state as int32)];
	const sent = await ws.sendText("héllo");
	const text = await ws.recv();
	out.push(text.ok ? "text " + String(text.value.kind as int32) + " " + bytesToString(text.value.data) : "text failed " + text.error.message);
	const bytes: uint8[] = [0x81, 0xFF, 0x00, 0x7F];
	const sentBytes = await ws.sendBinary(bytes);
	const binary = await ws.recv();
	out.push(binary.ok ? "binary " + String(binary.value.kind as int32) + " " + binary.value.data.join(",") : "binary failed " + binary.error.message);
	const closed = await ws.close(1000, "bye");
	out.push("close " + String(closed.ok) + " " + String(ws.state as int32) + " sent " + String(sent.ok) + " " + String(sentBytes.ok));
	const late = await ws.sendText("late");
	out.push(late.ok ? "late sent" : "late " + String(late.error.kind as int32) + " " + late.error.message);
	return out.join(" | ");
}
`;

const CLOSE_UNDER_RECV = `import { connect } from "std/core/websocket";
async function closeUnderRecv(url: string): Promise<string> {
	const opened = await connect(url, { subprotocols: ["echo.v1"], extraHeaders: ["X-Probe: yes"], recvSendTimeoutMs: 0 });
	if (!opened.ok) return "connect failed " + opened.error.message;
	const ws = opened.value;
	const pending = ws.recv();
	const closed = await ws.close(1000, "bye");
	const out: string[] = ["close " + String(closed.ok) + " " + String(ws.state as int32)];
	const got = await pending;
	out.push(got.ok ? "recv " + String(got.value.kind as int32) + " " + String(got.value.closeCode) : "recv failed " + got.error.message);
	out.push("state " + String(ws.state as int32));
	const again = await ws.recv();
	out.push(again.ok ? "again delivered" : "again " + again.error.message);
	return out.join(" | ");
}
`;

async function roundTrip(url: string): Promise<string> {
	const opened = await wsConnect(url, { subprotocols: ["echo.v1"], extraHeaders: ["X-Probe: yes"], recvSendTimeoutMs: 0 });
	if (!opened.ok) return "connect failed " + String(opened.error.kind as int32) + " " + opened.error.message;
	const ws = opened.value;
	const out: string[] = ["open " + ws.subprotocol + " " + String(ws.state as int32)];
	const sent = await ws.sendText("héllo");
	const text = await ws.wsRecv();
	out.push(text.ok ? "text " + String(text.value.kind as int32) + " " + bytesToString(text.value.data) : "text failed " + text.error.message);
	const bytes: uint8[] = [0x81, 0xFF, 0x00, 0x7F];
	const sentBytes = await ws.sendBinary(bytes);
	const binary = await ws.wsRecv();
	out.push(binary.ok ? "binary " + String(binary.value.kind as int32) + " " + binary.value.data.join(",") : "binary failed " + binary.error.message);
	const closed = await ws.wsClose(1000, "bye");
	out.push("close " + String(closed.ok) + " " + String(ws.state as int32) + " sent " + String(sent.ok) + " " + String(sentBytes.ok));
	const late = await ws.sendText("late");
	out.push(late.ok ? "late sent" : "late " + String(late.error.kind as int32) + " " + late.error.message);
	return out.join(" | ");
}

function withProgram<T>(source: string, use: (file: string) => T): T {
	const dir = tmpDir() + "/ms-raiserWebSocket-" + String(Math.floor(Math.random() * 1000000000));
	if (!mkdirExclusive(dir).ok) throw new Error(`cannot create ${dir}`);
	try {
		const file = dir + "/main.ms";
		if (!writeFile(file, source).ok) throw new Error(`cannot write ${file}`);
		return use(file);
	} finally {
		removeAll(dir);
	}
}

function raiserPrints(source: string): string {
	return withProgram(source, (file: string): string => {
		const refusals: string[] = [];
		const opts = newCliOptions();
		opts.structuredErrorHook = (path: string, e: ModuleError): void => { refusals.push(e.message); };
		opts.recoverable = true;
		try {
			const printed: string[] = [];
			const routines = compileHostRoutines(null);
			registerNetworkHosts(routines);
			const ctx = runRaiser(compileRaiser(file, opts, null, false, false, null, routines), [file], (text: string): void => { printed.push(text); }, false, "", false, null, false, routines);
			return ctx.lastError != "" ? ctx.lastError : printed.join("|");
		} catch (e) {
			if (e.message != BUILD_STOPPED) throw e;
			return `compile refused: ${refusals.join("; ")}`;
		} finally {
		}
	});
}

function bindFreePort(fd: int32): int32 {
	let port = (20000 + Date.now() % 20000) as int32;
	while (bind(fd, "127.0.0.1", port) < 0) port = port + 1;
	return port;
}

// Longer than a cold in-process Raiser compile on a loaded host; every server wait is bounded by it, and the client's
// reads end when the server closes.
const SERVER_WAIT_MS = 60000;

function upgraded(listenFd: int32): Result<int32, string> {
	setTimeout(listenFd, SERVER_WAIT_MS);
	const fd = accept(listenFd);
	if (fd < 0) return Result.err(`no client connected within ${SERVER_WAIT_MS} ms`);
	setTimeout(fd, SERVER_WAIT_MS);
	let request = "";
	while (!request.includes("\r\n\r\n")) {
		const chunk = recv(fd, 4096);
		if (chunk.length == 0) {
			close(fd);
			return Result.err("the client sent no upgrade request");
		}
		request += chunk.asString();
	}
	const upgrade = parseUpgradeRequest(request);
	if (!upgrade.ok) {
		close(fd);
		return Result.err(`bad upgrade request: ${upgrade.error.message}`);
	}
	const heard = request.includes("X-Probe: yes") ? upgrade.value.subprotocols.join(",") : "no probe header";
	send(fd, buildUpgradeResponse(deriveAcceptKey(upgrade.value.clientKey), heard, []));
	return Result.ok(fd);
}

function echoOne(listenFd: int32): string {
	const accepted = upgraded(listenFd);
	if (!accepted.ok) return accepted.error;
	const fd = accepted.value;
	let pending: uint8[] = [];
	let echoed = 0;
	while (true) {
		const parsed = parseFrame(pending, 0);
		if (!parsed.ok) break;
		if (parsed.value.needMore) {
			const chunk = recv(fd, 4096);
			if (chunk.length == 0) break;
			appendBytes(pending, chunk);
			continue;
		}
		const frame = parsed.value.frame;
		pending = sliceBytes(pending, frame.totalSize, pending.length);
		if (frame.opcode == OPCODE_CLOSE) {
			close(fd);
			return `echoed ${echoed}`;
		}
		send(fd, bytesToString(buildFrameUnmasked(frame.opcode, true, frame.payload)));
		echoed += 1;
	}
	close(fd);
	return `the client left after ${echoed} echoes without a close frame`;
}

function endedWithin(fd: int32, ms: int32): boolean {
	setTimeout(fd, ms);
	const chunk = recv(fd, 64);
	return chunk.length == 0 && !recvTimedOut();
}

// Reads to the client's Close, holds its answer long enough to see whether the client already ended the
// connection, then answers Close and waits for the client to end it.
function answerCloseLate(listenFd: int32): string {
	const accepted = upgraded(listenFd);
	if (!accepted.ok) return accepted.error;
	const fd = accepted.value;
	let pending: uint8[] = [];
	let heard = "no Close";
	while (heard == "no Close") {
		const parsed = parseFrame(pending, 0);
		if (!parsed.ok) break;
		if (parsed.value.needMore) {
			const chunk = recv(fd, 4096);
			if (chunk.length == 0) break;
			appendBytes(pending, chunk);
			continue;
		}
		const frame = parsed.value.frame;
		pending = sliceBytes(pending, frame.totalSize, pending.length);
		if (frame.opcode == OPCODE_CLOSE) heard = `Close ${decodeClosePayload(frame.payload).code} masked=${frame.masked}`;
	}
	const open = !endedWithin(fd, 300);
	const none: uint8[] = [];
	send(fd, bytesToString(buildFrameUnmasked(OPCODE_CLOSE, true, none)));
	const ended = endedWithin(fd, SERVER_WAIT_MS);
	close(fd);
	return `heard ${heard}, open until the answer=${open}, ended after=${ended}`;
}

// Windows ignores SO_RCVTIMEO in accept: wake a server the client never reached with a bare connection.
async function served(listenFd: int32, port: int32, client: () => Promise<string>): Promise<string> {
	const server = spawn((): string => echoOne(listenFd));
	const said = await client();
	if (!said.startsWith("open")) wakeAccept(port);
	const echoed = await server;
	return echoed == "echoed 2" ? said : `${said} (server: ${echoed})`;
}

function wakeAccept(port: int32): void {
	const wake = createSocket();
	connect(wake, "127.0.0.1", port);
	close(wake);
}

const EXPECTED = "open echo.v1 1 | text 0 héllo | binary 1 129,255,0,127 | close true 3 sent true true | late 6 send on Closed connection";

test "a Raiser program's WebSocket echo round trip prints what the C client prints" {
	const listenFd = createSocket();
	const port = bindFreePort(listenFd);
	listen(listenFd, 8);
	const url = `ws://127.0.0.1:${port}/echo`;
	const onC = await served(listenFd, port, async (): Promise<string> => await roundTrip(url));
	const onRaiser = await served(listenFd, port, async (): Promise<string> => raiserPrints(ROUND_TRIP
		+ `async function main(): Promise<void> { console.log(await roundTrip("${url}")); }\nmain();\n`));
	close(listenFd);
	assert onC == EXPECTED, onC;
	assert onRaiser == onC, onRaiser;
}

function sandboxed(): Interpreter {
	const created = createInterpreter(resolveRuntimeDir(), [], machineSystem());
	if (!created.ok) throw new Error(created.error);
	return created.value;
}

test "a sandboxed interpreter refuses the WebSocket client by the name of its host routine when only the process registers it" {
	eachNetworkRoutine((name: string, routine: RaiserHostFn): void => { registerHostFn(name, routine); });
	const refused = withProgram(ROUND_TRIP + `roundTrip("ws://127.0.0.1:9/");\n`, (file: string): string => {
		const r = evalModule(sandboxed(), file);
		return r.ok ? `ran: ${r.value.output}` : r.error[0].message;
	});
	_resetHostRegistryForTests();
	assert refused.includes("no host bridge for 'std/core/websocket.connect'"), refused;
}

// The embedder's loop: the C loop settles the host's promises, and each host turn runs the guest strands they woke.
async function embedded(program: string, entry: string, url: string): Promise<string> {
	const interp = sandboxed();
	eachNetworkRoutine((name: string, routine: RaiserHostFn): void => { implementRoutine(interp, name, routine); });
	const source = program + `export function go(url: string): void { ${entry}(url).then((said: string): void => { console.log(said); }); }\n`;
	return withProgram(source, (file: string): string => {
		const evaluated = evalModule(interp, file);
		if (!evaluated.ok) return evaluated.error[0].message;
		const go = selectRoutine(interp, "go");
		if (!go.ok) return go.error;
		const called = callRoutine(interp, go.value, [hostString(url)]);
		if (!called.ok) return called.error;
		if (interp.output.length > 0) return `the call waited for the round trip: ${interp.output.join("|")}`;
		const deadline = Date.now() + SERVER_WAIT_MS;
		while (interp.output.length == 0 && Date.now() < deadline) {
			await sleepAsync(2);
			const turn = runDueTimers(interp);
			if (!turn.ok) return turn.error;
		}
		return interp.output.join("|");
	});
}

test "an embedder that gives its sandboxed interpreter the network routines runs the round trip from its own loop" {
	const listenFd = createSocket();
	const port = bindFreePort(listenFd);
	listen(listenFd, 8);
	const said = await served(listenFd, port, async (): Promise<string> => await embedded(ROUND_TRIP, "roundTrip", `ws://127.0.0.1:${port}/echo`));
	close(listenFd);
	assert said == EXPECTED, said;
}

test "a Raiser client's close under a pending recv leaves the connection to that recv until the server answers Close" {
	const listenFd = createSocket();
	const port = bindFreePort(listenFd);
	listen(listenFd, 8);
	const server = spawn((): string => answerCloseLate(listenFd));
	const said = await embedded(CLOSE_UNDER_RECV, "closeUnderRecv", `ws://127.0.0.1:${port}/echo`);
	if (!said.startsWith("close")) wakeAccept(port);
	const heard = await server;
	close(listenFd);
	assert said == "close true 2 | recv 2 1000 | state 3 | again recv on Closed connection", said;
	assert heard == "heard Close 1000 masked=true, open until the answer=true, ended after=true", heard;
}

// --- wss:// ---
// openssl s_server ends TLS and relays the plaintext to the same echo server over bash's /dev/tcp, which Windows lacks.

function readAll(child: ChildProcess): string {
	let text = "";
	for (let i = 0; i < 1000; i++) {
		const got = child.read(ChildStream.Stdout, 5000);
		if (!got.ok || got.value.ended) return text;
		text += got.value.data;
	}
	return text;
}

function sh(script: string): void {
	const r = spawnProcess("/bin/sh", ["-c", script]);
	if (!r.ok) throw new Error(`spawn failed: ${r.error.message}`);
	readAll(r.value);
	r.value.close();
}

function stop(child: ChildProcess): void {
	child.kill();
	child.close();
}

// A CA that signs a localhost server certificate, and another CA that does not.
function certificates(): string {
	const dir = tmpDir() + "/ms-raiserWss-" + String(Math.floor(Math.random() * 1000000000));
	sh(`set -e; mkdir -p ${dir}; cd ${dir}
for n in ca other; do
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout $n.key -out $n.pem -subj /CN=$n -days 2
done
openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout server.key -out server.csr -subj /CN=server
printf 'subjectAltName=IP:127.0.0.1,DNS:localhost\\n' > ext.cnf
openssl x509 -req -in server.csr -CA ca.pem -CAkey ca.key -CAcreateserial -out server.pem -days 2 -extfile ext.cnf`);
	return dir;
}

interface TlsServer {
	child: ChildProcess;
	port: int32;
}

// openssl s_server on a free port once it accepts, its plaintext relayed to `plainPort` when one is given.
function tlsServer(dir: string, plainPort: int32): Result<TlsServer, string> {
	const portFd = createSocket();
	const port = bindFreePort(portFd);
	close(portFd);
	const server = `openssl s_server -accept 127.0.0.1:${port} -cert ${dir}/server.pem -key ${dir}/server.key -quiet`;
	const script = plainPort > 0 ? `exec 3<>/dev/tcp/127.0.0.1/${plainPort} && exec ${server} <&3 >&3` : `exec ${server}`;
	const started = spawnProcess("/bin/bash", ["-c", script]);
	if (!started.ok) return Result.err(`s_server spawn failed: ${started.error.message}`);
	for (let i = 0; i < 100; i++) {
		const probe = createSocket();
		const up = connect(probe, "127.0.0.1", port) == 0;
		close(probe);
		if (up) return Result.ok({ child: started.value, port: port });
		started.value.wait(100);
	}
	stop(started.value);
	return Result.err(`s_server never listened on ${port}`);
}

// The client's round trip through a relay to `echoOne`; the relay ends first when the client never opened,
// because the server's wait for an upgrade request ends with it.
async function servedOverTls(dir: string, client: (url: string) => Promise<string>): Promise<string> {
	const listenFd = createSocket();
	const port = bindFreePort(listenFd);
	listen(listenFd, 8);
	const server = spawn((): string => echoOne(listenFd));
	const relay = tlsServer(dir, port);
	if (!relay.ok) {
		wakeAccept(port);
		await server;
		close(listenFd);
		return relay.error;
	}
	const said = await client(`wss://localhost:${relay.value.port}/echo`);
	if (!said.startsWith("open")) stop(relay.value.child);
	const echoed = await server;
	if (said.startsWith("open")) stop(relay.value.child);
	close(listenFd);
	return echoed == "echoed 2" ? said : `${said} (server: ${echoed})`;
}

function trustOnly(caFile: string): string {
	const before = env.get("SSL_CERT_FILE");
	env.set("SSL_CERT_FILE", caFile);
	return before;
}

function restoreTrust(before: string): void {
	if (before == "") env.delete("SSL_CERT_FILE");
	else env.set("SSL_CERT_FILE", before);
}

const CONNECT_ONLY = `import { connect } from "std/core/websocket";
async function connectOnly(url: string): Promise<string> {
	const opened = await connect(url);
	return opened.ok ? "connected" : "refused " + String(opened.error.kind as int32) + " " + opened.error.message;
}
`;

async function connectOnly(url: string): Promise<string> {
	const opened = await wsConnect(url);
	return opened.ok ? "connected" : "refused " + String(opened.error.kind as int32) + " " + opened.error.message;
}

when (!windows) {
	test "a Raiser program's wss echo round trip over TLS prints what the C client prints" {
		const dir = certificates();
		const before = trustOnly(dir + "/ca.pem");
		const onC = await servedOverTls(dir, async (url: string): Promise<string> => await roundTrip(url));
		const onRaiser = await servedOverTls(dir, async (url: string): Promise<string> => raiserPrints(ROUND_TRIP
			+ `async function main(): Promise<void> { console.log(await roundTrip("${url}")); }\nmain();\n`));
		restoreTrust(before);
		removeAll(dir);
		assert onC == EXPECTED, onC;
		assert onRaiser == onC, onRaiser;
	}

	test "a Raiser program's wss connect refuses a certificate the trust roots do not sign, as the C client does" {
		const dir = certificates();
		const started = tlsServer(dir, 0);
		if (!started.ok) {
			removeAll(dir);
			assert false, started.error;
			return;
		}
		const url = `wss://localhost:${started.value.port}/echo`;
		const before = trustOnly(dir + "/other.pem");
		const onC = await connectOnly(url);
		const onRaiser = raiserPrints(CONNECT_ONLY + `async function main(): Promise<void> { console.log(await connectOnly("${url}")); }\nmain();\n`);
		restoreTrust(before);
		stop(started.value.child);
		removeAll(dir);
		assert onC.startsWith(`refused 0 TLS to localhost:${started.value.port} failed: certificate verification failed`), onC;
		assert onRaiser == onC, onRaiser;
	}
}
