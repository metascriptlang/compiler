// A wss:// client runs the upgrade, an echo and the close handshake over TLS, awaited and with the Sync
// calls, and refuses a server whose certificate the trust roots do not sign with fetch's error shape;
// ws:// still runs over the plain socket. openssl s_server ends TLS and relays the plaintext to the echo
// server on a plain socket, so both URLs meet the same server.
//
// @stdout: ws async: open | text héllo | binary 129,255,0,127 | close true | pending recv Close 1000 Closed | server echoed 2, answered Close 1000 masked=true
// @stdout: wss async: open | text héllo | binary 129,255,0,127 | close true | pending recv Close 1000 Closed | server echoed 2, answered Close 1000 masked=true
// @stdout: wss sync: open | text héllo | binary 129,255,0,127 | close true Closed | server echoed 2, answered Close 1000 masked=true
// @stdout: wss untrusted async: ConnectionFailed TLS to localhost certificate verification failed
// @stdout: wss untrusted sync: ConnectionFailed TLS to localhost certificate verification failed
// @exit: 0
// @skip-js: std/core/websocket and std/crypto/tls are .cms modules, C backend only
// @skip-raiser: the Raiser VM cannot spawn processes; the Raiser client's wss:// is pinned in src/test/handoff/raiserWebSocket.ms
// @skip-windows: the TLS relay is bash's /dev/tcp under openssl s_server
// @serial

import { createSocket, bind, listen, accept, connect, send, recv, close, setTimeout } from "std/net";
import {
	WsClient, WsError, WsErrorKind, WsState, WsMessageKind, OPCODE_CLOSE,
	connect as wsConnect, connectSync, recv as wsRecv, recvSync, close as wsClose, closeSync,
	sendText, sendBinary, sendTextSync, sendBinarySync,
	parseFrame, buildFrameUnmasked, decodeClosePayload, appendBytes, sliceBytes,
	parseUpgradeRequest, buildUpgradeResponse, deriveAcceptKey, bytesToString,
} from "std/core/websocket";
import { env } from "std/process";
import { spawn as spawnProcess, ChildProcess, ChildStream } from "std/process/child";

const SERVER_WAIT_MS: int32 = 20000;

function freePort(): int32 {
	let port = (20000 + Date.now() % 20000) as int32;
	while (true) {
		const fd = createSocket();
		const bound = bind(fd, "127.0.0.1", port) >= 0;
		close(fd);
		if (bound) return port;
		port = port + 1;
	}
	return port;
}

function listenOn(port: int32): int32 {
	const fd = createSocket();
	if (bind(fd, "127.0.0.1", port) < 0 || listen(fd, 4) < 0) throw new Error(`cannot listen on ${port}`);
	return fd;
}

function stateName(s: WsState): string {
	return match (s) {
		WsState.Connecting => "Connecting",
		WsState.Open => "Open",
		WsState.Closing => "Closing",
		WsState.Closed => "Closed",
	};
}

function kindName(k: WsErrorKind): string {
	return match (k) {
		WsErrorKind.ConnectionFailed => "ConnectionFailed",
		WsErrorKind.Timeout => "Timeout",
		WsErrorKind.InvalidUrl => "InvalidUrl",
		_ => `kind ${k as int32}`,
	};
}

// Echoes data frames on one upgraded connection and answers the client's Close with its code.
function echoServer(listenFd: int32): string {
	setTimeout(listenFd, SERVER_WAIT_MS);
	const fd = accept(listenFd);
	if (fd < 0) return "no connection";
	setTimeout(fd, SERVER_WAIT_MS);
	let raw = "";
	while (!raw.includes("\r\n\r\n")) {
		const chunk = recv(fd, 4096);
		if (chunk.length == 0) {
			close(fd);
			return "no upgrade request";
		}
		raw += chunk.asString();
	}
	const upgrade = parseUpgradeRequest(raw);
	if (!upgrade.ok) {
		close(fd);
		return `bad upgrade request: ${upgrade.error.message}`;
	}
	send(fd, buildUpgradeResponse(deriveAcceptKey(upgrade.value.clientKey), "", []));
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
			send(fd, bytesToString(buildFrameUnmasked(OPCODE_CLOSE, true, frame.payload)));
			close(fd);
			return `echoed ${echoed}, answered Close ${decodeClosePayload(frame.payload).code} masked=${frame.masked}`;
		}
		send(fd, bytesToString(buildFrameUnmasked(frame.opcode, true, frame.payload)));
		echoed += 1;
	}
	close(fd);
	return `the client left after ${echoed} echoes without a Close`;
}

async function roundTrip(url: string): Promise<string> {
	const opened = await wsConnect(url);
	if (!opened.ok) return `connect failed ${kindName(opened.error.kind)} ${opened.error.message}`;
	const ws = opened.value;
	const out: string[] = ["open"];
	await ws.sendText("héllo");
	const text = await ws.wsRecv();
	out.push(text.ok ? `text ${bytesToString(text.value.data)}` : `text failed ${text.error.message}`);
	const bytes: uint8[] = [0x81, 0xFF, 0x00, 0x7F];
	await ws.sendBinary(bytes);
	const binary = await ws.wsRecv();
	out.push(binary.ok ? `binary ${binary.value.data.join(",")}` : `binary failed ${binary.error.message}`);
	const pending = ws.wsRecv();
	const closed = await ws.wsClose(1000, "bye");
	out.push(`close ${closed.ok}`);
	const got = await pending;
	const kind = got.ok && got.value.kind == WsMessageKind.Close ? "Close" : "not Close";
	out.push(got.ok ? `pending recv ${kind} ${got.value.closeCode} ${stateName(ws.state)}` : `pending recv failed ${got.error.message}`);
	return out.join(" | ");
}

