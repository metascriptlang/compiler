import { compileRaiser } from "../../compiler/compile";
import { newCliOptions } from "../../compiler/options";
import { RaiserModule, RaiserFunction } from "../../raiser/module";
import { RaiserOpcode } from "../../raiser/bytecode";
import { disasmFunc } from "../../raiser/disasm";
import { mkdirExclusive, removeAll, writeFile } from "std/fs";
import { tmpDir } from "std/os";

const CONDITIONS = `function fits(s: string, i: int32): boolean { return s.length > i; }
function make(n: int32): string {
	let out = "";
	for (let k = 0; k < n; k++) out += "x";
	return out;
}
function andCall(s: string, i: int32, a: int32, b: int32): int32 {
	if (a == b && fits(s, i)) return 1;
	return 0;
}
function orCall(s: string, i: int32, a: int32, b: int32): int32 {
	if (a == b || fits(s, i)) return 1;
	return 0;
}
function andFresh(a: int32, b: int32): int32 {
	if (a == b && make(a).length > 2) return 1;
	return 0;
}
console.log(andCall("ab", 1, 2, 2), orCall("ab", 5, 1, 2), andFresh(3, 3));
`;

function compiled(source: string): RaiserModule {
	const dir = tmpDir() + "/ms-guardedBoolStaysJumps-" + String(Math.floor(Math.random() * 1000000000));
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

test "an && whose right operand is a call that needs no statement stays a chain of branches" {
	const f = named(compiled(CONDITIONS), "andCall");
	assert count(f, RaiserOpcode.Jump) == 0 && count(f, RaiserOpcode.LoadConstW) == 0, disasmFunc(f);
}

test "an || whose right operand is a call that needs no statement stays a chain of branches" {
	const f = named(compiled(CONDITIONS), "orCall");
	assert count(f, RaiserOpcode.Jump) == 0 && count(f, RaiserOpcode.LoadConstW) == 0, disasmFunc(f);
}

test "an && whose right operand builds a counted temporary keeps it inside the branch that runs it" {
	const f = named(compiled(CONDITIONS), "andFresh");
	assert count(f, RaiserOpcode.RcDec) >= 1, disasmFunc(f);
}
