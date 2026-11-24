// The single-threaded dispatcher (--os=wasm, --os=emcc) runs timers, sleeps and callbacks as the native loop does
// INVARIANT: one program of setTimeout/clearTimeout/setInterval, 40 concurrent sleeps (the timer heap grows past
// its first 16 slots) and 300 queued async hops (the callback deque grows past its first 64) prints the same line
// on wasm under node's WASI and on emcc as the native build prints.
// RED MEANS the dispatcher's deque, heap, timer API or loop (std/core/promise/dispatchWasm.cms) lost an entry,
// fired one twice or out of order, or a wasm target no longer links the timer API.
// It prints GUARD-SKIP without node on PATH; without emcc the wasm half still decides and the emcc half is not run.

import { execFileResult, cmdExists, cwd, env, exit } from "std/process";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : root + "/msc";
const fixtures = root + "/src/test/guard/fixtures";
const out = root + "/out/guardSingleThreadLoop";

function fail(why: string): void {
	console.log("GUARD-FAIL " + why);
	exit(1);
}

if (!cmdExists("node")) {
	console.log("GUARD-SKIP node not on PATH");
	exit(0);
}

function run(path: string, args: string[]): string {
	const r = execFileResult(path, args);
	if (r.exitCode != 0) fail(`${path} ${args.join(" ")} exited ${r.exitCode}\n${r.output}${r.errorOutput}`);
	return r.output;
}

const fixture = fixtures + "/singleThreadLoop.ms";
run(msc, ["build", fixture, "--output=" + out + "/native"]);
const native = run(out + "/native", []).trim();
if (native != "sleep=780 hop=44850 fired=t5,t20 ticks=3") fail(`native printed ${native}`);

run(msc, ["build", fixture, "--os=wasm", "--output=" + out + "/loop.wasm"]);
const wasm = run("node", [fixtures + "/wasiRun.cjs", out + "/loop.wasm"]).trim();
if (wasm != native) fail(`wasm printed ${wasm}, native printed ${native}`);

if (cmdExists("emcc")) {
	run(msc, ["build", fixture, "--os=emcc", "--output=" + out + "/loopEmcc.js"]);
	const jspiByDefault = execFileResult("node", ["-e", "process.exit(typeof WebAssembly.Suspending == 'function' ? 0 : 1)"]).exitCode == 0;
	const emcc = run("node", jspiByDefault ? [out + "/loopEmcc.js"] : ["--experimental-wasm-jspi", out + "/loopEmcc.js"]).trim();
	if (emcc != native) fail(`emcc printed ${emcc}, native printed ${native}`);
} else {
	console.log("emcc not on PATH: the emcc half was not run");
}
console.log("GUARD-OK");