function roundTripSync(url: string): string {
	const opened = connectSync(url);
	if (!opened.ok) return `connect failed ${kindName(opened.error.kind)} ${opened.error.message}`;
	const ws = opened.value;
	const out: string[] = ["open"];
	ws.sendTextSync("héllo");
	const text = ws.recvSync();
	out.push(text.ok ? `text ${bytesToString(text.value.data)}` : `text failed ${text.error.message}`);
	const bytes: uint8[] = [0x81, 0xFF, 0x00, 0x7F];
	ws.sendBinarySync(bytes);
	const binary = ws.recvSync();
	out.push(binary.ok ? `binary ${binary.value.data.join(",")}` : `binary failed ${binary.error.message}`);
	const closed = ws.closeSync(1000, "bye");
	out.push(`close ${closed.ok} ${stateName(ws.state)}`);
	return out.join(" | ");
}

function refused(opened: Result<WsClient, WsError>): string {
	if (opened.ok) return "connected";
	const e = opened.error;
	const named = e.message.startsWith("TLS to localhost:") && e.message.includes("certificate verification failed");
	return named ? `${kindName(e.kind)} TLS to localhost certificate verification failed` : `${kindName(e.kind)} ${e.message}`;
}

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

// openssl s_server on `tlsPort`, its plaintext relayed to `plainPort` when one is given; returns once
// it accepts connections.
function tlsServer(dir: string, tlsPort: int32, plainPort: int32): ChildProcess {
	const server = `openssl s_server -accept 127.0.0.1:${tlsPort} -cert ${dir}/server.pem -key ${dir}/server.key -quiet`;
	const script = plainPort > 0 ? `exec 3<>/dev/tcp/127.0.0.1/${plainPort} && exec ${server} <&3 >&3` : `exec ${server}`;
	const started = spawnProcess("/bin/bash", ["-c", script]);
	if (!started.ok) throw new Error(`s_server spawn failed: ${started.error.message}`);
	for (let i = 0; i < 100; i++) {
		const probe = createSocket();
		const up = connect(probe, "127.0.0.1", tlsPort) == 0;
		close(probe);
		if (up) return started.value;
		started.value.wait(100);
	}
	stop(started.value);
	throw new Error(`s_server never listened on ${tlsPort}`);
}

const dir = `/tmp/msWssEcho-${Date.now()}`;
sh(`set -e; mkdir -p ${dir}; cd ${dir}
for n in ca other; do
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout $n.key -out $n.pem -subj /CN=$n -days 2
done
openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout server.key -out server.csr -subj /CN=server
printf 'subjectAltName=IP:127.0.0.1,DNS:localhost\\n' > ext.cnf
openssl x509 -req -in server.csr -CA ca.pem -CAkey ca.key -CAcreateserial -out server.pem -days 2 -extfile ext.cnf`);
env.set("SSL_CERT_FILE", `${dir}/ca.pem`);

async function overPlain(label: string): Promise<void> {
	const plainPort = freePort();
	const listenFd = listenOn(plainPort);
	const server = spawn(() => echoServer(listenFd));
	const said = await roundTrip(`ws://127.0.0.1:${plainPort}/echo`);
	console.log(`${label}: ${said} | server ${await server}`);
	close(listenFd);
}

// The relay is stopped before the server is awaited only when the client never opened, because the
// server's wait for an upgrade request ends when the relay does.
async function overTls(label: string, sync: boolean): Promise<void> {
	const plainPort = freePort();
	const listenFd = listenOn(plainPort);
	const server = spawn(() => echoServer(listenFd));
	const tlsPort = freePort();
	const relay = tlsServer(dir, tlsPort, plainPort);
	const url = `wss://localhost:${tlsPort}/echo`;
	const said = sync ? roundTripSync(url) : await roundTrip(url);
	if (!said.startsWith("open")) stop(relay);
	const heard = await server;
	if (said.startsWith("open")) stop(relay);
	close(listenFd);
	console.log(`${label}: ${said} | server ${heard}`);
}

async function untrusted(): Promise<void> {
	const tlsPort = freePort();
	const server = tlsServer(dir, tlsPort, 0);
	env.set("SSL_CERT_FILE", `${dir}/other.pem`);
	console.log(`wss untrusted async: ${refused(await wsConnect(`wss://localhost:${tlsPort}/echo`))}`);
	console.log(`wss untrusted sync: ${refused(connectSync(`wss://localhost:${tlsPort}/echo`))}`);
	stop(server);
}

await overPlain("ws async");
await overTls("wss async", false);
await overTls("wss sync", true);
await untrusted();
sh(`rm -rf ${dir}`);
