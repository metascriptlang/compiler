import { connect, WsErrorKind, WsMessageKind, bytesToString } from "std/core/websocket";

const port = "ECHO_PORT";
const refused = await connect(`ws://127.0.0.1:${port}/`, { subprotocols: ["wings.v2"], extraHeaders: ["Authorization: Bearer x"], recvSendTimeoutMs: 0 });
console.log(refused.ok ? "header sent" : `header refused: ${refused.error.message}`);
const opened = await connect(`ws://127.0.0.1:${port}/`, { subprotocols: ["wings.v2", "other"], extraHeaders: [], recvSendTimeoutMs: 0 });
if (!opened.ok) {
	console.log(`connect failed: ${opened.error.message}`);
} else {
	const ws = opened.value;
	console.log(`open subprotocol=${ws.subprotocol}`);
	const sent = await ws.sendText("hello");
	console.log(`sendText ok=${sent.ok}`);
	const text = await ws.recv();
	if (text.ok) console.log(`recv kind=${text.value.kind == WsMessageKind.Text ? "text" : "other"} data=${bytesToString(text.value.data)}`);
	const bin: uint8[] = [0, 1, 200, 255];
	await ws.sendBinary(bin);
	const back = await ws.recv();
	if (back.ok) console.log(`recv kind=${back.value.kind == WsMessageKind.Binary ? "binary" : "other"} bytes=${back.value.data.join(",")}`);
	const badClose = await ws.close(1001, "");
	console.log(badClose.ok ? "close 1001 sent" : `close 1001 refused: ${badClose.error.message}`);
	const closed = await ws.close(4000, "bye");
	console.log(`close ok=${closed.ok}`);
	const last = await ws.recv();
	if (last.ok) console.log(`recv kind=${last.value.kind == WsMessageKind.Close ? "close" : "other"} code=${last.value.closeCode}`);
	const after = await ws.recv();
	console.log(after.ok ? "recv after close ok" : `recv after close: ${after.error.message}`);
}
const nobody = await connect("ws://127.0.0.1:9/");
// The close code and reason of a refused connect are the engine's own (a browser: 1006; node: 1002 and a reason).
console.log(nobody.ok ? "connected to nobody" : `nobody: ${nobody.error.kind == WsErrorKind.ConnectionFailed ? "ConnectionFailed" : "other"} ${nobody.error.message.split(" (")[0]}`);
console.log("END");
