// @xfail(raiser): std/net is a .cms module; the Raiser client's close under a pending recv is pinned in src/test/handoff/raiserWebSocket.ms
// @skip-js: std/core/websocket and std/net are .cms modules, C backend only
// @serial
// @stdout: pending recv: close ok=true state=Closing, a socket opened next got another fd=true
// @stdout: pending recv: recv resolved Close 1000, state=Closed
// @stdout: pending recv: next recv failed: recv on Closed connection
// @stdout: pending recv: server heard Close 1000 masked=true, open until its answer=true, ended after=true
// @stdout: idle: close ok=true state=Closed
// @stdout: idle: server heard Close 1001 masked=true, ended=true
// note: close() with a recv pending sends Close and leaves the fd to that recv, which frees it once the
//   peer answers Close (RFC 6455 §7.1.1), because a freed fd number goes to the next socket the program opens.

import { createSocket, bind, listen, accept, connect, send, recv, close, setTimeout, recvTimedOut } from "std/net";
import {
	connect as wsConnect, recv as wsRecv, close as wsClose, WsState, WsMessageKind,
	OPCODE_CLOSE, parseFrame, buildFrameUnmasked, decodeClosePayload, appendBytes, sliceBytes,
	parseUpgradeRequest, buildUpgradeResponse, deriveAcceptKey, bytesToString,
} from "std/core/websocket";

const SERVER_WAIT_MS: int32 = 10000;
const STILL_OPEN_MS: int32 = 300;

function listenOnFreePort(): int32[] {
	let port = (20000 + Date.now() % 20000) as int32;
	while (true) {
		const fd = createSocket();
		if (bind(fd, "127.0.0.1", port) >= 0 && listen(fd, 4) >= 0) return [fd, port];
		close(fd);
		port = port + 1;
	}
}

function stateName(s: WsState): string {
	return match (s) {
		WsState.Connecting => "Connecting",
		WsState.Open => "Open",
		WsState.Closing => "Closing",
		WsState.Closed => "Closed",
	};
}

function upgraded(listenFd: int32): int32 {
	setTimeout(listenFd, SERVER_WAIT_MS);
	const fd = accept(listenFd);
	if (fd < 0) return -1;
	setTimeout(fd, SERVER_WAIT_MS);
	let raw = "";
	while (!raw.includes("\r\n\r\n")) {
		const chunk = recv(fd, 4096);
		if (chunk.length == 0) return -1;
		raw += chunk.asString();
	}
	const req = parseUpgradeRequest(raw);
	if (!req.ok) return -1;
	send(fd, buildUpgradeResponse(deriveAcceptKey(req.value.clientKey), "", []));
	return fd;
}

// The client's Close as "<code> masked=<bool>", or "" when the connection ended first.
function heardClose(fd: int32): string {
	let pending: uint8[] = [];
	while (true) {
		const parsed = parseFrame(pending, 0);
		if (!parsed.ok) return "";
		if (parsed.value.needMore) {
			const chunk = recv(fd, 4096);
			if (chunk.length == 0) return "";
			appendBytes(pending, chunk);
			continue;
		}
		const frame = parsed.value.frame;
		pending = sliceBytes(pending, frame.totalSize, pending.length);
		if (frame.opcode == OPCODE_CLOSE) {
			return `${decodeClosePayload(frame.payload).code} masked=${frame.masked}`;
		}
	}
	return "";
}

function endedWithin(fd: int32, ms: int32): boolean {
	setTimeout(fd, ms);
	const chunk = recv(fd, 64);
	return chunk.length == 0 && !recvTimedOut();
}

// Answers the client's Close only after the client opened a probe socket, so the probe is opened while
// the client's recv is still pending.
function answerAfterProbe(listenFd: int32): string {
	const fd = upgraded(listenFd);
	if (fd < 0) return "no upgrade";
	const heard = heardClose(fd);
	const probe = accept(listenFd);
	const open = !endedWithin(fd, STILL_OPEN_MS);
	const none: uint8[] = [];
	send(fd, bytesToString(buildFrameUnmasked(OPCODE_CLOSE, true, none)));
	const ended = endedWithin(fd, SERVER_WAIT_MS);
	close(probe);
	close(fd);
	return `heard Close ${heard}, open until its answer=${open}, ended after=${ended}`;
}

function heardThenEnded(listenFd: int32): string {
	const fd = upgraded(listenFd);
	if (fd < 0) return "no upgrade";
	const heard = heardClose(fd);
	const ended = endedWithin(fd, SERVER_WAIT_MS);
	close(fd);
	return `heard Close ${heard}, ended=${ended}`;
}

async function closeUnderPendingRecv(): Promise<void> {
	const lp = listenOnFreePort();
	const server = spawn(() => answerAfterProbe(lp[0]));
	const opened = await wsConnect(`ws://127.0.0.1:${lp[1]}/`);
	if (!opened.ok) {
		console.log("pending recv: connect failed: " + opened.error.message);
		return;
	}
	const ws = opened.value;
	const pending = ws.wsRecv();
	const closed = await ws.wsClose(1000, "bye");
	const probe = createSocket();
	const reused = probe == ws.fd;
	console.log(`pending recv: close ok=${closed.ok} state=${stateName(ws.state)}, a socket opened next got another fd=${!reused}`);
	connect(probe, "127.0.0.1", lp[1]);
	if (reused) {
		// The pending recv waits on a number the OS gave away, so it never settles.
		console.log(`pending recv: server ${await server}`);
		process.exit(1);
	}
	const got = await pending;
	const kind = got.ok && got.value.kind == WsMessageKind.Close ? "Close" : "not Close";
	console.log(got.ok ? `pending recv: recv resolved ${kind} ${got.value.closeCode}, state=${stateName(ws.state)}` : `pending recv: recv failed: ${got.error.message}`);
	const again = await ws.wsRecv();
	console.log(again.ok ? "pending recv: next recv delivered a message" : `pending recv: next recv failed: ${again.error.message}`);
	console.log(`pending recv: server ${await server}`);
	close(probe);
	close(lp[0]);
}

async function closeIdle(): Promise<void> {
	const lp = listenOnFreePort();
	const server = spawn(() => heardThenEnded(lp[0]));
	const opened = await wsConnect(`ws://127.0.0.1:${lp[1]}/`);
	if (!opened.ok) {
		console.log("idle: connect failed: " + opened.error.message);
		return;
	}
	const ws = opened.value;
	const closed = await ws.wsClose(1001, "idle");
	console.log(`idle: close ok=${closed.ok} state=${stateName(ws.state)}`);
	console.log(`idle: server ${await server}`);
	close(lp[0]);
}

await closeUnderPendingRecv();
await closeIdle();
