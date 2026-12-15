// std/core/websocket on --os=emcc talks to a real server through the browser's WebSocket
// INVARIANT: an emcc program connects with a subprotocol, sends and receives text and binary, closes with a code and
// reads the close, and refuses by name what a browser WebSocket cannot do (an upgrade header, a close code outside
// 1000 and 3000-4999); a pending browser operation keeps the await waiting instead of ending the program.
// RED MEANS the emcc client reached std/net's POSIX sockets again, or an await on the browser ended unsettled.
// It runs under node, whose WebSocket is the browser's API; it prints GUARD-SKIP without emcc or node on PATH.

import { execFileResult, cmdExists, cwd, env, exit } from "std/process";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : root + "/msc";

if (!cmdExists("emcc") || !cmdExists("node")) {
	console.log("GUARD-SKIP emcc or node not on PATH");
	exit(0);
}

const fixtures = `${root}/src/test/guard/fixtures`;
const r = execFileResult("node", [`${fixtures}/emccBrowserNet.mjs`, msc, `${fixtures}/emccBrowserWebSocket.ms`, `${root}/out/guardEmccBrowserNet`, "node"]);
const printed = (r.output + r.errorOutput).trim();
const expected = [
	"header refused: a browser WebSocket cannot send the upgrade header \"Authorization: Bearer x\" on --os=emcc; carry a token in a subprotocol or the URL query",
	"open subprotocol=wings.v2",
	"sendText ok=true",
	"recv kind=text data=echo:hello",
	"recv kind=binary bytes=0,1,200,255",
	"close 1001 refused: close code 1001: a browser WebSocket closes only with 1000 or 3000-4999",
	"close ok=true",
	"recv kind=close code=4000",
	"recv after close: recv on Closed connection",
	"nobody: ConnectionFailed connect to ws://127.0.0.1:9/ failed",
	"END",
].join("\n");
if (r.exitCode != 0 || printed != expected) {
	console.log(`GUARD-FAIL the emcc WebSocket client printed (exit ${r.exitCode})\n${printed}\nexpected\n${expected}`);
	exit(1);
}
console.log("GUARD-OK");
