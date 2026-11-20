import { compileRaiser } from "../../compiler/compile";
import { newCliOptions } from "../../compiler/options";
import { RaiserModule, RaiserFunction } from "../../raiser/module";
import { RaiserOpcode } from "../../raiser/bytecode";
import { disasmFunc } from "../../raiser/disasm";
import { mkdirExclusive, removeAll, writeFile } from "std/fs";
import { tmpDir } from "std/os";

const COMPARES = `let seen = "";
function next(): string {
	seen += "x";
	return "ab";
}
function equal(s: string, i: int32, t: string): boolean {
	return s.slice(i, i + 2) == t;
}
function differs(s: string, i: int32, t: string): boolean {
	return s.slice(i, i + 2) != t;
}
function rightHasEffect(s: string): boolean {
	return s.slice(0, 2) == next();
}
console.log(equal("abc", 0, "ab"), differs("abc", 1, "bc"), rightHasEffect("abc"));
`;

function compiled(source: string): RaiserModule {
	const dir = tmpDir() + "/ms-sliceCompareInPlace-" + String(Math.floor(Math.random() * 1000000000));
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

test "a slice compared with == is compared in place and never built" {
	const f = named(compiled(COMPARES), "equal");
	assert count(f, RaiserOpcode.StrSliceEq) == 1 && count(f, RaiserOpcode.StrSlice) == 0 && count(f, RaiserOpcode.EqStr) == 0, disasmFunc(f);
}

test "a slice compared with != is compared in place and never built" {
	const f = named(compiled(COMPARES), "differs");
	assert count(f, RaiserOpcode.StrSliceEq) == 1 && count(f, RaiserOpcode.StrSlice) == 0, disasmFunc(f);
}

test "a slice compared with a right side that has an effect is built before that side runs" {
	const f = named(compiled(COMPARES), "rightHasEffect");
	assert count(f, RaiserOpcode.StrSlice) == 1 && count(f, RaiserOpcode.StrSliceEq) == 0, disasmFunc(f);
}
