// Runs the compiler built to wasm (msc.js, MODULARIZE + NODERAWFS) under node: node [--experimental-wasm-jspi] mscNode.mjs <msc.js> <msc args…>
import { createRequire } from "node:module";
import { resolve } from "node:path";
const create = createRequire(import.meta.url)(resolve(process.argv[2]));
const args = process.argv.slice(3);
const mod = await create({ arguments: args, noInitialRun: true });
let code = 0;
try {
	code = (await mod.callMain(args)) ?? 0;
} catch (e) {
	if (e && e.name === "ExitStatus") code = e.status;
	else throw e;
}
process.exitCode = code;
