// @skip-raiser: std/http/server has no Raiser module; the server runs on C
// @skip-js: std/http/server is a .cms module, C backend only
// @stdout: cold true
// @stdout: warm true
// @stdout: date true
// @stdout: slots true
// @exit: 0
// note: the second sendStatic of a slot in the same wall-clock second copies the stored response bytes, Date line included, and a slot id outside 0..63 builds its response every time

import { sendStatic } from "std/http/server";
import { ServerResponse } from "std/http/types";

function fresh(): ServerResponse {
	return {
		fd: -1, status: 200, headers: { _names: [], _values: [] }, _chunks: [],
		headersSent: false, _finished: false, _chunked: false, _responseData: "", _upgraded: false,
	};
}

function dateLineShaped(wire: string): boolean {
	const at = wire.indexOf("\r\nDate: ");
	if (at < 0) return false;
	const line = wire.slice(at + 2, at + 2 + 35);
	return line.length == 35 && line.endsWith(" GMT") && line.charAt(9) == "," && line.charAt(13) == " " && line.charAt(22) == " " && line.charAt(25) == ":" && wire.slice(at + 37, at + 39) == "\r\n";
}

let first = fresh();
let second = fresh();
let cold = "";
let warm = "";
for (let attempt = 0; attempt < 5; attempt++) {
	first = fresh();
	second = fresh();
	const before = Math.floor(Date.now() / 1000);
	sendStatic(first, 7 + attempt, 200, "text/plain", "hello");
	sendStatic(second, 7 + attempt, 200, "text/plain", "hello");
	if (Math.floor(Date.now() / 1000) == before) break;
}
cold = first._responseData;
warm = second._responseData;
console.log(`cold ${cold.startsWith("HTTP/1.1 200 OK\r\n") && cold.endsWith("hello") && first._finished}`);
console.log(`warm ${warm == cold && second._finished && second.headersSent}`);
console.log(`date ${dateLineShaped(cold)}`);

const a = fresh();
const b = fresh();
sendStatic(a, 64, 200, "text/plain", "x");
sendStatic(b, 64, 200, "text/plain", "x");
console.log(`slots ${a._responseData.endsWith("x") && b._responseData.endsWith("x") && dateLineShaped(b._responseData)}`);
