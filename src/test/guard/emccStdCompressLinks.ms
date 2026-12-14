// std/compress type-checks on --os=emcc, where CSize is 32 bits, and round-trips there as it does natively
// INVARIANT: deflate and inflate hand their C codec each size_t as an explicit CSize conversion, so the
// emcc build, whose CSize is narrower than uint64, type-checks, links and inflates what it deflated.
// RED MEANS std/compress narrows a wider integer into CSize implicitly (refused where CSize is 32 bits),
// or the emcc round trip prints something else. The type check runs on every host; the build and the
// node run print GUARD-SKIP without emcc or node on PATH.

import { execFileResult, cmdExists, cwd, env, exit } from "std/process";

const root = cwd();
const mscEnv = env.get("MSC");
const msc = mscEnv != "" ? mscEnv : root + "/msc";
const fixture = root + "/src/test/guard/fixtures/emccStdCompress.ms";
const bundle = root + "/out/guardEmccStdCompress/emccStdCompress.js";

function fail(why: string): void {
	console.log("GUARD-FAIL " + why);
	exit(1);
}

function run(path: string, args: string[]): string {
	const r = execFileResult(path, args);
	if (r.exitCode != 0) fail(
		`${path} ${args.join(" ")} exited ${r.exitCode}\n${r.output}${r.errorOutput}`,
	);
	return r.output;
}

run(msc, ["check", fixture, "--os=emcc"]);
if (!cmdExists("emcc") || !cmdExists("node")) {
	console.log(
		"GUARD-SKIP emcc or node not on PATH; the emcc type check passed",
	);
	exit(0);
}
run(msc, ["build", fixture, "--os=emcc", "--output=" + bundle]);
const printed = run("node", [bundle]).trim();
if (printed != "100000 true") fail(`the emcc round trip printed\n${printed}`);
console.log("GUARD-OK");
