import { compileRaiser } from "../../compiler/compile";
import { newCliOptions } from "../../compiler/options";
import { RaiserModule, RaiserFunction } from "../../raiser/module";
import { RaiserOpcode, RaiserInstruction } from "../../raiser/bytecode";
import { disasmFunc } from "../../raiser/disasm";
import { mkdirExclusive, removeAll, writeFile } from "std/fs";
import { tmpDir } from "std/os";

const ELEMENTS = `struct Pt { x: int64; y: int64; }
function make(): Pt[] {
	const a: Pt[] = [{ x: 1, y: 2 }, { x: 3, y: 4 }];
	a.push({ x: 5, y: 6 });
	return a;
}
function work(a: Pt[], i: int64): int64 {
	a[i & 1] = { x: i, y: i + 1 };
	a[0].x += 2;
	return a[i & 1].x + a[(i + 1) & 1].y;
}
function copyOut(a: Pt[]): int64 {
	const c = a[0];
	a.push(c);
	a[1] = a[0];
	return c.y;
}
console.log(work(make(), 3), copyOut(make()));
`;

function compiled(source: string): RaiserModule {
	const dir = tmpDir() + "/ms-blockElements-" + String(Math.floor(Math.random() * 1000000000));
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

test "an array of scalar structs is a block array whose elements are opened at its end, with no cell per element" {
	const mod = compiled(ELEMENTS);
	const f = named(mod, "make");
	assert count(f, RaiserOpcode.NewBlockArray) == 1 && count(f, RaiserOpcode.ArrayOpen) == 3, disasmFunc(f);
	assert count(f, RaiserOpcode.NewObject) == 0 && count(f, RaiserOpcode.ArrayPush) == 0 && count(f, RaiserOpcode.NewArray) == 0, disasmFunc(f);
}

test "an element is read and written at its address, with typed loads and stores and no index load or store" {
	const mod = compiled(ELEMENTS);
	const f = named(mod, "work");
	assert count(f, RaiserOpcode.AddrElem) >= 3 && count(f, RaiserOpcode.StoreAt) >= 3 && count(f, RaiserOpcode.LoadAt) >= 3, disasmFunc(f);
	assert count(f, RaiserOpcode.LoadIndex) == 0 && count(f, RaiserOpcode.StoreIndex) == 0 && count(f, RaiserOpcode.NewObject) == 0 && count(f, RaiserOpcode.StoreSlotW) == 0, disasmFunc(f);
}

test "a copy of an element, a push of it and an assignment from another element go through frame blocks, not cells" {
	const mod = compiled(ELEMENTS);
	const f = named(mod, "copyOut");
	assert count(f, RaiserOpcode.NewObject) == 0 && count(f, RaiserOpcode.LoadIndex) == 0 && count(f, RaiserOpcode.StoreIndex) == 0 && count(f, RaiserOpcode.ArrayPush) == 0, disasmFunc(f);
	assert count(f, RaiserOpcode.ArrayOpen) == 1 && count(f, RaiserOpcode.AddrElem) == 3, disasmFunc(f);
}

const STRING_ELEMENTS = `struct Tag { name: string; n: int64; }
function make(): Tag[] {
	const a: Tag[] = [{ name: "ab".repeat(2), n: 1 }];
	a.push({ name: "cd".repeat(2), n: 2 });
	return a;
}
function work(a: Tag[], i: int64): int64 {
	a[i & 1] = { name: "x".repeat(2), n: i };
	a[0].n += 2;
	return a[i & 1].name.length + a[(i + 1) & 1].n;
}
console.log(work(make(), 3));
`;

test "an array of structs with strings is a block array that counts the strings of its elements, with no cell per element" {
	const mod = compiled(STRING_ELEMENTS);
	const f = named(mod, "make");
	assert count(f, RaiserOpcode.NewBlockArray) == 1 && count(f, RaiserOpcode.ArrayOpen) == 2, disasmFunc(f);
	assert count(f, RaiserOpcode.NewObject) == 0 && count(f, RaiserOpcode.ArrayPush) == 0 && count(f, RaiserOpcode.NewArray) == 0, disasmFunc(f);
	assert f.code.some((inst: RaiserInstruction): boolean => inst.op == RaiserOpcode.NewBlockArray && inst.c > 0), disasmFunc(f);
}

test "an element with strings is written at its address, the old string released after the new one is stored" {
	const mod = compiled(STRING_ELEMENTS);
	const f = named(mod, "work");
	assert count(f, RaiserOpcode.AddrElem) >= 3 && count(f, RaiserOpcode.StoreAt) >= 3 && count(f, RaiserOpcode.LoadAt) >= 3, disasmFunc(f);
	assert count(f, RaiserOpcode.RcDec) >= 1 && count(f, RaiserOpcode.LoadIndex) == 0 && count(f, RaiserOpcode.StoreIndex) == 0 && count(f, RaiserOpcode.NewObject) == 0, disasmFunc(f);
}
