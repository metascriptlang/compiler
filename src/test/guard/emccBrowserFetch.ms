// fetch on --os=emcc talks to a real server through the browser's XMLHttpRequest
// INVARIANT: an emcc fetch in a browser sends its method, body and request headers and returns the status, a response
// header and the body; a non-2xx status is a response; a 3xx under maxRedirects 0 and a header a page may not set are
// refused by name; no response at all is a connection failure.
// RED MEANS the emcc fetch reached std/net's POSIX sockets again, or the browser's answer was lost on the way back.
// It runs in headless Chrome (CHROME names the binary); it prints GUARD-SKIP without emcc, node or CHROME.

import { execFileResult, cmdExists, cwd, env, exit } from "std/process";
import { exists } from "std/fs";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : root + "/msc";
const chrome = env.get("CHROME");

if (!cmdExists("emcc") || !cmdExists("node") || chrome == "" || !exists(chrome)) {
	console.log("GUARD-SKIP emcc, node or CHROME missing");
	exit(0);
}

const fixtures = `${root}/src/test/guard/fixtures`;
const r = execFileResult("node", [`${fixtures}/emccBrowserNet.mjs`, msc, `${fixtures}/emccBrowserFetch.ms`, `${root}/out/guardEmccBrowserNet`, "chrome"]);
const printed = (r.output + r.errorOutput).trim();
const expected = [
	"status=200 x-echo=yes body=POST /echo auth=Bearer t0k body=ping",
	"status=404",
	"redirect refused: fetch http://127.0.0.1:PORT/redirect: the browser followed a redirect to http://127.0.0.1:PORT/echo, and a page never sees the 3xx response maxRedirects 0 asks for",
	"followed status=200 body=GET /echo auth= body=",
	"host refused: a page cannot set the request header \"host\"; the browser sets it on --os=emcc",
	"nobody: fetch http://127.0.0.1:9/ failed: the browser gave no response (network error, refused by CORS, or unreachable)",
	"END",
].join("\n");
if (r.exitCode != 0 || printed != expected) {
	console.log(`GUARD-FAIL the emcc fetch printed (exit ${r.exitCode})\n${printed}\nexpected\n${expected}`);
	exit(1);
}
console.log("GUARD-OK");
