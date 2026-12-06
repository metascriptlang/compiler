// std/net links on --os=emcc and each awaited socket call rejects with an error naming the platform
// INVARIANT: emcc links no io engine (MS_IO_HAS_ENGINE 0), so std/net's awaited calls, reached directly or
// through the fetch and WebSocket clients, link without it and reject by name instead of reaching it.
// RED MEANS an awaited std/net call reaches the io engine on emcc (undefined msGetIoEngine at link).
// It prints GUARD-SKIP without emcc or node on PATH.

import { execFileResult, cmdExists, cwd, env, exit } from "std/process";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : root + "/msc";
const out = root + "/out/guardEmccStdNet";

function fail(why: string): void {
	console.log("GUARD-FAIL " + why);
	exit(1);
}

if (!cmdExists("emcc") || !cmdExists("node")) {
	console.log("GUARD-SKIP emcc or node not on PATH");
	exit(0);
}

function run(path: string, args: string[]): string {
	const r = execFileResult(path, args);
	if (r.exitCode != 0) fail(`${path} ${args.join(" ")} exited ${r.exitCode}\n${r.output}${r.errorOutput}`);
	return r.output;
}

const jspiByDefault = execFileResult("node", ["-e", "process.exit(typeof WebAssembly.Suspending == 'function' ? 0 : 1)"]).exitCode == 0;

function emccOutput(name: string): string {
	const bundle = `${out}/${name}.js`;
	run(msc, ["build", `${root}/src/test/guard/fixtures/${name}.ms`, "--os=emcc", "--output=" + bundle]);
	return run("node", jspiByDefault ? [bundle] : ["--experimental-wasm-jspi", bundle]).trim();
}

const direct = emccOutput("emccStdNet");
const expected = [
	"std/net sendAsync: awaited sockets have no io engine on --os=emcc",
	"std/net acceptAsync: awaited sockets have no io engine on --os=emcc",
].join("\n");
if (direct != expected) fail(`std/net printed\n${direct}\nexpected\n${expected}`);
const clients = emccOutput("emccStdNetClients");
if (clients != "fetch connect to 127.0.0.1:9 failed\nwebsocket connect to 127.0.0.1:9 failed") fail(`the fetch and WebSocket clients printed\n${clients}`);
console.log("GUARD-OK");
