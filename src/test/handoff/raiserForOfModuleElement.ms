import { compileRaiser } from "../../compiler/compile";
import { newCliOptions } from "../../compiler/options";
import { RaiserModule, RaiserFunction } from "../../raiser/module";
import { RaiserOpcode } from "../../raiser/bytecode";
import { disasmFunc } from "../../raiser/disasm";
import { mkdirExclusive, removeAll, writeFile } from "std/fs";
import { tmpDir } from "std/os";

const LOOPS = `type Cell = { n: int32 };
const cells: Cell[] = [];
function read(c: Cell): int32 { return c.n; }
function overwrite(c: Cell): int32 {
	cells[0] = { n: 9 };
	return c.n;
}
function sumDirect(): int32 {
	let a: int32 = 0;
	for (const c of cells) a = a + read(c);
	return a;
}
function sumAlias(): int32 {
	const xs = cells;
	let a: int32 = 0;
	for (const c of xs) a = a + read(c);
	return a;
}
function sumOverwriteDirect(): int32 {
	let a: int32 = 0;
	for (const c of cells) a = a + overwrite(c);
	return a;
}
function sumOverwriteAlias(): int32 {
	const xs = cells;
	let a: int32 = 0;
	for (const c of xs) a = a + overwrite(c);
	return a;
}
cells.push({ n: 1 });
console.log(sumDirect() + sumAlias() + sumOverwriteDirect() + sumOverwriteAlias());
`;

function compiled(source: string): RaiserModule {
	const dir = tmpDir() + "/ms-forOfModuleElement-" + String(Math.floor(Math.random() * 1000000000));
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

test "a for-of over a module array counts no element" {
	const f = named(compiled(LOOPS), "sumDirect");
	assert count(f, RaiserOpcode.RcInc) == 0, disasmFunc(f);
	assert count(f, RaiserOpcode.RcDec) == 0, disasmFunc(f);
}

test "a for-of over a local alias of a module array counts the alias and no element" {
	const f = named(compiled(LOOPS), "sumAlias");
	assert count(f, RaiserOpcode.RcInc) == 1, disasmFunc(f);
}

test "a for-of element stays counted when a callee overwrites the module array" {
	const mod = compiled(LOOPS);
	for (const name of ["sumOverwriteDirect", "sumOverwriteAlias"]) {
		const f = named(mod, name);
		assert count(f, RaiserOpcode.RcInc) >= 1, disasmFunc(f);
		assert count(f, RaiserOpcode.RcDec) >= 1, disasmFunc(f);
	}
}
