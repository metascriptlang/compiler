// std/arbitrum is MetaScript over the vm_hooks imports: no runtime/arbitrum C file remains, the module
// imports exactly the hooks it calls, exports user_entrypoint, and a stub host sees the counter's reads,
// writes, results and the log events of console.log.
// RED MEANS runtime/arbitrum/arbitrum.c is back, or a hook import, export or result path changed.
import { cwd, env, execFileResult } from "std/process";
import { ensureDir, exists, writeFile } from "std/fs";

const root = cwd();
const compilerEnv = env.get("MSC");
const compiler = compilerEnv != "" ? compilerEnv : `${root}/msc`;
const dir = `${root}/out/guardArbitrumHostHooks`;
if (!ensureDir(dir).ok) throw new Error(`cannot create ${dir}`);
if (exists(`${root}/runtime/arbitrum/arbitrum.c`)) {
	throw new Error("runtime/arbitrum/arbitrum.c exists: std/arbitrum is no longer the whole adapter");
}
function build(source: string, output: string): void {
	const built = execFileResult(compiler, [
		"build", `${root}/${source}`,
		"--os=bare", "--cpu=wasm32", "--mm=manual", "--app=lib", "--release",
		`--output=${output}`,
	], root);
	if (!writeFile(`${output}.log`, built.output + built.errorOutput).ok) {
		throw new Error(`cannot save ${output}.log`);
	}
	if (!built.started || !built.pipeOk || built.exitCode != 0 || built.signal != 0 || !exists(output)) {
		throw new Error(`arbitrum build of ${source} failed: ${built.output}${built.errorOutput}`);
	}
}
build("examples/onchainCounter/arbitrum.ms", `${dir}/counter.wasm`);
build("src/test/guard/fixtures/arbitrumLog.ms", `${dir}/log.wasm`);
const host = `${dir}/run.cjs`;
const source = `const fs = require("node:fs");
const assert = require("node:assert/strict");
function instantiate(file, calldata, sender) {
	const mod = new WebAssembly.Module(fs.readFileSync(file));
	const state = { storage: new Map(), result: null, logs: [], flushed: 0, grown: 0 };
	let memory;
	const bytes = (p, n) => Buffer.from(new Uint8Array(memory.buffer, p, n));
	const hooks = {
		read_args: (p) => new Uint8Array(memory.buffer).set(calldata, p),
		write_result: (p, n) => { state.result = bytes(p, n); },
		storage_load_bytes32: (k, d) => {
			const v = state.storage.get(bytes(k, 32).toString("hex")) ?? Buffer.alloc(32);
			new Uint8Array(memory.buffer).set(v, d);
		},
		storage_cache_bytes32: (k, v) => { state.storage.set(bytes(k, 32).toString("hex"), bytes(v, 32)); },
		storage_flush_cache: (clear) => { state.flushed++; },
		msg_sender: (d) => new Uint8Array(memory.buffer).set(sender, d),
		contract_address: (d) => new Uint8Array(memory.buffer).fill(0, d, d + 20),
		msg_value: (d) => new Uint8Array(memory.buffer).fill(0, d, d + 32),
		pay_for_memory_grow: (pages) => { state.grown++; },
		emit_log: (p, n, topics) => { state.logs.push([bytes(p, n).toString("utf8"), topics]); },
	};
	for (const i of WebAssembly.Module.imports(mod)) {
		assert.equal(i.module, "vm_hooks");
		assert.ok(i.name in hooks, "unexpected import " + i.name);
	}
	const instance = new WebAssembly.Instance(mod, { vm_hooks: hooks });
	memory = instance.exports.memory;
	assert.equal(typeof instance.exports.user_entrypoint, "function");
	assert.equal(typeof instance.exports.mark_used, "function");
	return { instance, state };
}
function word(n) { const b = Buffer.alloc(32); b.writeBigUInt64BE(BigInt(n), 24); return b; }
function call(file, selector, args, sender) {
	const data = Buffer.concat([Buffer.from(selector, "hex"), ...args]);
	const { instance, state } = instantiate(file, data, sender);
	const status = instance.exports.user_entrypoint(data.length);
	return { status, state };
}
const sender = Buffer.alloc(20, 0xab);
let r = call(process.argv[2], "6d4ce63c", [], sender);
assert.equal(r.status, 0); assert.deepEqual(r.state.result, word(0)); assert.equal(r.state.flushed, 1);
r = call(process.argv[2], "dd9a82bc", [word(5)], sender);
assert.equal(r.status, 0); assert.deepEqual(r.state.result, word(5));
assert.deepEqual([...r.state.storage.values()], [word(5)]);
r = call(process.argv[2], "67e404ce", [], sender);
assert.equal(r.status, 0); assert.deepEqual(r.state.result.subarray(12), sender);
r = call(process.argv[2], "be12ac2e", [word(9)], sender);
assert.equal(r.status, 1); assert.equal(r.state.result.readUInt32BE(0), 0xb7d7fc7e);
r = call(process.argv[2], "11223344", [], sender);
assert.equal(r.status, 1); assert.equal(r.state.result.readUInt32BE(4 + 28), 4);
r = call(process.argv[2], "dd9a82bc", [], sender);
assert.equal(r.status, 1);
r = call(process.argv[3], "", [], sender);
assert.equal(r.status, 0); assert.deepEqual(r.state.result, word(7));
assert.deepEqual(r.state.logs, [["h\\u00e9llo", 0], ["", 0]]);
console.log("ARBITRUM-HOOKS-OK");
`;
if (!writeFile(host, source).ok) throw new Error(`cannot write ${host}`);
const ran = execFileResult("node", [host, `${dir}/counter.wasm`, `${dir}/log.wasm`], root);
if (!writeFile(`${dir}/run.log`, ran.output + ran.errorOutput).ok) {
	throw new Error("cannot save arbitrum host log");
}
if (!ran.started || !ran.pipeOk || ran.exitCode != 0 || ran.signal != 0 ||
	ran.output.trim() != "ARBITRUM-HOOKS-OK") {
	throw new Error(`arbitrum host run failed: ${ran.output}${ran.errorOutput}`);
}
console.log("GUARD-OK");
