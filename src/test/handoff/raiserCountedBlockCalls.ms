import { compileRaiser } from "../../compiler/compile";
import { newCliOptions } from "../../compiler/options";
import { RaiserModule, RaiserFunction } from "../../raiser/module";
import { RaiserOpcode } from "../../raiser/bytecode";
import { disasmFunc } from "../../raiser/disasm";
import { mkdirExclusive, removeAll, writeFile } from "std/fs";
import { tmpDir } from "std/os";

const CALLS = `struct Tag { name: string; n: int64 }
const names: string[] = ["ab", "cd"];
function weigh(t: Tag): int64 {
	return t.name.length + t.n;
}
function eat(sink t: Tag): int64 {
	return t.name.length + t.n;
}
function relay(t: Tag, k: int64): int64 {
	return k == 0 ? weigh(t) : relay(t, k - 1);
}
function passLoop(): int64 {
	let s: int64 = 0;
	for (let i: int64 = 0; i < 3; i = i + 1) {
		const t: Tag = { name: names[i & 1] + "y" + i, n: i };
		s = s + weigh(t) + relay(t, 2);
	}
	return s;
}
function sinkLoop(): int64 {
	let s: int64 = 0;
	for (let i: int64 = 0; i < 3; i = i + 1) {
		const t: Tag = { name: names[i & 1] + "z" + i, n: i };
		s = s + eat(t);
	}
	return s;
}
function make(i: int64): Tag {
	const t: Tag = { name: names[i & 1] + "m" + i, n: i };
	return t;
}
function keep(t: Tag): Tag {
	return t;
}
function recvLoop(): int64 {
	let s: int64 = 0;
	for (let i: int64 = 0; i < 3; i = i + 1) {
		const t: Tag = make(i);
		s = s + t.name.length + t.n + weigh(keep(t));
	}
	return s;
}
console.log(passLoop() + sinkLoop() + recvLoop());
`;

function compiled(source: string): RaiserModule {
	const dir = tmpDir() + "/ms-countedBlockCalls-" + String(Math.floor(Math.random() * 1000000000));
	if (!mkdirExclusive(dir).ok) throw new Error(`cannot create ${dir}`);
	try {
		const file = dir + "/main.ms";
		if (!writeFile(file, source).ok) throw new Error(`cannot write ${file}`);
		return compileRaiser(file, newCliOptions());
	} finally {
		removeAll(dir);
	}
}

function named(mod: RaiserModule, name: string): RaiserFunction {
	for (const f of mod.functions) if (f.name == name) return f;
	throw new Error(`no function ${name}`);
}

function count(f: RaiserFunction, op: RaiserOpcode): int32 {
	let n: int32 = 0;
	for (const inst of f.code) if (inst.op == op) n += 1;
	return n;
}

test "a counted block local passed to a function by value is copied as words and allocates no cell" {
	const mod = compiled(CALLS);
	const f = named(mod, "passLoop");
	assert count(f, RaiserOpcode.NewObject) == 0, disasmFunc(f);
	assert count(f, RaiserOpcode.CallDirect) == 2, disasmFunc(f);
	assert count(f, RaiserOpcode.Call) == 0, disasmFunc(f);
}

test "a counted block parameter is a block of words in the callee, borrowed and never released by it" {
	const mod = compiled(CALLS);
	for (const name of ["weigh", "relay"]) {
		const f = named(mod, name);
		assert f.callShape != null && f.callShape!.params[0].block && f.callShape!.params[0].words == 3, disasmFunc(f);
		assert count(f, RaiserOpcode.RcDec) == 0 && count(f, RaiserOpcode.NewObject) == 0, disasmFunc(f);
	}
}

test "a sink parameter is a block the callee releases by address, and the caller's move temporary hands its words over" {
	const mod = compiled(CALLS);
	const f = named(mod, "eat");
	assert f.callShape != null && f.callShape!.params[0].block && count(f, RaiserOpcode.RcDec) >= 1, disasmFunc(f);
	const caller = named(mod, "sinkLoop");
	assert count(caller, RaiserOpcode.NewObject) == 0 && count(caller, RaiserOpcode.CallDirect) == 1, disasmFunc(caller);
}

test "a counted block returned by value is a block of words in the result slot, received into a local without a cell" {
	const mod = compiled(CALLS);
	for (const name of ["make", "keep"]) {
		const f = named(mod, name);
		assert f.callShape != null && f.callShape!.result.block && f.callShape!.result.words == 3, disasmFunc(f);
		assert count(f, RaiserOpcode.NewObject) == 0 && count(f, RaiserOpcode.RetN) >= 1, disasmFunc(f);
	}
	const caller = named(mod, "recvLoop");
	assert count(caller, RaiserOpcode.NewObject) == 0, disasmFunc(caller);
}
