import { compileRaiser, runRaiser, setDiagnosticHook } from "../../compiler/compile";
import { setRecoverableBuild, BUILD_STOPPED } from "../../compiler/io";
import { ModuleError } from "../../module/graph";
import { newCliOptions } from "../../compiler/options";
import { registerNetworkHosts, eachNetworkRoutine } from "../../raiser/hostTable";
import { RaiserHostFn } from "../../raiser/hostRegistry";
import { Interpreter, createInterpreter, evalModule, implementRoutine, runDueTimers, selectRoutine, callRoutine, hostString } from "../../embed/index";
import { machineSystem } from "../../utils/system";
import { resolveRuntimeDir } from "../../utils/path";
import {
	WsState, WsMessageKind, OPCODE_CLOSE, parseFrame, buildFrameUnmasked, appendBytes, sliceBytes,
	parseUpgradeRequest, buildUpgradeResponse, deriveAcceptKey, bytesToString,
	connect as wsConnect, sendText, sendBinary, recv as wsRecv, close as wsClose,
} from "std/core/websocket";
import { createSocket, bind, listen, accept, connect, send, recv, close, setTimeout } from "std/net";
import { sleepAsync } from "std/core/promise";
import { mkdirExclusive, removeAll, writeFile } from "std/fs";
import { tmpDir } from "std/os";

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

// Longer than a cold in-process Raiser compile on a loaded host; every server wait is bounded by it, and the client's
// reads end when the server closes.
const SERVER_WAIT_MS = 60000;

function echoOne(listenFd: int32): string {
	setTimeout(listenFd, SERVER_WAIT_MS);
	const fd = accept(listenFd);
	if (fd < 0) return `no client connected within ${SERVER_WAIT_MS} ms`;
	setTimeout(fd, SERVER_WAIT_MS);
	let request = "";
	while (!request.includes("\r\n\r\n")) {
		const chunk = recv(fd, 4096);
		if (chunk.length == 0) {
			close(fd);
			return "the client sent no upgrade request";
		}
		request += chunk.asString();
	}
	const upgrade = parseUpgradeRequest(request);
	if (!upgrade.ok) {
		close(fd);
		return `bad upgrade request: ${upgrade.error.message}`;
	}
	const heard = request.includes("X-Probe: yes") ? upgrade.value.subprotocols.join(",") : "no probe header";
	send(fd, buildUpgradeResponse(deriveAcceptKey(upgrade.value.clientKey), heard, []));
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

// Windows ignores SO_RCVTIMEO in accept: wake a server the client never reached with a bare connection.
async function served(listenFd: int32, port: int32, client: () => Promise<string>): Promise<string> {
	const server = spawn((): string => echoOne(listenFd));
	const said = await client();
	if (!said.startsWith("open")) {
		const wake = createSocket();
		connect(wake, "127.0.0.1", port);
		close(wake);
	}
	const echoed = await server;
	return echoed == "echoed 2" ? said : `${said} (server: ${echoed})`;
}

const EXPECTED = "open echo.v1 1 | text 0 héllo | binary 1 129,255,0,127 | close true 3 sent true true | late 6 send on Closed connection";

test "a Raiser program's WebSocket echo round trip prints what the C client prints" {
	registerNetworkHosts();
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

test "a sandboxed interpreter refuses the WebSocket client by the name of its host routine" {
	registerNetworkHosts();
	const refused = withProgram(ROUND_TRIP + `roundTrip("ws://127.0.0.1:9/");\n`, (file: string): string => {
		const r = evalModule(sandboxed(), file);
		return r.ok ? `ran: ${r.value.output}` : r.error[0].message;
	});
	assert refused.includes("a sandboxed interpreter cannot call host function 'std/core/websocket.connect'"), refused;
}

// The embedder's loop: the C loop settles the host's promises, and each host turn runs the guest strands they woke.
async function embeddedRoundTrip(url: string): Promise<string> {
	const interp = sandboxed();
	eachNetworkRoutine((name: string, routine: RaiserHostFn): void => { implementRoutine(interp, name, routine); });
	const source = ROUND_TRIP + `export function go(url: string): void { roundTrip(url).then((said: string): void => { console.log(said); }); }\n`;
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
	const said = await served(listenFd, port, async (): Promise<string> => await embeddedRoundTrip(`ws://127.0.0.1:${port}/echo`));
	close(listenFd);
	assert said == EXPECTED, said;
}
