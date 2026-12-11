import { compileRaiser } from "../../compiler/compile";
import { newCliOptions } from "../../compiler/options";
import { RaiserModule, RaiserFunction } from "../../raiser/module";
import { RaiserOpcode } from "../../raiser/bytecode";
import { disasmFunc } from "../../raiser/disasm";
import { mkdirExclusive, removeAll, writeFile } from "std/fs";
import { tmpDir } from "std/os";

const LOOPS = `const SCHEMES: Readonly<string[]> = ["ftp", "http"];
function schemeAt(text: string, at: int32): int32 {
	let n: int32 = 0;
	for (const s of SCHEMES) {
		if (text.charCodeAt(at) == s.charCodeAt(0)) n += 1;
	}
	return n;
}
function skipping(): int32 {
	let n: int32 = 0;
	for (const x of SCHEMES) {
		if (x.length == 4) continue;
		n += 1;
	}
	return n;
}
function parameter(xs: Readonly<int32[]>): int32 {
	let n: int32 = 0;
	for (const x of xs) n += x;
	return n;
}
console.log(schemeAt("a", 0) + skipping() + parameter([1]));
`;

function compiled(source: string): RaiserModule {
	const dir = tmpDir() + "/ms-forOfStepAtLatch-" + String(Math.floor(Math.random() * 1000000000));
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

test "a for-of over a fixed-length array steps its index in the counted latch, with no separate bound test" {
	const f = named(compiled(LOOPS), "schemeAt");
	assert count(f, RaiserOpcode.ForLtI64) == 1, disasmFunc(f);
	assert count(f, RaiserOpcode.BrLtI64) == 0, disasmFunc(f);
}

test "a for-of whose body continues still steps in the counted latch" {
	const f = named(compiled(LOOPS), "skipping");
	assert count(f, RaiserOpcode.ForLtI64) == 1, disasmFunc(f);
}

test "a for-of that checks the length after each element steps in the counted latch" {
	const f = named(compiled(LOOPS), "parameter");
	assert count(f, RaiserOpcode.ForLtI64) == 1, disasmFunc(f);
	assert count(f, RaiserOpcode.ArrayLen) == 2, disasmFunc(f);
}
