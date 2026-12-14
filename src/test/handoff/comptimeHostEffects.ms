import { ensureHostTableLoaded, _resetBridgeStateForTests } from "../../compiler/meta/hostTable";
import { lookupHost, _resetHostRegistryForTests } from "../../raiser/hostRegistry";
import { raiserConstString, raiserInt, RaiserValueKind } from "../../raiser/value";
import { exists, isDir, readFile, writeFile, removeAll, join } from "std/fs";
import { env } from "std/process";
import { HostCall, createVM } from "../../raiser/vm";
import { createRaiserModule } from "../../raiser/module";

function testCall(): HostCall {
	return createVM(createRaiserModule("host", [], -1));
}

function comptimeTempDir(): string {
	const t = env.get("TMP");
	if (t != "") return t;
	const t2 = env.get("TEMP");
	if (t2 != "") return t2;
	const t3 = env.get("TMPDIR");
	if (t3 != "") return t3;
	return "/tmp";
}

const runTag = String(Math.floor(Math.random() * 1000000000));

function freshComptimePath(name: string): string {
	const p = join(comptimeTempDir(), name + "-" + runTag);
	removeAll(p);
	return p;
}

function prepareComptimeHost(): void {
	_resetHostRegistryForTests();
	_resetBridgeStateForTests(ensureHostTableLoaded());
}

test "comptime host effects: mkdir return code agrees with filesystem and errno" {
	const call = testCall();
	prepareComptimeHost();
	const path = freshComptimePath("msc-comptime-mkdir-contract");
	const mkdirFn = lookupHost("msFsMkdir")!.fn;
	const errno = lookupHost("msFsLastErrno")!.fn;
	const result = mkdirFn(call, [raiserConstString(path)]);
	assert result.kind == RaiserValueKind.Int;
	assert result.intVal == 1;
	assert errno(call, []).intVal == 0;
	assert exists(path) && isDir(path);
	removeAll(path);
	const missing = join(path, "absent/child");
	const refused = mkdirFn(call, [raiserConstString(missing)]);
	assert refused.kind == RaiserValueKind.Int;
	assert refused.intVal == 0;
	assert errno(call, []).intVal != 0;
	assert !exists(missing);
}

test "comptime host effects: append and replace modes produce their promised bytes" {
	const call = testCall();
	prepareComptimeHost();
	const path = freshComptimePath("msc-comptime-write-contract.txt");
	const writeFn = lookupHost("msFsWriteFileMode")!.fn;
	const errno = lookupHost("msFsLastErrno")!.fn;
	const cases = [
		{ mode: "wb", input: "aa", expected: "aa" },
		{ mode: "ab", input: "bb", expected: "aabb" },
		{ mode: "wb", input: "c", expected: "c" },
	];
	for (const item of cases) {
		const result = writeFn(call, [raiserConstString(path), raiserConstString(item.input), raiserConstString(item.mode)]);
		assert result.kind == RaiserValueKind.Int;
		assert result.intVal == 1, item.mode;
		assert errno(call, []).intVal == 0, item.mode;
		const back = readFile(path);
		assert back.ok;
		assert back.value == item.expected, item.mode;
	}
	const chmodFn = lookupHost("msFsChmod")!.fn;
	assert chmodFn != null;
	const changed = chmodFn(call, [raiserConstString(path), raiserInt(420)]);
	assert changed.kind == RaiserValueKind.Int;
	assert changed.intVal == 1;
	removeAll(path);
	const executable = lookupHost("msFsIsExecutable")!.fn;
	assert executable != null;
	const missing = executable(call, [raiserConstString(path)]);
	assert missing.kind == RaiserValueKind.Int;
	assert missing.intVal == 0;
}
